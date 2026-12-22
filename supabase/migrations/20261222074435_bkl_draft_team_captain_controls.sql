SET LOCAL lock_timeout='3s';
-- Only a current captain of an unsubmitted team may transfer captaincy or reject
-- a pending request, with an exact membership and team revision from own_overview.
CREATE FUNCTION bkl_team_internal.captain_control(p_event_id uuid,p_team_id uuid,p_action text,p_member_id uuid,p_member_revision text,p_team_revision text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_actor uuid:=auth.uid(); v_event jsonb; v_link uuid; v_test boolean;
 v_team public.teams%rowtype; v_team_revision text; v_member public.team_members%rowtype; v_member_revision text;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true'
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
$f$;
REVOKE ALL ON FUNCTION bkl_team_internal.captain_control(uuid,uuid,text,uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION bkl_team_internal.captain_control(uuid,uuid,text,uuid,text,text) TO authenticated;
CREATE FUNCTION public.bkl_team_captain_control(p_event_id uuid,p_team_id uuid,p_action text,p_member_id uuid,p_member_revision text,p_team_revision text)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $f$
 SELECT bkl_team_internal.captain_control(p_event_id,p_team_id,p_action,p_member_id,p_member_revision,p_team_revision);
$f$;
REVOKE ALL ON FUNCTION public.bkl_team_captain_control(uuid,uuid,text,uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.bkl_team_captain_control(uuid,uuid,text,uuid,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION bkl_team_internal.own_overview(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  with viewer as (
    select p.id from public.profiles p
    where p.id = (select auth.uid()) and p.account_locked is not true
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
$function$
;
