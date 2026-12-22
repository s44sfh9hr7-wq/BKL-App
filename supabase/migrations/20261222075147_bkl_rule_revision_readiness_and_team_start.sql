SET LOCAL lock_timeout='3s';
-- Exact anchored modifications to current installed definitions, preserving other approved changes.
DO $patch$ DECLARE v_src text; v_old text; v_new text; BEGIN
 v_src:=pg_get_functiondef('public.bkl_team_action(uuid,text,uuid,text,jsonb)'::regprocedure);
 v_old:=$before$   LEFT JOIN auth.users u ON u.id=m.user_id
   CROSS JOIN LATERAL (
     SELECT bkl_registration_internal.consent_revision_verdict(p_event_id,v_test_consent,
       c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed,
       v_consent_documents,c.accepted_documents) AS verdict
$before$;
 v_new:=$after$   LEFT JOIN auth.users u ON u.id=m.user_id
   CROSS JOIN LATERAL (
     SELECT bkl_registration_internal.consent_readiness_verdict(p_event_id,m.user_id,v_test_consent,
       c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed,
       v_consent_documents,c.accepted_documents) AS verdict
$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: public.bkl_team_action'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 EXECUTE v_src;
 v_src:=pg_get_functiondef('bkl_mail_internal.regular_payment_admin(uuid,uuid,text,numeric,uuid)'::regprocedure);
 v_old:=$before$      left join public.profiles p on p.id=m.user_id
      cross join lateral (
        select bkl_registration_internal.consent_revision_verdict(p_event_id,false,
          c.terms_accepted and c.rules_accepted and c.risks_accepted and c.accuracy_confirmed,
          v_documents,c.accepted_documents) as verdict
$before$;
 v_new:=$after$      left join public.profiles p on p.id=m.user_id
      cross join lateral (
        select bkl_registration_internal.consent_readiness_verdict(p_event_id,m.user_id,false,
          c.terms_accepted and c.rules_accepted and c.risks_accepted and c.accuracy_confirmed,
          v_documents,c.accepted_documents) as verdict
$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: bkl_mail_internal.regular_payment_admin'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 EXECUTE v_src;
 v_src:=pg_get_functiondef('public.bkl_participant_register_versioned(uuid,jsonb,boolean,boolean,boolean,boolean,boolean,boolean,boolean)'::regprocedure);
 v_old:=$before$ v_team_status text;
 v_renew boolean;
 v_old_documents jsonb;
 v_old_flags boolean;
$before$;
 v_new:=$after$ v_team_status text;
 v_renew boolean;
 v_confirmed_renew boolean;
 v_old_documents jsonb;
 v_old_flags boolean;
$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: public.bkl_participant_register_versioned'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 v_old:=$before$   RAISE EXCEPTION 'Anmeldung nicht geöffnet';
 END IF;
 v_renew:=bkl_registration_internal.effective_status(v_event,v_link,clock_timestamp())='registration-closed'
          AND v_event->>'status' IN ('published','registration-open','registration-closed');
 IF v_renew THEN
   IF EXISTS (
$before$;
 v_new:=$after$   RAISE EXCEPTION 'Anmeldung nicht geöffnet';
 END IF;
 v_confirmed_renew := v_event->>'status' IN ('published','registration-open','registration-closed','running')
  AND EXISTS(SELECT 1 FROM bkl_registration_internal.rule_change_history h WHERE h.event_id=p_event_id AND h.mode='renew')
  AND EXISTS(SELECT 1 FROM public.teams t JOIN public.team_members m ON m.team_id=t.id AND m.event_id=t.event_id
    WHERE t.event_id=v_link AND t.status='participation_confirmed' AND m.user_id=v_user
    AND m.status='active' AND m.removed_at IS NULL
    AND NOT EXISTS(SELECT 1 FROM public.team_race_times rt WHERE rt.event_id=v_link AND rt.team_id=t.id AND rt.start_at IS NOT NULL));
 v_renew:=v_confirmed_renew OR
 (bkl_registration_internal.effective_status(v_event,v_link,clock_timestamp())='registration-closed'
          AND v_event->>'status' IN ('published','registration-open','registration-closed'));
 IF v_renew THEN
   IF EXISTS (
$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: public.bkl_participant_register_versioned'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 v_old:=$before$   WHERE t.event_id=v_link AND m.user_id=v_user AND m.status='active' AND m.removed_at IS NULL
   FOR UPDATE OF t;
   IF NOT FOUND OR v_team_status NOT IN ('submitted','payment_open')
      OR (SELECT count(*) FROM public.team_members m
          WHERE m.event_id=v_link AND m.user_id=v_user AND m.status='active' AND m.removed_at IS NULL)<>1
$before$;
 v_new:=$after$   WHERE t.event_id=v_link AND m.user_id=v_user AND m.status='active' AND m.removed_at IS NULL
   FOR UPDATE OF t;
   IF NOT FOUND OR (v_team_status NOT IN ('submitted','payment_open') AND NOT (v_team_status='participation_confirmed' AND v_confirmed_renew))
      OR (SELECT count(*) FROM public.team_members m
          WHERE m.event_id=v_link AND m.user_id=v_user AND m.status='active' AND m.removed_at IS NULL)<>1
$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: public.bkl_participant_register_versioned'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 EXECUTE v_src;
 v_src:=pg_get_functiondef('bkl_team_internal.own_registration_status(uuid)'::regprocedure);
 v_old:=$before$  had_personal_confirmation boolean := false;
  accepted_documents jsonb;
begin
  if viewer is null or coalesce(auth.jwt()->>'is_anonymous','false')='true' then
$before$;
 v_new:=$after$  had_personal_confirmation boolean := false;
  accepted_documents jsonb;
  v_team_id uuid;
  v_confirmed_renew boolean;
  v_snapshot jsonb;
begin
  if viewer is null or coalesce(auth.jwt()->>'is_anonymous','false')='true' then
$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: bkl_team_internal.own_registration_status'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 v_old:=$before$  if extract(year from age(meeting_date,birth))<min_age then return jsonb_build_object('access','underage','min_age',min_age); end if;

  select case when m.removed_at is not null then 'removed' else m.status::text end,t.status::text,t.name
    into roster_status,registration_state,team_name
  from public.team_members m
  join public.teams t on t.id=m.team_id and t.event_id=m.event_id
$before$;
 v_new:=$after$  if extract(year from age(meeting_date,birth))<min_age then return jsonb_build_object('access','underage','min_age',min_age); end if;

  select case when m.removed_at is not null then 'removed' else m.status::text end,t.status::text,t.name,t.id
    into roster_status,registration_state,team_name,v_team_id
  from public.team_members m
  join public.teams t on t.id=m.team_id and t.event_id=m.event_id
$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: bkl_team_internal.own_registration_status'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 v_old:=$before$  personal_complete := coalesce(personal_complete,false);
  had_personal_confirmation := personal_complete;
  if not is_test and roster_status='active'
     and event_data->>'status' in ('published','registration-open','registration-closed')
     and registration_state is distinct from 'participation_confirmed' then
    documents_state := bkl_registration_internal.consent_revision_verdict(
      p_event_id,false,personal_complete,
      bkl_registration_internal.approved_consent_snapshot(p_event_id),accepted_documents);
    personal_complete := documents_state='complete';
  end if;
$before$;
 v_new:=$after$  personal_complete := coalesce(personal_complete,false);
  had_personal_confirmation := personal_complete;
  v_confirmed_renew := not is_test and roster_status='active' AND registration_state='participation_confirmed'
   AND event_data->>'status' IN ('published','registration-open','registration-closed','running')
   AND EXISTS(SELECT 1 FROM bkl_registration_internal.rule_change_history h WHERE h.event_id=p_event_id AND h.mode='renew')
   AND NOT EXISTS(SELECT 1 FROM public.team_race_times rt WHERE rt.event_id=linked AND rt.team_id=v_team_id AND rt.start_at IS NOT NULL);
  if not is_test and roster_status='active'
     and ((event_data->>'status' in ('published','registration-open','registration-closed')
     and registration_state is distinct from 'participation_confirmed') or v_confirmed_renew) then
    v_snapshot:=bkl_registration_internal.approved_consent_snapshot(p_event_id);
    documents_state := bkl_registration_internal.consent_readiness_verdict(
      p_event_id,viewer,false,personal_complete,v_snapshot,accepted_documents);
    personal_complete := documents_state='complete';
  end if;
$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: bkl_team_internal.own_registration_status'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 v_old:=$before$  -- This describes only the signed-in viewer. Server save repeats all checks
  -- under locks; this status call does not authorize or mutate anything.
  renewal_allowed := coalesce(NOT is_test AND effective='registration-closed'
    AND event_data->>'status' IN ('published','registration-open','registration-closed')
    AND coalesce(event_data->>'historicalEntry','false')<>'true'
    AND roster_status='active' AND registration_state IN ('submitted','payment_open')
    AND had_personal_confirmation AND documents_state='outdated'
    AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id=viewer AND u.email_confirmed_at IS NOT NULL
$before$;
 v_new:=$after$  -- This describes only the signed-in viewer. Server save repeats all checks
  -- under locks; this status call does not authorize or mutate anything.
  renewal_allowed := coalesce(NOT is_test AND (v_confirmed_renew OR (effective='registration-closed'
    AND event_data->>'status' IN ('published','registration-open','registration-closed')
    AND registration_state IN ('submitted','payment_open')))
    AND coalesce(event_data->>'historicalEntry','false')<>'true'
    AND roster_status='active'
    AND had_personal_confirmation AND documents_state='outdated'
    AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id=viewer AND u.email_confirmed_at IS NOT NULL
$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: bkl_team_internal.own_registration_status'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 v_old:=$before$    'access','ok','renewal_allowed',renewal_allowed,'membership',roster_status,'team_status',registration_state,
    'team_name',case when roster_status in ('active','requested','invited') then team_name else null end,
    'consents_complete',personal_complete,'documents_state',documents_state,'registration_open',effective='registration-open'
  );
end;
$before$;
 v_new:=$after$    'access','ok','renewal_allowed',renewal_allowed,'membership',roster_status,'team_status',registration_state,
    'team_name',case when roster_status in ('active','requested','invited') then team_name else null end,
    'consents_complete',personal_complete,'documents_state',documents_state,
    'accepted_previous_rules',coalesce(documents_state='complete' AND accepted_documents->'rules' IS DISTINCT FROM v_snapshot->'rules',false),
    'registration_open',effective='registration-open'
  );
end;
$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: bkl_team_internal.own_registration_status'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 EXECUTE v_src;
 v_src:=pg_get_functiondef('public.bkl_race_manage(uuid,text,text,uuid,uuid,text,uuid)'::regprocedure);
 v_old:=$before$   where t.event_id=v_link
     and t.status='participation_confirmed' and t.participation_confirmed_at is not null
     and (v_mode='mass' or (v_mode='group' and a.group_id=p_group_id) or (v_mode='individual' and t.id=p_team_id))
     and not exists(select 1 from public.team_race_times rt where rt.event_id=v_link and rt.team_id=t.id);
$before$;
 v_new:=$after$   where t.event_id=v_link
     and t.status='participation_confirmed' and t.participation_confirmed_at is not null
     and bkl_registration_internal.team_rule_renewal_ready(p_event_id,t.id)
     and (v_mode='mass' or (v_mode='group' and a.group_id=p_group_id) or (v_mode='individual' and t.id=p_team_id))
     and not exists(select 1 from public.team_race_times rt where rt.event_id=v_link and rt.team_id=t.id);
$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: public.bkl_race_manage'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 EXECUTE v_src;
 v_src:=pg_get_functiondef('public.bkl_race_admin_state(uuid)'::regprocedure);
 v_old:=$before$                        'name', t.name,
                        'start_eligible', coalesce(t.status = 'participation_confirmed',false)
                                          AND t.participation_confirmed_at IS NOT NULL,
                        'group_id', a.group_id,
                        'started_at', rt.start_at,
$before$;
 v_new:=$after$                        'name', t.name,
                        'start_eligible', coalesce(t.status = 'participation_confirmed',false)
                                          AND t.participation_confirmed_at IS NOT NULL
                                          AND (rt.start_at IS NOT NULL OR bkl_registration_internal.team_rule_renewal_ready(p_event_id,t.id)),
                        'rule_renewal_ready', CASE WHEN t.status='participation_confirmed' AND t.participation_confirmed_at IS NOT NULL
                          THEN rt.start_at IS NOT NULL OR bkl_registration_internal.team_rule_renewal_ready(p_event_id,t.id) ELSE NULL END,
                        'group_id', a.group_id,
                        'started_at', rt.start_at,
$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: public.bkl_race_admin_state'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 EXECUTE v_src;
END; $patch$;
