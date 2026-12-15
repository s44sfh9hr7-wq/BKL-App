CREATE OR REPLACE FUNCTION public.bkl_rehearsal_manage(p_event_id uuid,p_action text,p_team_id uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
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
END $$;
REVOKE ALL ON FUNCTION public.bkl_rehearsal_manage(uuid,text,uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.bkl_rehearsal_manage(uuid,text,uuid) TO authenticated;
