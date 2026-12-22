SET LOCAL lock_timeout='3s';
CREATE OR REPLACE FUNCTION bkl_team_internal.captain_control(p_event_id uuid, p_team_id uuid, p_action text, p_member_id uuid, p_member_revision text, p_team_revision text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
 v_actor uuid:=auth.uid(); v_event jsonb; v_link uuid; v_test boolean;
 v_team public.teams%rowtype; v_team_revision text; v_member public.team_members%rowtype; v_member_revision text;
BEGIN
 IF NOT coalesce(bkl_account_internal.active_session(),false) OR v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true'
 OR NOT EXISTS(SELECT 1 FROM public.profiles p JOIN auth.users u ON u.id=p.id WHERE p.id=v_actor AND p.account_locked IS NOT TRUE AND u.is_anonymous IS NOT TRUE)
 THEN RAISE EXCEPTION 'Aktives BKL-Konto erforderlich.' USING ERRCODE='42501'; END IF;
 IF p_action IS NULL OR p_action NOT IN ('transfer_captain','reject_request') OR p_member_id IS NULL OR p_member_revision IS NULL OR p_team_revision IS NULL
 THEN RAISE EXCEPTION 'Ungültige Teamaktion.'; END IF;
 SELECT e.app_data,coalesce(s.teams_event_id,e.id) INTO v_event,v_link FROM public.bkl_event_state e
 LEFT JOIN public.bkl_race_settings s ON s.event_id=e.id WHERE e.id=p_event_id FOR SHARE OF e;
 IF NOT FOUND OR coalesce(v_event->>'type','regular') NOT IN ('regular','test') OR coalesce(v_event->>'historicalEntry','false')='true'
 OR coalesce(v_event->>'status','') NOT IN ('published','registration-open','registration-closed')
 OR nullif(v_event->>'actualStart','') IS NOT NULL
 OR NOT EXISTS(SELECT 1 FROM public.events WHERE id=v_link)
 OR EXISTS(SELECT 1 FROM public.bkl_event_state x LEFT JOIN public.bkl_race_settings s ON s.event_id=x.id
 WHERE x.id<>p_event_id AND coalesce(s.teams_event_id,x.id)=v_link)
 THEN RAISE EXCEPTION 'Der BKL ist nicht mehr für Änderungen vor Einreichung verfügbar.'; END IF;
 v_test:=coalesce(v_event->>'type','regular')='test';
 IF v_test IS DISTINCT FROM coalesce(public.is_admin(),false)
 OR (v_test AND NOT bkl_team_internal.rehearsal_link_ok(p_event_id,v_link))
 THEN RAISE EXCEPTION 'Dieses Team ist für dein Konto nicht verfügbar.' USING ERRCODE='42501'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(v_link::text||':'||v_actor::text,0));
 SELECT t.* INTO v_team FROM public.teams t WHERE t.id=p_team_id AND t.event_id=v_link FOR UPDATE;
 IF NOT FOUND OR v_team.captain_id IS DISTINCT FROM v_actor THEN RAISE EXCEPTION 'Nur der aktuelle Kapitän darf diese Aktion durchführen.' USING ERRCODE='42501'; END IF;
 SELECT xmin::text INTO v_team_revision FROM public.teams WHERE id=p_team_id;
 IF v_team_revision IS DISTINCT FROM p_team_revision THEN RAISE EXCEPTION 'Team wurde geändert. Bitte neu laden.'; END IF;
 IF v_team.status<>'forming' OR v_team.submitted_at IS NOT NULL OR v_team.payment_confirmed_at IS NOT NULL OR v_team.participation_confirmed_at IS NOT NULL
 OR EXISTS(SELECT 1 FROM public.payments WHERE team_id=p_team_id)
 OR EXISTS(SELECT 1 FROM public.participation_approvals WHERE team_id=p_team_id)
 OR EXISTS(SELECT 1 FROM public.team_race_times WHERE team_id=p_team_id AND start_at IS NOT NULL)
 THEN RAISE EXCEPTION 'Dieses Team wurde bereits eingereicht oder gestartet.'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.team_members WHERE team_id=p_team_id AND event_id=v_link AND user_id=v_actor AND status='active' AND removed_at IS NULL AND is_captain)
 THEN RAISE EXCEPTION 'Aktive Kapitänsmitgliedschaft fehlt.'; END IF;
 SELECT m.* INTO v_member FROM public.team_members m WHERE m.id=p_member_id AND m.team_id=p_team_id AND m.event_id=v_link FOR UPDATE;
 IF NOT FOUND OR v_member.user_id=v_actor OR v_member.removed_at IS NOT NULL OR v_member.is_captain
 THEN RAISE EXCEPTION 'Die ausgewählte Mitgliedschaft ist nicht verfügbar.'; END IF;
 SELECT xmin::text INTO v_member_revision FROM public.team_members WHERE id=p_member_id;
 IF v_member_revision IS DISTINCT FROM p_member_revision THEN RAISE EXCEPTION 'Mitgliedschaft wurde geändert. Bitte neu laden.'; END IF;
 IF p_action='reject_request' THEN
   IF v_member.status<>'requested' THEN RAISE EXCEPTION 'Keine offene Beitrittsanfrage gefunden.'; END IF;
   UPDATE public.team_members SET status='removed',removed_at=clock_timestamp(),is_captain=false
   WHERE id=p_member_id AND team_id=p_team_id AND event_id=v_link AND status='requested' AND removed_at IS NULL;
   IF NOT FOUND THEN RAISE EXCEPTION 'Anfrage wurde bereits bearbeitet.'; END IF;
   -- No membership history is deleted. This frees the applicant to join again.
   UPDATE public.teams SET updated_at=clock_timestamp() WHERE id=p_team_id AND captain_id=v_actor AND status='forming';
   INSERT INTO public.bkl_security_audit(actor_id,action,details)
   VALUES(v_actor,'team_join_request_rejected',jsonb_build_object('event_id',p_event_id,'team_id',p_team_id,'target_user_id',v_member.user_id));
   RETURN jsonb_build_object('ok',true,'message','Beitrittsanfrage abgelehnt.');
 END IF;
 IF v_member.status<>'active' THEN RAISE EXCEPTION 'Kapitänsamt kann nur ein aktives Teammitglied übernehmen.'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.profiles p JOIN auth.users u ON u.id=p.id WHERE p.id=v_member.user_id AND p.account_locked IS NOT TRUE AND u.is_anonymous IS NOT TRUE AND u.email_confirmed_at IS NOT NULL)
 THEN RAISE EXCEPTION 'Das neue Kapitänskonto erfüllt die Teilnahmevoraussetzungen nicht.'; END IF;
 PERFORM public.bkl_check_participant_eligibility(v_member.user_id,p_event_id);
 -- The old captain remains an active member; the flags and parent captain_id
 -- are changed together inside the team lock. Audit failure rolls back all.
 UPDATE public.team_members SET is_captain=false
 WHERE team_id=p_team_id AND event_id=v_link AND user_id=v_actor AND status='active' AND removed_at IS NULL AND is_captain;
 IF NOT FOUND THEN RAISE EXCEPTION 'Kapitänsmitgliedschaft hat sich geändert.'; END IF;
 UPDATE public.team_members SET is_captain=true
 WHERE id=p_member_id AND team_id=p_team_id AND event_id=v_link AND status='active' AND removed_at IS NULL AND NOT is_captain;
 IF NOT FOUND THEN RAISE EXCEPTION 'Neues Kapitänskonto hat sich geändert.'; END IF;
 UPDATE public.teams SET captain_id=v_member.user_id,updated_at=clock_timestamp()
 WHERE id=p_team_id AND event_id=v_link AND captain_id=v_actor AND status='forming';
 IF NOT FOUND THEN RAISE EXCEPTION 'Team wurde bereits geändert.'; END IF;
 INSERT INTO public.bkl_security_audit(actor_id,action,details)
 VALUES(v_actor,'team_captain_transferred',jsonb_build_object('event_id',p_event_id,'team_id',p_team_id,'new_captain_id',v_member.user_id));
 RETURN jsonb_build_object('ok',true,'message','Kapitänsamt übertragen. Du bleibst Mitglied des Teams.');
END;
$function$;

CREATE OR REPLACE FUNCTION bkl_team_internal.own_overview(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  with viewer as (
    select p.id from public.profiles p
    where p.id = (select auth.uid()) and p.account_locked is not true
      and bkl_account_internal.active_session()
  ), event_scope as (
    select coalesce(s.teams_event_id,e.id) as team_event_id,e.app_data
    from public.bkl_event_state e
    left join public.bkl_race_settings s on s.event_id=e.id
    where e.id=p_event_id
      and e.app_data->>'status' in ('published','registration-open','registration-closed','running','completed','archived')
      and (coalesce(e.app_data->>'type','regular') <> 'test' OR (
        (SELECT public.is_admin()) AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true'
        AND bkl_team_internal.rehearsal_link_ok(p_event_id,coalesce(s.teams_event_id,e.id))
      ))
  ), chosen as (
    select t.id,t.event_id,t.name,t.status,t.captain_id,m.status as membership_status,v.id as viewer_id,
      case when t.captain_id=v.id AND t.status='forming' AND t.submitted_at IS NULL AND t.payment_confirmed_at IS NULL AND t.participation_confirmed_at IS NULL
        AND m.status='active' AND m.is_captain
        AND e.app_data->>'status' IN ('published','registration-open','registration-closed')
        AND nullif(e.app_data->>'actualStart','') IS NULL
        AND coalesce(e.app_data->>'historicalEntry','false')<>'true'
        AND (coalesce(e.app_data->>'type','regular')='test')=coalesce(public.is_admin(),false)
        AND NOT EXISTS(SELECT 1 FROM public.bkl_event_state x LEFT JOIN public.bkl_race_settings s ON s.event_id=x.id WHERE x.id<>p_event_id AND coalesce(s.teams_event_id,x.id)=e.team_event_id)
        THEN t.xmin::text ELSE NULL END as captain_control_revision
    from viewer v
    cross join event_scope e
    join public.team_members m on m.event_id=e.team_event_id and m.user_id=v.id
    join public.teams t on t.id=m.team_id and t.event_id=e.team_event_id
    where m.removed_at is null and m.status in ('active','invited','requested')
    order by (m.status='active') desc, m.created_at desc, m.id
    limit 1
  )
  select jsonb_build_object('ok',true,'team',(
    select jsonb_build_object(
      'id',c.id,'name',c.name,'status',c.status,'captain_id',
      case when c.captain_id=c.viewer_id then c.viewer_id else null end,
      'membership_status',c.membership_status,'captain_control_revision',c.captain_control_revision,'members',coalesce((
        select jsonb_agg(jsonb_build_object(
          'alias',p.alias,'status',m.status,'captain',c.captain_id=m.user_id,'self',m.user_id=c.viewer_id,
          'control_id',case when c.captain_control_revision IS NOT NULL AND m.user_id<>c.viewer_id AND m.status IN ('active','requested') AND NOT m.is_captain THEN m.id ELSE NULL END,
          'control_revision',case when c.captain_control_revision IS NOT NULL AND m.user_id<>c.viewer_id AND m.status IN ('active','requested') AND NOT m.is_captain THEN m.xmin::text ELSE NULL END,
          'ready',case when c.captain_id=c.viewer_id and m.status='active' then exists(
            select 1 from public.bkl_participant_consents a
            where a.event_id=p_event_id and a.user_id=m.user_id
              and a.terms_accepted and a.rules_accepted and a.risks_accepted and a.accuracy_confirmed
          ) else null end
        ) order by (c.captain_id=m.user_id) desc, lower(p.alias), m.id)
        from public.team_members m
        join public.profiles p on p.id=m.user_id
        where c.membership_status='active'
          and m.team_id=c.id and m.event_id=c.event_id and m.removed_at is null
          and (m.status='active' or (c.captain_id=c.viewer_id and m.status in ('invited','requested')))
      ),'[]'::jsonb)
    ) from chosen c
  ));
$function$;

CREATE OR REPLACE FUNCTION public.bkl_accept_replacement_offer(p_event uuid, p_offer uuid, p_documents jsonb, p_terms boolean, p_rules boolean, p_privacy boolean, p_risks boolean, p_alcohol boolean, p_accuracy boolean, p_photo boolean DEFAULT false)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE actor uuid:=auth.uid(); o bkl_replacement_internal.offers%ROWTYPE; d jsonb;
BEGIN
 IF NOT coalesce(bkl_account_internal.active_session(),false) OR actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR
 NOT (p_terms IS TRUE AND p_rules IS TRUE AND p_privacy IS TRUE AND p_risks IS TRUE AND p_alcohol IS TRUE AND p_accuracy IS TRUE)
 THEN RETURN false; END IF;
 PERFORM 1 FROM public.bkl_event_state WHERE id=p_event AND coalesce(app_data->>'type','regular')='regular' FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 SELECT * INTO o FROM bkl_replacement_internal.offers WHERE id=p_offer AND source_event_id=p_event AND incoming_id=actor FOR UPDATE;
 IF NOT FOUND OR o.status NOT IN ('pending','accepted') OR o.expires_at<=clock_timestamp()
 OR bkl_replacement_internal.eligibility(p_event,o.team_id,o.outgoing_id,actor,o.requested_by)<>'eligible_for_offer' THEN RETURN false; END IF;
 d:=bkl_registration_internal.lock_regular_consent_snapshot(p_event);
 IF bkl_registration_internal.consent_revision_verdict(p_event,false,true,d,p_documents)<>'complete'
 OR o.materials IS DISTINCT FROM d-'event_name' THEN RETURN false; END IF;
 IF o.status='accepted' THEN
   RETURN EXISTS(SELECT 1 FROM public.bkl_participant_consents c WHERE c.event_id=p_event AND c.user_id=actor
    AND bkl_registration_internal.consent_revision_verdict(p_event,false,c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed,d,c.accepted_documents)='complete');
 END IF;
 INSERT INTO public.bkl_participant_consents(event_id,user_id,terms_accepted,rules_accepted,risks_accepted,accuracy_confirmed,photo_consent,accepted_at,accepted_documents)
 VALUES(p_event,actor,true,true,true,true,coalesce(p_photo,false),clock_timestamp(),d)
 ON CONFLICT(event_id,user_id) DO UPDATE SET terms_accepted=true,rules_accepted=true,risks_accepted=true,accuracy_confirmed=true,
 photo_consent=excluded.photo_consent,accepted_at=excluded.accepted_at,accepted_documents=excluded.accepted_documents;
 UPDATE bkl_replacement_internal.offers SET status='accepted',accepted_at=clock_timestamp() WHERE id=o.id;
 RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.bkl_my_replacement_notices()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',n.id,'title',n.title,'message',n.message,'created_at',n.created_at) ORDER BY n.created_at DESC),'[]'::jsonb)
 FROM (SELECT * FROM public.notifications WHERE user_id=auth.uid() AND notification_type='participant_replacement' AND bkl_account_internal.active_session()
 AND EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS NOT TRUE)
 AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true' ORDER BY created_at DESC LIMIT 50) n
$function$;

CREATE OR REPLACE FUNCTION public.bkl_my_replacement_offer(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 SELECT jsonb_build_object('id',o.id,'event_id',o.source_event_id,'team_name',t.name,'status',o.status,'expires_at',o.expires_at,'documents',o.materials)
 FROM bkl_replacement_internal.offers o JOIN public.teams t ON t.id=o.team_id
 WHERE o.source_event_id=p_event_id AND o.incoming_id=auth.uid() AND bkl_account_internal.active_session() AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true'
 AND o.status IN ('pending','accepted') AND o.expires_at>statement_timestamp() AND o.materials=bkl_replacement_internal.current_materials(p_event_id)
 AND bkl_replacement_internal.eligibility(p_event_id,o.team_id,o.outgoing_id,o.incoming_id,o.requested_by)='eligible_for_offer';
$function$;

CREATE OR REPLACE FUNCTION public.bkl_orga_replacement(p_event uuid, p_team uuid, p_action text DEFAULT 'list'::text, p_outgoing uuid DEFAULT NULL::uuid, p_email text DEFAULT NULL::text, p_reason text DEFAULT NULL::text, p_offer uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE actor uuid:=auth.uid(); linked uuid; t text; v_in uuid; v_offer uuid;
BEGIN
 IF NOT coalesce(bkl_account_internal.active_session(),false) OR actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR NOT EXISTS(
 SELECT 1 FROM public.admin_memberships a JOIN public.profiles p ON p.id=a.user_id JOIN auth.users u ON u.id=p.id
 WHERE u.is_anonymous IS NOT TRUE AND a.user_id=actor AND a.status='active' AND a.admin_role IN ('orga','master') AND p.account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Keine Berechtigung'; END IF;
 IF p_action NOT IN ('list','create','complete') THEN RAISE EXCEPTION 'Ungültige Aktion'; END IF;
 SELECT coalesce(s.teams_event_id,e.id),e.app_data->>'status' INTO linked,t FROM public.bkl_event_state e
 LEFT JOIN public.bkl_race_settings s ON s.event_id=e.id WHERE e.id=p_event AND coalesce(e.app_data->>'type','regular')='regular'
 FOR UPDATE OF e;
 IF linked IS NULL OR t NOT IN ('published','registration-open','registration-closed','running') OR EXISTS(
 SELECT 1 FROM public.bkl_event_state e LEFT JOIN public.bkl_race_settings s ON s.event_id=e.id
 WHERE e.id<>p_event AND coalesce(s.teams_event_id,e.id)=linked)
 OR NOT EXISTS(SELECT 1 FROM public.teams WHERE id=p_team AND event_id=linked)
 THEN RAISE EXCEPTION 'Kein eindeutig zugeordneter regulärer BKL'; END IF;
 IF p_action='create' THEN
   IF btrim(coalesce(p_email,''))='' THEN RAISE EXCEPTION 'E-Mail-Adresse des Ersatzkontos erforderlich'; END IF;
   SELECT (array_agg(id))[1] INTO v_in FROM auth.users WHERE lower(btrim(email))=lower(btrim(p_email)) AND email_confirmed_at IS NOT NULL AND is_anonymous IS NOT TRUE HAVING count(*)=1;
   IF v_in IS NULL OR bkl_replacement_internal.eligibility(p_event,p_team,p_outgoing,v_in,actor)<>'eligible_for_offer'
   THEN RAISE EXCEPTION 'Wechsel nicht möglich. Prüfe Konto, Alter, Teamstatus, Kapitän und Rennstart.'; END IF;
   PERFORM bkl_registration_internal.lock_regular_consent_snapshot(p_event);
   v_offer:=bkl_replacement_internal.create_offer(p_event,p_team,p_outgoing,v_in,p_reason);
   IF v_offer IS NULL THEN RAISE EXCEPTION 'Unterlagen fehlen oder eine offene Anfrage besteht bereits.'; END IF;
   RETURN jsonb_build_object('ok',true,'id',v_offer);
 ELSIF p_action='complete' THEN
   IF NOT EXISTS(SELECT 1 FROM bkl_replacement_internal.offers WHERE id=p_offer AND source_event_id=p_event AND team_id=p_team) THEN RAISE EXCEPTION 'Anfrage gehört nicht zu diesem Team'; END IF;
   v_offer:=bkl_replacement_internal.complete_offer(p_event,p_offer);
   IF v_offer IS NULL THEN RAISE EXCEPTION 'Wechsel noch nicht möglich. Prüfe Zustimmung, Unterlagen und Rennstart.'; END IF;
   RETURN jsonb_build_object('ok',true,'id',v_offer,'mail_status',coalesce((SELECT CASE WHEN m.sent_at IS NOT NULL THEN 'sent' WHEN m.last_error IS NOT NULL THEN 'error' ELSE 'queued' END FROM bkl_replacement_internal.mail_intents m WHERE m.replacement_id=v_offer),'unknown'));
 END IF;
 RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id',o.id,'outgoing',o.outgoing_id,'incoming_name',coalesce(nullif(p.alias,''),concat_ws(' ',p.first_name,p.last_name)),
 'status',CASE WHEN o.status IN ('pending','accepted') AND (o.expires_at<=clock_timestamp() OR o.materials IS DISTINCT FROM bkl_replacement_internal.current_materials(p_event)) THEN 'expired' ELSE o.status END,'expires_at',o.expires_at,'mail_status',CASE WHEN m.sent_at IS NOT NULL THEN 'sent' WHEN m.last_error IS NOT NULL THEN 'error' WHEN m.replacement_id IS NOT NULL THEN 'queued' ELSE NULL END) ORDER BY o.created_at DESC)
 FROM bkl_replacement_internal.offers o JOIN public.profiles p ON p.id=o.incoming_id LEFT JOIN bkl_replacement_internal.mail_intents m on m.replacement_id=o.replacement_id WHERE o.source_event_id=p_event AND o.team_id=p_team),'[]'::jsonb);
END;
$function$;

