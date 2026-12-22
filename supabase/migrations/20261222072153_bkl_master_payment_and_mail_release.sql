SET LOCAL lock_timeout='3s';
CREATE OR REPLACE FUNCTION public.bkl_regular_payment_release_state(p_event uuid,p_enable boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_actor uuid:=auth.uid(); v_event jsonb; v_docs jsonb; v_until timestamptz;
 v_link uuid; v_book bkl_mail_internal.regular_booking_release%ROWTYPE;
 v_dispatch bkl_mail_internal.regular_dispatch_release%ROWTYPE;
 v_master boolean; v_ready boolean; v_live boolean;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR public.is_admin() IS NOT TRUE
    OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=v_actor AND account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Keine Orga-Berechtigung.' USING ERRCODE='42501'; END IF;
 v_master:=public.is_master() IS TRUE;
 IF p_enable AND NOT v_master THEN RAISE EXCEPTION 'Nur Master-Admins dürfen den Versand freigeben.' USING ERRCODE='42501'; END IF;
 SELECT s.app_data,coalesce(rs.teams_event_id,s.id) INTO v_event,v_link
 FROM public.bkl_event_state s LEFT JOIN public.bkl_race_settings rs ON rs.event_id=s.id
 WHERE s.id=p_event AND s.app_data->>'type'='regular' AND coalesce(s.app_data->>'historicalEntry','false')<>'true'
  AND s.app_data->>'status' IN ('draft','published','registration-open','registration-closed','running') FOR UPDATE OF s;
 IF NOT FOUND THEN RAISE EXCEPTION 'Keine reguläre Veranstaltung ausgewählt.'; END IF;
 SELECT * INTO v_book FROM bkl_mail_internal.regular_booking_release WHERE event_id=p_event FOR UPDATE;
 SELECT * INTO v_dispatch FROM bkl_mail_internal.regular_dispatch_release WHERE event_id=p_event FOR UPDATE;
 v_live:=coalesce(now()>=v_book.enabled_from AND now()<v_book.expires_at AND now()>=v_dispatch.eligible_from AND now()<v_dispatch.expires_at,false);
 v_ready:=EXISTS(SELECT 1 FROM cron.job WHERE jobname='bkl-regular-mail-dispatch' AND active)
 AND EXISTS(SELECT 1 FROM vault.secrets WHERE name='bkl_regular_gateway_jwt');
 IF p_enable AND NOT v_live THEN
  IF NOT v_ready THEN RAISE EXCEPTION 'Der automatische Versanddienst ist noch nicht bereit.'; END IF;
  IF v_event->>'status' NOT IN ('published','registration-open','registration-closed','running') THEN
   RAISE EXCEPTION 'Der BKL muss zuerst veröffentlicht werden.'; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.events WHERE id=v_link)
     OR EXISTS(SELECT 1 FROM public.bkl_event_state other LEFT JOIN public.bkl_race_settings rs ON rs.event_id=other.id
       WHERE other.id<>p_event AND coalesce(rs.teams_event_id,other.id)=v_link)
   THEN RAISE EXCEPTION 'Keine eindeutige Team-Zuordnung für diesen BKL.'; END IF;
  IF coalesce(v_event->>'fee','') !~ '^[0-9]{1,6}(\.[0-9]{1,2})?$'
     OR coalesce(v_event->>'feeMode','') NOT IN ('person','team') THEN RAISE EXCEPTION 'Startgeld und Abrechnungsart sind noch nicht vollständig.'; END IF;
  IF coalesce(v_event->>'date','') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN RAISE EXCEPTION 'Veranstaltungsdatum fehlt.'; END IF;
  v_until:=((v_event->>'date')::date+interval '2 days') AT TIME ZONE 'Europe/Berlin';
  IF v_until<=now() THEN RAISE EXCEPTION 'Veranstaltungsdatum liegt zu weit zurück.'; END IF;
  v_docs:=bkl_registration_internal.lock_regular_consent_snapshot(p_event);
  IF bkl_registration_internal.consent_revision_verdict(p_event,false,true,v_docs,v_docs) IS DISTINCT FROM 'complete'
  THEN RAISE EXCEPTION 'Teilnahmebedingungen, Datenschutz, Regelwerk und persönliche Erklärungen zuerst freigeben.'; END IF;
  IF v_book.event_id IS NOT NULL OR v_dispatch.event_id IS NOT NULL THEN
   RAISE EXCEPTION 'Eine ältere oder unvollständige Freigabe muss vor erneuter Aktivierung geprüft werden.'; END IF;
  INSERT INTO bkl_mail_internal.regular_booking_release VALUES(p_event,now(),v_until);
  INSERT INTO bkl_mail_internal.regular_dispatch_release VALUES(p_event,now(),v_until);
  SELECT * INTO v_book FROM bkl_mail_internal.regular_booking_release WHERE event_id=p_event;
  SELECT * INTO v_dispatch FROM bkl_mail_internal.regular_dispatch_release WHERE event_id=p_event;
  v_live:=true;
 END IF;
 RETURN jsonb_build_object('event_id',p_event,'enabled',v_live,'scheduler_ready',v_ready,
   'can_enable',v_master AND v_ready AND NOT v_live AND v_book.event_id IS NULL AND v_dispatch.event_id IS NULL
      AND v_event->>'status' IN ('published','registration-open','registration-closed','running'),
   'event_name',v_event->>'name','expires_at',LEAST(v_book.expires_at,v_dispatch.expires_at));
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_regular_payment_release_state(uuid,boolean) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_regular_payment_release_state(uuid,boolean) TO authenticated;
