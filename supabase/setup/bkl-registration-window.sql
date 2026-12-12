-- Compute one effective status in Polcher local time. No cron and no permanent
-- status flip for a full event: raising the limit may reopen it within the window.
begin;
create schema if not exists bkl_registration_internal;
revoke all on schema bkl_registration_internal from public, anon, authenticated;
create or replace function bkl_registration_internal.berlin_time(p_value text)
returns timestamptz language plpgsql stable set search_path = '' as $$
declare v_local timestamp; v_absolute timestamptz;
begin
  if p_value is null or p_value !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2})?$' then return null; end if;
  v_local:=p_value::timestamp;
  v_absolute:=v_local at time zone 'Europe/Berlin';
  if v_absolute at time zone 'Europe/Berlin' <> v_local
     or (v_absolute - interval '1 hour') at time zone 'Europe/Berlin' = v_local
     or (v_absolute + interval '1 hour') at time zone 'Europe/Berlin' = v_local then return null; end if;
  return v_absolute;
exception when datetime_field_overflow or invalid_datetime_format then return null;
end;
$$;
create or replace function bkl_registration_internal.capacity_used(p_link uuid)
returns bigint language sql stable set search_path = '' as $$
  select count(*) from public.teams
    where event_id=p_link and status in ('submitted','payment_open','payment_confirmed','participation_confirmed','review_required')
$$;
create or replace function bkl_registration_internal.effective_status(p_event jsonb,p_link uuid,p_now timestamptz)
returns text language plpgsql stable set search_path = '' as $$
declare
  v_status text:=coalesce(p_event->>'status','draft');
  v_open timestamptz:=bkl_registration_internal.berlin_time(p_event->>'regOpen');
  v_close timestamptz:=bkl_registration_internal.berlin_time(p_event->>'regClose');
  v_limit text:=p_event->>'teamLimit';
begin
  if v_status not in ('published','registration-open') then return v_status; end if;
  if (nullif(p_event->>'regOpen','') is not null and v_open is null)
      or (nullif(p_event->>'regClose','') is not null and v_close is null)
      or (v_open is not null and v_close is not null and v_open>=v_close) then return 'registration-closed'; end if;
  if v_close is not null and p_now>=v_close then return 'registration-closed'; end if;
  if (v_open is null and v_status='published') or (v_open is not null and p_now<v_open) then return 'published'; end if;
  if coalesce(v_limit,'') ~ '^[1-9][0-9]{0,8}$'
     and bkl_registration_internal.capacity_used(p_link)>=v_limit::integer then return 'registration-closed'; end if;
  return 'registration-open';
end;
$$;
revoke all on function bkl_registration_internal.berlin_time(text),
 bkl_registration_internal.capacity_used(uuid),
 bkl_registration_internal.effective_status(jsonb,uuid,timestamptz) from public, anon, authenticated;

-- Do not invalidate existing reservations when a master revises a limit.
create or replace function bkl_registration_internal.protect_limit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_limit text:=new.app_data->>'teamLimit'; v_link uuid;
begin
  if old.app_data->>'teamLimit' is not distinct from v_limit then return new; end if;
  if coalesce(v_limit,'') !~ '^[1-9][0-9]{0,8}$' then
    raise exception 'Das Teamlimit muss eine positive ganze Zahl sein';
  end if;
  v_link:=coalesce((select teams_event_id from public.bkl_race_settings where event_id=new.id),new.id);
  if bkl_registration_internal.capacity_used(v_link)>v_limit::integer then
    raise exception 'Das neue Limit liegt unter der Zahl bereits angemeldeter Teams';
  end if;
  return new;
end;
$$;
revoke all on function bkl_registration_internal.protect_limit() from public, anon, authenticated;
drop trigger if exists bkl_registration_limit_guard on public.bkl_event_state;
create trigger bkl_registration_limit_guard before update of app_data on public.bkl_event_state
 for each row execute function bkl_registration_internal.protect_limit();

create or replace function public.bkl_registration_status(p_event_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select bkl_registration_internal.effective_status(e.app_data,coalesce(r.teams_event_id,e.id),statement_timestamp())
  from public.bkl_event_state e left join public.bkl_race_settings r on r.event_id=e.id
  where e.id=p_event_id and e.app_data->>'status' in ('published','registration-open','registration-closed')
    and coalesce(e.app_data->>'type','regular')<>'test'
$$;
revoke all on function public.bkl_registration_status(uuid) from public, anon, authenticated;
grant execute on function public.bkl_registration_status(uuid) to anon, authenticated;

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

 IF public.is_admin() THEN

   RAISE EXCEPTION 'Orga/Master dürfen nicht teilnehmen';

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

 IF coalesce(v_event->>'type','regular')='test' THEN

   RAISE EXCEPTION 'Keine öffentliche Anmeldung zur Testveranstaltung';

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
     AND NOT EXISTS (SELECT 1 FROM public.admin_memberships a
         WHERE a.user_id=m.user_id AND a.status='active' AND a.admin_role IN ('orga','master'))
   )
   INTO v_count,v_ready
   FROM public.team_members m
   LEFT JOIN public.bkl_participant_consents c ON c.event_id=p_event_id AND c.user_id=m.user_id
   LEFT JOIN public.profiles p ON p.id=m.user_id
   LEFT JOIN auth.users u ON u.id=m.user_id
   WHERE m.team_id=v_team.id AND m.event_id=v_link AND m.status='active' AND m.removed_at IS NULL;
   IF v_count NOT BETWEEN 2 AND 4 THEN RAISE EXCEPTION 'Ein Team benötigt zwei bis vier aktive Mitglieder'; END IF;
   IF v_count<>v_ready THEN RAISE EXCEPTION 'Nicht alle Mitglieder erfüllen Altersprüfung, E-Mail-Bestätigung und Pflichtbestätigungen'; END IF;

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

END $function$;
CREATE OR REPLACE FUNCTION public.bkl_participant_register(p_event_id uuid, p_terms boolean, p_rules boolean, p_risks boolean, p_accuracy boolean, p_photo boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$

DECLARE

 v_user uuid:=auth.uid();

 v_data jsonb;

 v_date date;

 v_min int;

 v_birth date;

BEGIN

 IF v_user IS NULL OR public.is_admin() THEN

   RAISE EXCEPTION 'Teilnahme nicht zulässig';

 END IF;

 IF NOT (

   coalesce(p_terms,false)

   AND coalesce(p_rules,false)

   AND coalesce(p_risks,false)

   AND coalesce(p_accuracy,false)

 ) THEN

   RAISE EXCEPTION

   'Alle Pflichtbestätigungen erforderlich';

 END IF;

 SELECT app_data

 INTO v_data

 FROM public.bkl_event_state
 WHERE id=p_event_id FOR SHARE;

 IF v_data IS NULL OR coalesce(v_data->>'type','regular')='test'
    OR bkl_registration_internal.effective_status(v_data,coalesce(
      (SELECT r.teams_event_id FROM public.bkl_race_settings r WHERE r.event_id=p_event_id),p_event_id),
      clock_timestamp())<>'registration-open' THEN

   RAISE EXCEPTION

   'Anmeldung nicht geöffnet';

 END IF;

 v_date:=nullif(v_data->>'date','')::date;

 v_min:=coalesce(

   nullif(v_data->>'minAge','')::int,

   18

 );

 SELECT date_of_birth

 INTO v_birth

 FROM public.profiles

 WHERE id=v_user

   AND coalesce(account_locked,false)=false;

 IF v_birth IS NULL

    OR v_date IS NULL

    OR extract(year from age(v_date,v_birth))<v_min THEN

   RAISE EXCEPTION

   'Teilnahmeberechtigung fehlt';

 END IF;

 INSERT INTO public.bkl_participant_consents(

   event_id,

   user_id,

   terms_accepted,

   rules_accepted,

   risks_accepted,

   accuracy_confirmed,

   photo_consent

 )

 VALUES(

   p_event_id,

   v_user,

   true,

   true,

   true,

   true,

   coalesce(p_photo,false)

 )

 ON CONFLICT(event_id,user_id)

 DO UPDATE SET

   terms_accepted=true,

   rules_accepted=true,

   risks_accepted=true,

   accuracy_confirmed=true,

   photo_consent=excluded.photo_consent,

   accepted_at=now();

 RETURN jsonb_build_object(

   'ok',true,

   'message','Persönliche Bestätigungen gespeichert'

 );

END $function$;

commit;
