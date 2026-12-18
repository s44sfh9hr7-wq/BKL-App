begin;
set local lock_timeout='3s';
CREATE OR REPLACE FUNCTION public.bkl_race_manage(p_event_id uuid, p_action text, p_mode text DEFAULT NULL::text, p_team_id uuid DEFAULT NULL::uuid, p_group_id uuid DEFAULT NULL::uuid, p_name text DEFAULT NULL::text, p_teams_event_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_mode text; v_link uuid; v_now timestamptz:=clock_timestamp(); v_changed integer:=0; v_id uuid; v_app jsonb; v_reason text;
begin
 if auth.uid() is null or not public.is_admin() then raise exception 'Nur Orga/Master'; end if;
 if p_action in ('start','start_event') then
   if exists(select 1 from public.profiles where id=auth.uid() and account_locked is true) then
     raise exception 'Nur freigeschaltete Orga/Master';
   end if;
   select app_data into v_app from public.bkl_event_state where id=p_event_id for update;
   if not found then raise exception 'BKL nicht vorhanden'; end if;
 end if;
 if not exists(select 1 from public.bkl_event_state where id=p_event_id) then raise exception 'BKL nicht vorhanden'; end if;
 insert into public.bkl_race_settings(event_id) values(p_event_id) on conflict do nothing;
 select start_mode,teams_event_id into v_mode,v_link from public.bkl_race_settings where event_id=p_event_id for update;
 if p_action='link' then
   if p_teams_event_id is null or not exists(select 1 from public.events where id=p_teams_event_id) then raise exception 'Team-Veranstaltung fehlt'; end if;
   if exists(select 1 from public.team_race_times rt join public.teams t on t.id=rt.team_id where t.event_id=v_link and rt.event_id=v_link) then raise exception 'Zuordnung nach Rennstart gesperrt'; end if;
   update public.bkl_race_settings set teams_event_id=p_teams_event_id,updated_at=v_now where event_id=p_event_id;
   delete from public.bkl_race_assignments where event_id=p_event_id;
   v_link:=p_teams_event_id;
 elsif p_action='mode' then
   if p_mode is null or p_mode not in ('mass','group','individual') then raise exception 'Startmodus ungueltig'; end if;
   if exists(select 1 from public.team_race_times where event_id=v_link) then raise exception 'Startmodus nach Rennbeginn gesperrt'; end if;
   update public.bkl_race_settings set start_mode=p_mode,updated_at=v_now where event_id=p_event_id;
   v_mode:=p_mode;
 elsif p_action='add_group' then
   if v_mode<>'group' or nullif(trim(p_name),'') is null then raise exception 'Gruppenmodus und Gruppenname erforderlich'; end if;
   insert into public.bkl_race_groups(event_id,name) values(p_event_id,trim(p_name));
 elsif p_action='sync' then
   null;
 elsif p_action='assign' then
   if v_mode<>'group' then raise exception 'Gruppenmodus erforderlich'; end if;
   if not exists(select 1 from public.bkl_race_groups where event_id=p_event_id and id=p_group_id and started_at is null) then raise exception 'Startgruppe fehlt oder gestartet'; end if;
   if not exists(select 1 from public.teams where id=p_team_id and event_id=v_link
       and status='participation_confirmed' and participation_confirmed_at is not null)
   then raise exception 'Team nicht für den Start bestätigt'; end if;
   if exists(select 1 from public.team_race_times where team_id=p_team_id and event_id=v_link) then raise exception 'Team bereits gestartet'; end if;
   insert into public.bkl_race_assignments(event_id,team_id,group_id) values(p_event_id,p_team_id,p_group_id)
   on conflict(event_id,team_id) do update set group_id=excluded.group_id;
 elsif p_action='distribute' then
   if v_mode<>'group' then raise exception 'Gruppenmodus erforderlich'; end if;
   if not exists(select 1 from public.bkl_race_groups where event_id=p_event_id and started_at is null) then raise exception 'Erst Gruppen anlegen'; end if;
   with ts as (select t.id,row_number() over(order by t.id) n from public.teams t
      where t.event_id=v_link and t.status='participation_confirmed' and t.participation_confirmed_at is not null and not exists(select 1 from public.team_race_times rt where rt.event_id=v_link and rt.team_id=t.id)),
   gs as (select g.id,row_number() over(order by g.name,g.id) n from public.bkl_race_groups g where g.event_id=p_event_id and g.started_at is null),
   ct as (select count(*) n from gs)
   insert into public.bkl_race_assignments(event_id,team_id,group_id)
   select p_event_id,ts.id,gs.id from ts cross join ct join gs on gs.n=1+((ts.n-1)%ct.n)
   on conflict(event_id,team_id) do update set group_id=excluded.group_id;
 elsif p_action in ('start','start_event') then
   v_now:=clock_timestamp();
   v_reason:=public.bkl_race_start_reason(v_app,v_now);
   if v_reason is not null then raise exception '%',v_reason; end if;
   if v_app->>'status' <> 'running' and v_link is distinct from p_event_id then
     raise exception 'Die alte Team-Zuordnung verhindert den Start. Bitte von Master prüfen lassen.';
   end if;
   if v_link is null then raise exception 'Zuerst Team-Veranstaltung zuordnen'; end if;
   if p_action='start_event' then
      if v_app->>'status'='running' then raise exception 'Der BKL läuft bereits'; end if;
      if v_mode='mass' then raise exception 'Im Massenstart bitte Alle starten verwenden'; end if;
      if p_team_id is not null or p_group_id is not null then raise exception 'BKL-Start ohne Team oder Gruppe'; end if;
   else
   if v_mode='group' then
      if not exists(select 1 from public.bkl_race_groups where id=p_group_id and event_id=p_event_id and started_at is null) then raise exception 'Gruppe fehlt oder bereits gestartet'; end if;
   elsif v_mode='individual' then
      if p_team_id is null then raise exception 'Team auswaehlen'; end if;
   end if;
   insert into public.team_race_times(event_id,team_id,start_at)
   select v_link,t.id,v_now from public.teams t
   left join public.bkl_race_assignments a on a.team_id=t.id and a.event_id=p_event_id
   where t.event_id=v_link
     and t.status='participation_confirmed' and t.participation_confirmed_at is not null
     and (v_mode='mass' or (v_mode='group' and a.group_id=p_group_id) or (v_mode='individual' and t.id=p_team_id))
     and not exists(select 1 from public.team_race_times rt where rt.event_id=v_link and rt.team_id=t.id);
   get diagnostics v_changed=row_count;
   if v_changed=0 and (v_mode<>'mass' or v_app->>'status'='running') then raise exception 'Keine startberechtigten, noch nicht gestarteten Teams'; end if;
   end if;
   if v_app->>'status' <> 'running' then
     update public.bkl_event_state set
       app_data=app_data||jsonb_build_object('status','running','actualStart',v_now),
       updated_at=v_now where id=p_event_id;
   end if;
   if p_action='start' and v_mode='group' then update public.bkl_race_groups set started_at=v_now where id=p_group_id and event_id=p_event_id; end if;
   insert into public.bkl_race_audit(event_id,actor_id,action,detail) values(p_event_id,auth.uid(),'start',jsonb_build_object('event_only',v_changed=0,'mode',v_mode,'count',v_changed,'group_id',p_group_id,'team_id',p_team_id));
 elsif p_action='finish' then
   if p_team_id is null then raise exception 'Team auswaehlen'; end if;
   update public.team_race_times set provisional_finish_at=v_now,finish_source='orga',manual_finish_by=auth.uid(),updated_at=v_now
   where event_id=v_link and team_id=p_team_id and provisional_finish_at is null and start_at<=v_now;
   if not found then raise exception 'Team nicht gestartet oder bereits im Ziel'; end if;
   insert into public.bkl_race_audit(event_id,team_id,actor_id,action) values(p_event_id,p_team_id,auth.uid(),'manual_finish');
 else raise exception 'Unbekannte Aktion'; end if;
 return jsonb_build_object('ok',true,'action',p_action,'at',v_now,'changed',v_changed);
end $function$;

CREATE OR REPLACE FUNCTION public.bkl_race_finalize(p_event_id uuid, p_action text, p_team_id uuid DEFAULT NULL::uuid, p_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
 v_actor uuid:=auth.uid();
 v_event jsonb;
 v_link uuid;
 v_result uuid;
 v_published boolean;
 v_team public.team_race_times%ROWTYPE;
 v_open integer;
 v_writes integer;
 v_now timestamptz;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR NOT public.is_admin()
  OR NOT EXISTS (SELECT 1 FROM public.profiles WHERE id=v_actor AND account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Nur freigeschaltete Orga/Master'; END IF;
 IF p_action='state' THEN
   SELECT app_data INTO v_event FROM public.bkl_event_state WHERE id=p_event_id;
 ELSE
   SELECT app_data INTO v_event FROM public.bkl_event_state WHERE id=p_event_id FOR UPDATE;
 END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'BKL nicht gefunden'; END IF;
 SELECT teams_event_id INTO v_link FROM public.bkl_race_settings WHERE event_id=p_event_id FOR SHARE;
 IF v_link IS NULL OR EXISTS (SELECT 1 FROM public.bkl_race_settings WHERE teams_event_id=v_link AND event_id<>p_event_id)
 THEN RAISE EXCEPTION 'Team-Veranstaltung nicht eindeutig zugeordnet'; END IF;
 IF coalesce(v_event->>'type','regular')='test'
    AND NOT bkl_team_internal.rehearsal_link_ok(p_event_id,v_link)
 THEN RAISE EXCEPTION 'Test-BKL braucht eine eigene Teamzuordnung'; END IF;
 IF p_action='state' THEN
   RETURN coalesce((
     SELECT jsonb_agg(jsonb_build_object('id',t.id,'name',t.name,'outcome',r.bkl_outcome,
         'confirmed',r.finish_confirmed_at IS NOT NULL,'reason',r.bkl_outcome_reason) ORDER BY t.name,t.id)
     FROM public.team_race_times r JOIN public.teams t ON t.id=r.team_id AND t.event_id=v_link
     WHERE r.event_id=v_link AND r.start_at IS NOT NULL
   ),'[]'::jsonb);
 END IF;
 IF p_action='close' AND v_event->>'status'='completed' THEN
   IF EXISTS(SELECT 1 FROM public.bkl_race_audit WHERE event_id=p_event_id AND action='race_completed_empty')
   THEN RETURN jsonb_build_object('ok',true,'already_closed',true,'teams',0); END IF;
   SELECT id INTO v_result FROM public.bkl_result_events WHERE source_event_id=p_event_id;
   IF v_result IS NOT NULL AND EXISTS (SELECT 1 FROM public.bkl_race_audit
       WHERE event_id=p_event_id AND action='race_completed' AND detail->>'result_id'=v_result::text)
   THEN RETURN jsonb_build_object('ok',true,'already_closed',true,'result_id',v_result); END IF;
 END IF;
 IF v_event->>'status' IS DISTINCT FROM 'running' THEN RAISE EXCEPTION 'Dieser BKL läuft nicht'; END IF;
 IF p_action IN ('dnf','dq','restore') THEN
   SELECT r.* INTO v_team FROM public.team_race_times r
      JOIN public.teams t ON t.id=r.team_id AND t.event_id=v_link
      WHERE r.event_id=v_link AND r.team_id=p_team_id AND r.start_at IS NOT NULL FOR UPDATE OF r;
   IF NOT FOUND THEN RAISE EXCEPTION 'Das Team ist bei diesem BKL nicht gestartet'; END IF;
   IF p_action='restore' AND v_team.bkl_outcome IS NULL THEN RETURN jsonb_build_object('ok',true); END IF;
   IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'Bitte einen Grund angeben (max. 300 Zeichen)'; END IF;
   IF v_team.bkl_outcome=p_action AND v_team.bkl_outcome_reason=btrim(p_reason) THEN RETURN jsonb_build_object('ok',true); END IF;
   UPDATE public.team_race_times SET bkl_outcome=nullif(p_action,'restore'),
     bkl_outcome_reason=case when p_action='restore' then null else btrim(p_reason) end, updated_at=clock_timestamp()
     WHERE id=v_team.id;
   INSERT INTO public.bkl_race_audit(event_id,team_id,actor_id,action,detail)
   VALUES(p_event_id,p_team_id,v_actor,'finish_disposition',jsonb_build_object('outcome',p_action,'reason',btrim(p_reason)));
   RETURN jsonb_build_object('ok',true);
 END IF;
 IF p_action IS DISTINCT FROM 'close' THEN RAISE EXCEPTION 'Unbekannte Aktion'; END IF;

 PERFORM 1 FROM public.team_race_times WHERE event_id=v_link AND start_at IS NOT NULL ORDER BY team_id FOR UPDATE;
 IF NOT FOUND THEN
   IF EXISTS(SELECT 1 FROM public.bkl_result_events WHERE source_event_id=p_event_id)
   THEN RAISE EXCEPTION 'Für diesen BKL existiert bereits eine Ergebnisliste. Keine Ergebnisse wurden überschrieben.'; END IF;
   v_now:=clock_timestamp();
   INSERT INTO public.bkl_race_audit(event_id,actor_id,action,detail)
   VALUES(p_event_id,v_actor,'race_completed_empty',jsonb_build_object('teams',0));
   UPDATE public.bkl_event_state SET app_data=app_data||jsonb_build_object('status','completed','actualEnd',v_now)
   WHERE id=p_event_id;
   RETURN jsonb_build_object('ok',true,'teams',0);
 END IF;
 SELECT count(*) INTO v_open FROM public.team_race_times r LEFT JOIN public.teams t ON t.id=r.team_id AND t.event_id=v_link
  WHERE r.event_id=v_link AND r.start_at IS NOT NULL AND (t.id IS NULL OR (
    r.bkl_outcome IS NULL AND (r.finish_confirmed_at IS NULL OR r.provisional_finish_at IS NULL
      OR r.provisional_finish_at<r.start_at OR coalesce(r.finish_source,'') NOT IN ('manual','qr'))));
 IF v_open>0 THEN RAISE EXCEPTION 'Noch % offene Teams. Zielzeit bestätigen oder Ausfall/Disqualifikation erfassen.',v_open; END IF;
 SELECT id,published INTO v_result,v_published FROM public.bkl_result_events WHERE source_event_id=p_event_id FOR UPDATE;
 IF v_result IS NOT NULL AND (v_published OR EXISTS (SELECT 1 FROM public.bkl_result_rows WHERE result_event_id=v_result))
 THEN RAISE EXCEPTION 'Für diesen BKL existiert bereits eine Ergebnisliste. Keine Ergebnisse wurden überschrieben.'; END IF;

 v_now:=clock_timestamp();
 IF v_result IS NULL THEN
   INSERT INTO public.bkl_result_events(source_event_id,title,event_date,published)
   VALUES(p_event_id,btrim(v_event->>'name'),nullif(v_event->>'date','')::date,false) RETURNING id INTO v_result;
 END IF;
 INSERT INTO public.bkl_result_rows(result_event_id,source_team_id,team_name,raw_seconds,penalty_seconds,bonus_seconds,result_status)
 SELECT v_result,t.id,t.name,CASE WHEN r.bkl_outcome IS NULL THEN floor(extract(epoch FROM r.provisional_finish_at-r.start_at))::integer ELSE 0 END,
   CASE WHEN r.bkl_outcome IS NULL THEN (SELECT coalesce(sum(p.penalty_seconds),0)::integer FROM public.team_penalties p
     WHERE p.event_id=v_link AND p.team_id=r.team_id AND p.removed_at IS NULL) ELSE 0 END,
   CASE WHEN r.bkl_outcome IS NULL THEN greatest(0,coalesce(r.bonus_seconds,0)) ELSE 0 END,
   coalesce(r.bkl_outcome,'finished')
 FROM public.team_race_times r JOIN public.teams t ON t.id=r.team_id AND t.event_id=v_link
 WHERE r.event_id=v_link AND r.start_at IS NOT NULL;
 GET DIAGNOSTICS v_writes=ROW_COUNT;
 UPDATE public.bkl_result_events SET published=true,updated_at=v_now WHERE id=v_result;
 INSERT INTO public.bkl_race_audit(event_id,actor_id,action,detail)
 VALUES(p_event_id,v_actor,'race_completed',jsonb_build_object('result_id',v_result,'teams',v_writes));
 UPDATE public.bkl_event_state SET app_data=app_data||jsonb_build_object('status','completed','actualEnd',v_now)
 WHERE id=p_event_id;
 RETURN jsonb_build_object('ok',true,'result_id',v_result,'teams',v_writes);
END $function$;

CREATE OR REPLACE FUNCTION public.bkl_rehearsal_manage(p_event_id uuid, p_action text, p_team_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
 v_actor uuid:=auth.uid();
 v_event jsonb;
 v_team public.teams%ROWTYPE;
 v_count integer; v_ready integer;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR NOT public.is_admin()
  OR NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=v_actor AND p.account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Nur aktive Orga/Master'; END IF;
 SELECT app_data INTO v_event FROM public.bkl_event_state WHERE id=p_event_id FOR SHARE;
 IF v_event->>'type' IS DISTINCT FROM 'test' OR NOT bkl_team_internal.rehearsal_link_ok(
  p_event_id,coalesce((SELECT s.teams_event_id FROM public.bkl_race_settings s WHERE s.event_id=p_event_id),p_event_id))
 THEN RAISE EXCEPTION 'Nur ein privater Test-BKL mit eigener Teamzuordnung'; END IF;
 IF p_action='clock' THEN
   RETURN jsonb_build_array(jsonb_build_object(
     'server_now',clock_timestamp(),'started_at',v_event->>'actualStart','finished_at',v_event->>'actualEnd'));
 END IF;
 IF p_action='list' THEN
   RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id',t.id,'name',t.name,'status',t.status) ORDER BY t.name,t.id)
   FROM public.teams t WHERE t.event_id=p_event_id),'[]'::jsonb);
 END IF;
 IF coalesce(v_event->>'status','draft') NOT IN ('published','registration-open','registration-closed')
 THEN RAISE EXCEPTION 'Nur vor dem Start des Probelaufs möglich'; END IF;
 SELECT * INTO v_team FROM public.teams WHERE id=p_team_id AND event_id=p_event_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Testteam nicht gefunden'; END IF;
 IF p_action='confirm' THEN
   IF v_team.status='participation_confirmed' AND v_team.participation_confirmed_at IS NOT NULL
   THEN RETURN jsonb_build_object('ok',true,'already_confirmed',true); END IF;
   IF v_team.status<>'submitted' THEN RAISE EXCEPTION 'Team muss zuerst eingereicht werden'; END IF;
   SELECT count(*),count(*) FILTER (WHERE c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed
      AND u.email_confirmed_at IS NOT NULL AND p.account_locked IS NOT TRUE AND p.id IS NOT NULL
      AND extract(year FROM age(nullif(v_event->>'date','')::date,p.date_of_birth))>=coalesce(nullif(v_event->>'minAge','')::int,18)
      AND EXISTS (SELECT 1 FROM public.admin_memberships a WHERE a.user_id=m.user_id AND a.status='active' AND a.admin_role IN ('orga','master')))
   INTO v_count,v_ready
   FROM public.team_members m LEFT JOIN auth.users u ON u.id=m.user_id LEFT JOIN public.profiles p ON p.id=m.user_id
   LEFT JOIN public.bkl_participant_consents c ON c.event_id=p_event_id AND c.user_id=m.user_id
   WHERE m.team_id=p_team_id AND m.event_id=p_event_id AND m.status='active' AND m.removed_at IS NULL;
   IF v_count NOT BETWEEN 2 AND 4 OR v_count<>v_ready THEN RAISE EXCEPTION 'Nicht alle Testteilnehmenden erfüllen die Voraussetzungen'; END IF;
   UPDATE public.teams SET status='participation_confirmed',participation_confirmed_at=now(),updated_at=now() WHERE id=p_team_id;
   INSERT INTO public.bkl_security_audit(actor_id,action,details) VALUES(v_actor,'rehearsal_team_confirmed',jsonb_build_object('event_id',p_event_id,'team_id',p_team_id));
 ELSIF p_action='delete' THEN
   IF NOT public.is_master() THEN RAISE EXCEPTION 'Nur Master darf ein Testteam löschen'; END IF;
   IF EXISTS (SELECT 1 FROM public.team_race_times WHERE team_id=p_team_id)
      OR EXISTS (SELECT 1 FROM public.payments WHERE team_id=p_team_id)
      OR EXISTS (SELECT 1 FROM public.bkl_result_rows WHERE source_team_id=p_team_id)
   THEN RAISE EXCEPTION 'Testteam mit Zeit, Buchung oder Ergebnis wird nicht gelöscht'; END IF;
   DELETE FROM public.teams WHERE id=p_team_id AND event_id=p_event_id;
   INSERT INTO public.bkl_security_audit(actor_id,action,details) VALUES(v_actor,'rehearsal_team_deleted',jsonb_build_object('event_id',p_event_id,'team_id',p_team_id));
 ELSE RAISE EXCEPTION 'Unbekannte Aktion';
 END IF;
 RETURN jsonb_build_object('ok',true);
END $function$;

CREATE OR REPLACE FUNCTION public.bkl_team_action(p_event_id uuid, p_action text, p_team_id uuid DEFAULT NULL::uuid, p_team_name text DEFAULT NULL::text, p_consents jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$

DECLARE

 v_user uuid:=auth.uid();

 v_link uuid;

 v_team public.teams%ROWTYPE;

 v_member public.team_members%ROWTYPE;

 v_profile public.profiles%ROWTYPE;

 v_event jsonb;

 v_age int;

 v_date date;

 v_min_age int;

 v_count int;
 v_ready int;

BEGIN

 IF v_user IS NULL THEN

   RAISE EXCEPTION 'Bitte anmelden';

 END IF;


 SELECT *

 INTO v_profile

 FROM public.profiles

 WHERE id=v_user

   AND coalesce(account_locked,false)=false;

 IF NOT FOUND THEN

   RAISE EXCEPTION 'Profil fehlt oder Konto gesperrt';

 END IF;

 SELECT app_data

 INTO v_event

 FROM public.bkl_event_state
 WHERE id=p_event_id FOR SHARE;

 IF v_event IS NULL THEN

   RAISE EXCEPTION 'Veranstaltung nicht vorhanden';

 END IF;

 IF (coalesce(v_event->>'type','regular')='test') IS DISTINCT FROM public.is_admin()
    OR coalesce(auth.jwt()->>'is_anonymous','false')='true' THEN
   RAISE EXCEPTION 'Teilnahme für dieses Konto nicht zulässig';
 END IF;

 v_date:=nullif(v_event->>'date','')::date;

 v_min_age:=coalesce(nullif(v_event->>'minAge','')::int,18);

 IF v_date IS NULL OR v_profile.date_of_birth IS NULL THEN

   RAISE EXCEPTION 'Veranstaltungsdatum/Geburtsdatum fehlt';

 END IF;

 v_age:=extract(year from age(v_date,v_profile.date_of_birth));

 IF v_age<v_min_age THEN

   RAISE EXCEPTION 'Mindestalter am Veranstaltungstag nicht erreicht';

 END IF;

 SELECT coalesce(teams_event_id,p_event_id)

 INTO v_link

 FROM public.bkl_race_settings

 WHERE event_id=p_event_id;

 v_link:=coalesce(v_link,p_event_id);
 IF coalesce(v_event->>'type','regular')='test' AND
    NOT bkl_team_internal.rehearsal_link_ok(p_event_id,v_link) THEN
   RAISE EXCEPTION 'Test-BKL braucht eine eigene Teamzuordnung';
 END IF;

 -- Serialise reservation of the last place; retain the event lock until commit.
 IF p_action='submit' THEN
   PERFORM pg_advisory_xact_lock(hashtextextended('bkl-registration-capacity:'||v_link::text,0));
 END IF;
 IF p_action IS DISTINCT FROM 'my_team'
    AND bkl_registration_internal.effective_status(v_event,v_link,clock_timestamp()) <> 'registration-open' THEN
   RAISE EXCEPTION 'Anmeldung für diese Veranstaltung nicht geöffnet';
 END IF;
 IF p_action='my_team' AND v_event->>'status' NOT IN
   ('published','registration-open','registration-closed','running','completed','archived') THEN
   RETURN jsonb_build_object('ok',true,'team',null);
 END IF;

 IF NOT EXISTS(

   SELECT 1

   FROM public.events

   WHERE id=v_link

 ) THEN

   RAISE EXCEPTION

   'Team-Veranstaltungszuordnung fehlt: events(id) für diesen BKL nicht vorhanden. Bitte zuerst Zuordnung einrichten.';

 END IF;

 IF p_action='my_team' THEN

   SELECT t.*

   INTO v_team

   FROM public.team_members m

   JOIN public.teams t

     ON t.id=m.team_id

   WHERE m.user_id=v_user

     AND m.event_id=v_link

     AND m.status IN ('active','invited','requested')

     AND m.removed_at IS NULL

   ORDER BY m.created_at DESC

   LIMIT 1;

   IF v_team.id IS NULL THEN

     RETURN jsonb_build_object(

       'ok',true,

       'team',null

     );

   END IF;

   RETURN jsonb_build_object(

     'ok',true,

     'team',jsonb_build_object(

       'id',v_team.id,

       'name',v_team.name,

       'status',v_team.status,

       'captain_id',v_team.captain_id,

       'membership_status',(

         SELECT status

         FROM public.team_members

         WHERE team_id=v_team.id

           AND user_id=v_user

         LIMIT 1

       )

     )

   );

 ELSIF p_action='search' THEN

   RETURN jsonb_build_object(

     'ok',true,

     'teams',coalesce((

       SELECT jsonb_agg(

         jsonb_build_object(

           'id',t.id,

           'name',t.name,

           'status',t.status

         )

       )

       FROM public.teams t

       WHERE t.event_id=v_link

         AND t.status='forming'

         AND (

           nullif(trim(p_team_name),'') IS NULL

           OR t.name ILIKE '%'||trim(p_team_name)||'%'

         )

     ),'[]'::jsonb)

   );

 ELSIF p_action NOT IN (

   'create',

   'request',

   'accept_invitation',

   'submit',

   'invite',

   'approve_request'

 ) THEN

   RAISE EXCEPTION 'Unbekannte Aktion';

 END IF;

 -- Sperre für gleichzeitige Anträge desselben Nutzers

 -- pro Veranstaltung.

 PERFORM pg_advisory_xact_lock(

   hashtextextended(

     v_link::text||':'||v_user::text,

     0

   )

 );

 IF p_action='create' THEN

   IF length(trim(coalesce(p_team_name,'')))

      NOT BETWEEN 3 AND 80 THEN

     RAISE EXCEPTION

     'Teamname muss 3–80 Zeichen enthalten';

   END IF;

   IF EXISTS(

     SELECT 1

     FROM public.team_members

     WHERE event_id=v_link

       AND user_id=v_user

       AND status IN (

         'active',

         'invited',

         'requested'

       )

       AND removed_at IS NULL

   ) THEN

     RAISE EXCEPTION

     'Bereits einem Team zugeordnet oder Anfrage offen';

   END IF;

   INSERT INTO public.teams(

     event_id,

     name,

     captain_id,

     status

   )

   VALUES(

     v_link,

     trim(p_team_name),

     v_user,

     'forming'

   )

   RETURNING * INTO v_team;

   INSERT INTO public.team_members(

     team_id,

     event_id,

     user_id,

     status,

     is_captain,

     joined_at

   )

   VALUES(

     v_team.id,

     v_link,

     v_user,

     'active',

     true,

     now()

   );

   RETURN jsonb_build_object(

     'ok',true,

     'team_id',v_team.id,

     'message','Team gegründet'

   );

 END IF;

 IF p_team_id IS NULL THEN

   RAISE EXCEPTION 'Team fehlt';

 END IF;

 SELECT *

 INTO v_team

 FROM public.teams

 WHERE id=p_team_id

   AND event_id=v_link

 FOR UPDATE;

 IF NOT FOUND THEN

   RAISE EXCEPTION 'Team nicht gefunden';

 END IF;

 IF p_action IN ('invite','approve_request','accept_invitation','request') THEN
   SELECT count(*) INTO v_count FROM public.team_members
   WHERE team_id=v_team.id AND event_id=v_link AND status='active' AND removed_at IS NULL;
   IF v_count>=4 THEN RAISE EXCEPTION 'Das Team hat bereits vier Mitglieder'; END IF;
 END IF;
 IF p_action IN ('invite','approve_request') THEN

   IF v_team.captain_id<>v_user

      OR v_team.status<>'forming' THEN

     RAISE EXCEPTION

     'Nur Kapitän eines offenen Teams';

   END IF;

   IF p_action='invite' THEN

     IF p_team_name IS NULL

        OR NOT EXISTS(

          SELECT 1

          FROM public.profiles

          WHERE alias=trim(p_team_name)

        ) THEN

       RAISE EXCEPTION

       'Registrierter Alias nicht gefunden';

     END IF;

     IF EXISTS(

       SELECT 1

       FROM public.team_members

       WHERE event_id=v_link

         AND user_id=(

           SELECT id

           FROM public.profiles

           WHERE alias=trim(p_team_name)

         )

         AND status IN (

           'active',

           'invited',

           'requested'

         )

         AND removed_at IS NULL

     ) THEN

       RAISE EXCEPTION

       'Nutzer ist bereits zugeordnet';

     END IF;

     INSERT INTO public.team_members(

       team_id,

       event_id,

       user_id,

       status,

       is_captain

     )

     VALUES(

       v_team.id,

       v_link,

       (

         SELECT id

         FROM public.profiles

         WHERE alias=trim(p_team_name)

       ),

       'invited',

       false

     )

     ON CONFLICT(team_id,user_id)

     DO UPDATE SET

       status='invited',

       removed_at=NULL;

     RETURN jsonb_build_object(

       'ok',true,

       'message','Einladung hinterlegt'

     );

   END IF;

   IF p_team_name IS NULL THEN

     RAISE EXCEPTION 'Alias fehlt';

   END IF;

   UPDATE public.team_members

   SET

     status='active',

     joined_at=now()

   WHERE team_id=v_team.id

     AND status='requested'

     AND user_id=(

       SELECT id

       FROM public.profiles

       WHERE alias=trim(p_team_name)

     );

   IF NOT FOUND THEN

     RAISE EXCEPTION

     'Keine passende Beitrittsanfrage';

   END IF;

   RETURN jsonb_build_object(

     'ok',true,

     'message','Beitrittsanfrage angenommen'

   );

 END IF;

 IF p_action='request' THEN

   IF v_team.status<>'forming' THEN

     RAISE EXCEPTION

     'Team nimmt keine Anfragen an';

   END IF;

   IF EXISTS(

     SELECT 1

     FROM public.team_members

     WHERE event_id=v_link

       AND user_id=v_user

       AND status IN (

         'active',

         'invited',

         'requested'

       )

       AND removed_at IS NULL

   ) THEN

     RAISE EXCEPTION

     'Bereits Mitglied oder Anfrage offen';

   END IF;

   INSERT INTO public.team_members(

     team_id,

     event_id,

     user_id,

     status,

     is_captain

   )

   VALUES(

     v_team.id,

     v_link,

     v_user,

     'requested',

     false

   )

   ON CONFLICT(team_id,user_id)

   DO UPDATE SET

     status='requested',

     removed_at=NULL,

     is_captain=false;

   RETURN jsonb_build_object(

     'ok',true,

     'message','Beitrittsanfrage gesendet'

   );

 ELSIF p_action='accept_invitation' THEN
   IF v_team.status<>'forming' THEN RAISE EXCEPTION 'Team ist nicht mehr offen'; END IF;

   UPDATE public.team_members

   SET

     status='active',

     joined_at=now(),

     removed_at=NULL

   WHERE team_id=v_team.id

     AND user_id=v_user

     AND status='invited'

     AND removed_at IS NULL;

   IF NOT FOUND THEN

     RAISE EXCEPTION

     'Keine Einladung vorhanden';

   END IF;

   RETURN jsonb_build_object(

     'ok',true,

     'message','Einladung angenommen'

   );

 ELSIF p_action='submit' THEN

   IF v_team.captain_id<>v_user

      OR v_team.status<>'forming' THEN

     RAISE EXCEPTION

     'Nur Kapitän eines offenen Teams darf einreichen';

   END IF;

   SELECT count(*), count(*) FILTER (WHERE
     c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed
     AND p.id IS NOT NULL AND p.account_locked IS NOT TRUE
     AND u.email_confirmed_at IS NOT NULL
     AND extract(year FROM age(v_date,p.date_of_birth))>=v_min_age
     AND ((coalesce(v_event->>'type','regular')='test') = EXISTS (SELECT 1 FROM public.admin_memberships a
         WHERE a.user_id=m.user_id AND a.status='active' AND a.admin_role IN ('orga','master')))
   )
   INTO v_count,v_ready
   FROM public.team_members m
   LEFT JOIN public.bkl_participant_consents c ON c.event_id=p_event_id AND c.user_id=m.user_id
   LEFT JOIN public.profiles p ON p.id=m.user_id
   LEFT JOIN auth.users u ON u.id=m.user_id
   WHERE m.team_id=v_team.id AND m.event_id=v_link AND m.status='active' AND m.removed_at IS NULL;
   IF v_count NOT BETWEEN 2 AND 4 THEN RAISE EXCEPTION 'Ein Team benötigt zwei bis vier aktive Mitglieder'; END IF;
   IF v_count<>v_ready THEN
     IF EXISTS (
       SELECT 1 FROM public.team_members m
       LEFT JOIN public.bkl_participant_consents c ON c.event_id=p_event_id AND c.user_id=m.user_id
       WHERE m.team_id=v_team.id AND m.event_id=v_link AND m.status='active' AND m.removed_at IS NULL
       AND (c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed) IS NOT TRUE
     ) THEN
       RAISE EXCEPTION 'Persönliche Anmeldung fehlt: Jedes aktive Mitglied muss unter „Mein Team → Persönliche Anmeldung“ die vier Pflichtbestätigungen selbst speichern.';
     END IF;
     RAISE EXCEPTION 'Mindestens ein aktives Konto erfüllt eine Teilnahmevoraussetzung nicht. Bitte E-Mail-Bestätigung, Geburtsdatum und Kontostatus prüfen.';
   END IF;

   UPDATE public.teams

   SET

     status='submitted',

     submitted_at=now(),

     updated_at=now()

   WHERE id=v_team.id;

   RETURN jsonb_build_object(

     'ok',true,

     'message','Team zur Prüfung eingereicht'

   );

 END IF;

 RETURN jsonb_build_object('ok',false);

END $function$
;

CREATE OR REPLACE FUNCTION public.bkl_live_progress(p_event_id uuid)
 RETURNS TABLE(team_id uuid, team_name text, last_kind text, last_ref_id text, last_label text, last_scan_at timestamp with time zone, map_x numeric, map_y numeric)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$

WITH link AS (
 SELECT coalesce(r.teams_event_id,e.id) as team_event_id
 FROM public.bkl_event_state e
 LEFT JOIN public.bkl_race_settings r ON r.event_id=e.id
 WHERE e.id=p_event_id
   AND auth.uid() IS NOT NULL AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true'
   AND EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS NOT TRUE)
   AND (
     (coalesce(e.app_data->>'type','regular')='regular'
      AND e.app_data->>'status' IN ('published','registration-open','registration-closed','running','completed','archived')
      AND NOT EXISTS (
        SELECT 1 FROM public.bkl_event_state p LEFT JOIN public.bkl_race_settings pr ON pr.event_id=p.id
        WHERE p.id<>e.id AND coalesce(pr.teams_event_id,p.id)=coalesce(r.teams_event_id,e.id)
      ))
     OR (e.app_data->>'type'='test' AND public.is_admin()
         AND bkl_team_internal.rehearsal_link_ok(e.id,coalesce(r.teams_event_id,e.id)))
   )
),
ranked AS (

    SELECT

        s.team_id,

        s.kind,

        s.ref_id,

        s.scanned_at,

        q.label,

        q.map_x,

        q.map_y,

        row_number() OVER (

            PARTITION BY s.team_id

            ORDER BY

                CASE

                    WHEN s.kind IN ('target', 'finish', 'ziel')

                        THEN 2

                    WHEN s.kind = 'checkpoint'

                        THEN 1

                    ELSE 0

                END DESC,

                CASE

                    WHEN s.kind = 'checkpoint'

                        THEN coalesce(q.sequence_no, 0)

                    ELSE 0

                END DESC,

                s.scanned_at DESC

        ) AS rn

    FROM public.bkl_qr_scans s

    LEFT JOIN public.bkl_qr_tokens q

      ON q.event_id = s.event_id

     AND q.token = s.token

    WHERE s.event_id = p_event_id

      AND s.accepted = true

)

SELECT

    t.id,

    t.name,

    r.kind,

    r.ref_id,

    coalesce(r.label, 'START'),

    r.scanned_at,

    r.map_x,

    r.map_y

FROM public.teams t

CROSS JOIN link l

LEFT JOIN ranked r

  ON r.team_id = t.id

 AND r.rn = 1

WHERE t.event_id = l.team_event_id

  AND (

      public.is_admin()

      OR auth.uid() IS NOT NULL

  );

$function$
;
REVOKE EXECUTE ON FUNCTION public.bkl_live_progress(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.bkl_live_progress(uuid) TO authenticated;
commit;
