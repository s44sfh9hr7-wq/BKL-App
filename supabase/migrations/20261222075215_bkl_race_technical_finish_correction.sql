SET LOCAL lock_timeout='3s';
CREATE FUNCTION public.bkl_race_correct_finish(p_event_id uuid,p_team_id uuid,p_expected_finish timestamptz,p_expected_confirmed timestamptz,p_local_finish timestamp without time zone,p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_actor uuid:=auth.uid(); v_event jsonb; v_link uuid; v_race public.team_race_times%ROWTYPE;
 v_now timestamptz; v_finish timestamptz; v_reason text:=btrim(coalesce(p_reason,''));
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR bkl_account_internal.active_session() IS NOT TRUE OR public.is_admin() IS NOT TRUE
 OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=v_actor AND account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Nur freigeschaltete Orga/Master'; END IF;
 IF length(v_reason) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Bitte den technischen Ausnahmefall konkret begründen (1 bis 500 Zeichen).'; END IF;
 SELECT app_data INTO v_event FROM public.bkl_event_state WHERE id=p_event_id FOR SHARE;
 IF v_event->>'status' IS DISTINCT FROM 'running' THEN RAISE EXCEPTION 'Dieser BKL läuft nicht.'; END IF;
 SELECT teams_event_id INTO v_link FROM public.bkl_race_settings WHERE event_id=p_event_id FOR SHARE;
 IF v_link IS NULL OR EXISTS(SELECT 1 FROM public.bkl_race_settings WHERE teams_event_id=v_link AND event_id<>p_event_id)
 OR (v_event->>'type'='test' AND NOT bkl_team_internal.rehearsal_link_ok(p_event_id,v_link))
 THEN RAISE EXCEPTION 'Team-Veranstaltung nicht eindeutig zugeordnet'; END IF;
 PERFORM 1 FROM public.teams WHERE event_id=v_link AND id=p_team_id AND status='participation_confirmed'
 AND participation_confirmed_at IS NOT NULL FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Team ist diesem BKL nicht als bestätigt zugeordnet'; END IF;
 SELECT * INTO v_race FROM public.team_race_times WHERE event_id=v_link AND team_id=p_team_id FOR UPDATE;
 IF NOT FOUND OR v_race.start_at IS NULL OR v_race.provisional_finish_at IS NULL OR v_race.bkl_outcome IS NOT NULL
 OR v_race.finish_source NOT IN ('qr','manual') THEN RAISE EXCEPTION 'Keine gültige korrigierbare Zielzeit vorhanden.'; END IF;
 IF p_expected_finish IS NULL OR p_expected_finish IS DISTINCT FROM v_race.provisional_finish_at
 OR p_expected_confirmed IS DISTINCT FROM v_race.finish_confirmed_at
 THEN RAISE EXCEPTION 'Zielzeit oder Freigabestand hat sich geändert. Bitte neu laden.'; END IF;
 IF p_local_finish IS NULL OR NOT isfinite(p_local_finish) THEN RAISE EXCEPTION 'Gemessene korrigierte Zielzeit fehlt.'; END IF;
 v_finish:=p_local_finish AT TIME ZONE 'Europe/Berlin';
 IF (v_finish AT TIME ZONE 'Europe/Berlin')<>p_local_finish
 OR ((v_finish-interval '1 hour') AT TIME ZONE 'Europe/Berlin')=p_local_finish
 OR ((v_finish+interval '1 hour') AT TIME ZONE 'Europe/Berlin')=p_local_finish
 THEN RAISE EXCEPTION 'Zielzeit ist wegen der Zeitumstellung ungültig oder mehrdeutig'; END IF;
 v_now:=clock_timestamp();
 IF v_finish>v_now OR v_finish<v_race.start_at THEN RAISE EXCEPTION 'Korrigierte Zielzeit liegt vor Start oder in der Zukunft.'; END IF;
 IF v_finish=v_race.provisional_finish_at THEN RAISE EXCEPTION 'Die Zielzeit wurde nicht verändert.'; END IF;
 UPDATE public.team_race_times SET provisional_finish_at=v_finish,finish_source='manual',manual_finish_by=v_actor,
 manual_finish_reason=v_reason,finish_confirmed_at=NULL,finish_confirmed_by=NULL,updated_at=v_now WHERE id=v_race.id;
 INSERT INTO public.bkl_race_audit(event_id,team_id,actor_id,action,detail)
 VALUES(p_event_id,p_team_id,v_actor,'finish_correction',jsonb_build_object('old_finish',v_race.provisional_finish_at,'new_finish',v_finish,
  'old_source',v_race.finish_source,'old_confirmed_at',v_race.finish_confirmed_at,'old_confirmed_by',v_race.finish_confirmed_by,'reason',v_reason,
  'confirmation_reset',true));
 RETURN jsonb_build_object('ok',true,'finish_at',v_finish,'confirmation_reset',true);
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_race_correct_finish(uuid,uuid,timestamptz,timestamptz,timestamp without time zone,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_race_correct_finish(uuid,uuid,timestamptz,timestamptz,timestamp without time zone,text) TO authenticated;
