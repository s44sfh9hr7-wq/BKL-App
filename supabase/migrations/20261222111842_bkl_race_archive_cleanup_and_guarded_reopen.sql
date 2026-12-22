SET LOCAL lock_timeout='3s';
CREATE SCHEMA IF NOT EXISTS bkl_race_archive_internal;
REVOKE ALL ON SCHEMA bkl_race_archive_internal FROM PUBLIC,anon,authenticated,service_role;
CREATE TABLE bkl_race_archive_internal.retired_operation (
 event_id uuid PRIMARY KEY REFERENCES public.bkl_event_state(id) ON DELETE CASCADE,
 teams_event_id uuid NOT NULL, retired_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE bkl_race_archive_internal.reopen_receipts (
 event_id uuid PRIMARY KEY REFERENCES public.bkl_event_state(id) ON DELETE CASCADE,
 result_event jsonb, result_rows jsonb NOT NULL,
 reason text NOT NULL, reopened_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 reclosed_at timestamptz
);
ALTER TABLE bkl_race_archive_internal.retired_operation ENABLE ROW LEVEL SECURITY;
ALTER TABLE bkl_race_archive_internal.reopen_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA bkl_race_archive_internal FROM PUBLIC,anon,authenticated,service_role;

-- The old event is closed and its result is committed by the enclosing
-- transaction. If any deletion fails, the whole finalization rolls back.
CREATE FUNCTION bkl_race_archive_internal.retire_operations(p_event uuid,p_link uuid)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $f$
DECLARE v_status text;
BEGIN
 SELECT app_data->>'status' INTO v_status FROM public.bkl_event_state WHERE id=p_event FOR UPDATE;
 IF v_status IS DISTINCT FROM 'completed' OR NOT EXISTS(
  SELECT 1 FROM public.bkl_race_settings s WHERE s.event_id=p_event AND s.teams_event_id=p_link
 ) OR EXISTS(SELECT 1 FROM public.bkl_race_settings s WHERE s.event_id<>p_event AND s.teams_event_id IN (p_event,p_link))
 THEN RAISE EXCEPTION 'Keine eindeutige abgeschlossene Veranstaltung; Betriebsdaten wurden nicht entfernt.'; END IF;
 IF p_link<>p_event AND (EXISTS(SELECT 1 FROM public.events WHERE id=p_event) OR EXISTS(SELECT 1 FROM public.bkl_event_state WHERE id=p_link))
 THEN RAISE EXCEPTION 'Abweichende doppelte Veranstaltungszuordnung; Betriebsdaten wurden nicht entfernt.'; END IF;
 -- Foreign references must never be cascaded into another event.
 IF EXISTS(SELECT 1 FROM public.bkl_qr_scans s JOIN public.bkl_qr_tokens q ON q.token=s.token WHERE q.event_id=p_event AND s.event_id<>p_event)
 OR EXISTS(SELECT 1 FROM public.bonus_attempts a JOIN public.bonus_stations b ON b.id=a.bonus_station_id
    WHERE b.event_id IN (p_event,p_link) AND a.event_id NOT IN (p_event,p_link))
 OR EXISTS(SELECT 1 FROM public.checkpoint_scans s JOIN public.checkpoints c ON c.id=s.checkpoint_id
    WHERE c.event_id=p_link AND s.event_id<>p_link)
 OR EXISTS(SELECT 1 FROM public.qr_tokens q JOIN public.checkpoints c ON c.id=q.checkpoint_id WHERE c.event_id=p_link AND q.event_id<>p_link)
 OR EXISTS(SELECT 1 FROM public.bonus_stations b JOIN public.checkpoints c ON c.id=b.prerequisite_checkpoint_id
    WHERE c.event_id=p_link AND b.event_id NOT IN (p_event,p_link))
 THEN RAISE EXCEPTION 'Fremde Betriebsdaten sind verknüpft; der Abschluss wurde abgebrochen.'; END IF;
 DELETE FROM public.bkl_qr_scans WHERE event_id=p_event;
 DELETE FROM public.bkl_qr_tokens WHERE event_id=p_event;
 DELETE FROM public.bonus_attempts WHERE event_id IN (p_event,p_link);
 DELETE FROM public.bonus_quizzes WHERE bonus_station_id IN (SELECT id FROM public.bonus_stations WHERE event_id IN (p_event,p_link));
 DELETE FROM public.bonus_stations WHERE event_id IN (p_event,p_link);
 DELETE FROM public.checkpoint_scans WHERE event_id=p_link;
 DELETE FROM public.qr_tokens WHERE event_id=p_link;
 DELETE FROM public.checkpoints WHERE event_id=p_link;
 -- Keep the real routeMap/image, gallery, ranking and race/audit history. Do
 -- not let the route guard restore old secret JSON by omitting the key.
 UPDATE public.bkl_event_state SET app_data=(app_data-'bonusConfig'-'mapLayout') ||
  jsonb_build_object('checkpointConfig',jsonb_build_object('checkpoints','[]'::jsonb,'target',NULL,'map',jsonb_build_object('checkpoints','[]'::jsonb,'target',NULL)),
   'bonusConfig',jsonb_build_object('stations','[]'::jsonb,'noBonus',true))
 WHERE id=p_event;
 INSERT INTO bkl_race_archive_internal.retired_operation(event_id,teams_event_id) VALUES(p_event,p_link);
 INSERT INTO public.bkl_race_audit(event_id,actor_id,action,detail)
 VALUES(p_event,auth.uid(),'operational_data_retired',jsonb_build_object('retained','Rangliste, Galerie, Streckenkarte, Renn-/Audit-Historie'));
END;
$f$;
REVOKE ALL ON FUNCTION bkl_race_archive_internal.retire_operations(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;

-- No stale browser may resurrect purged data or bypass atomic finalization.
CREATE FUNCTION bkl_race_archive_internal.guard_retired_event()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
BEGIN
 IF EXISTS(SELECT 1 FROM bkl_race_archive_internal.retired_operation x WHERE x.event_id=OLD.id)
 AND (NEW.app_data->>'status' NOT IN ('completed','archived')
  OR NEW.app_data->'checkpointConfig' IS DISTINCT FROM OLD.app_data->'checkpointConfig'
  OR NEW.app_data->'bonusConfig' IS DISTINCT FROM OLD.app_data->'bonusConfig'
  OR NEW.app_data->'mapLayout' IS DISTINCT FROM OLD.app_data->'mapLayout')
 THEN RAISE EXCEPTION 'Betriebsdaten endgültig entfernt. Nur das Archiv ist bearbeitbar.'; END IF;
 RETURN NEW;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_race_archive_internal.guard_retired_event() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER bkl_archive_guard_retired_event BEFORE UPDATE OF app_data ON public.bkl_event_state
FOR EACH ROW EXECUTE FUNCTION bkl_race_archive_internal.guard_retired_event();
CREATE FUNCTION bkl_race_archive_internal.guard_browser_lifecycle()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $f$
BEGIN
 IF current_user IN ('anon','authenticated')
 AND OLD.app_data->>'status' IS DISTINCT FROM NEW.app_data->>'status'
 AND ((OLD.app_data->>'status'='running' OR NEW.app_data->>'status'='running')
   OR (OLD.app_data->>'status' IN ('completed','archived') AND coalesce(NEW.app_data->>'status','') NOT IN ('completed','archived')))
 THEN RAISE EXCEPTION 'Bitte die geprüfte Rennverwaltung verwenden.'; END IF;
 RETURN NEW;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_race_archive_internal.guard_browser_lifecycle() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER bkl_archive_guard_browser_lifecycle BEFORE UPDATE OF app_data ON public.bkl_event_state
FOR EACH ROW EXECUTE FUNCTION bkl_race_archive_internal.guard_browser_lifecycle();
CREATE FUNCTION bkl_race_archive_internal.guard_operational_write()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE v_status text;
BEGIN
 -- Lock the parent so an overlapping station sync/scan cannot survive cleanup.
 SELECT app_data->>'status' INTO v_status FROM public.bkl_event_state WHERE id=NEW.event_id FOR SHARE;
 IF v_status IN ('completed','archived') OR EXISTS(
  SELECT 1 FROM bkl_race_archive_internal.retired_operation x WHERE x.event_id=NEW.event_id OR x.teams_event_id=NEW.event_id)
 THEN RAISE EXCEPTION 'Abgeschlossener BKL: QR- und Bonusbetriebsdaten sind gesperrt.'; END IF;
 RETURN NEW;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_race_archive_internal.guard_operational_write() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER bkl_archive_guard_qr_tokens BEFORE INSERT OR UPDATE ON public.bkl_qr_tokens FOR EACH ROW EXECUTE FUNCTION bkl_race_archive_internal.guard_operational_write();
CREATE TRIGGER bkl_archive_guard_qr_scans BEFORE INSERT OR UPDATE ON public.bkl_qr_scans FOR EACH ROW EXECUTE FUNCTION bkl_race_archive_internal.guard_operational_write();
CREATE TRIGGER bkl_archive_guard_bonus_stations BEFORE INSERT OR UPDATE ON public.bonus_stations FOR EACH ROW EXECUTE FUNCTION bkl_race_archive_internal.guard_operational_write();
CREATE FUNCTION bkl_race_archive_internal.guard_reopened_ranking()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
BEGIN
 IF NEW.published IS TRUE AND EXISTS(
 SELECT 1 FROM bkl_race_archive_internal.reopen_receipts x WHERE x.event_id=NEW.source_event_id AND x.reclosed_at IS NULL)
 THEN RAISE EXCEPTION 'BKL wurde wieder geöffnet. Rangliste erst beim erneuten Rennabschluss veröffentlichen.'; END IF;
 RETURN NEW;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_race_archive_internal.guard_reopened_ranking() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER bkl_archive_guard_reopened_ranking BEFORE INSERT OR UPDATE ON public.bkl_result_events FOR EACH ROW EXECUTE FUNCTION bkl_race_archive_internal.guard_reopened_ranking();

-- Only old already-closed events without retirement may ever qualify. There
-- was no old completeness manifest: fail closed unless exact active route,
-- QR-confirmed scoring evidence and untouched generated result all match.
CREATE FUNCTION bkl_race_archive_internal.reopen_check(p_event uuid,p_link uuid,v_event jsonb)
RETURNS text LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $f$
DECLARE v_result uuid; v_slots jsonb; v_count integer; v_audit jsonb; v_action text;
BEGIN
 IF v_event->>'status' NOT IN ('completed','archived') OR coalesce(v_event->>'historicalEntry','false')='true'
 THEN RETURN 'Nur ein zuvor tatsächlich gelaufener, abgeschlossener BKL kann wieder geöffnet werden.'; END IF;
 IF EXISTS(SELECT 1 FROM bkl_race_archive_internal.retired_operation WHERE event_id=p_event)
 THEN RETURN 'QR-/Checkpoint-/Bonus-Betriebsdaten wurden bereits endgültig entfernt. Korrigiere das Ergebnis im Archiv.'; END IF;
 IF p_link IS NULL OR p_link<>p_event OR EXISTS(SELECT 1 FROM public.bkl_race_settings s WHERE s.event_id<>p_event AND s.teams_event_id=p_link)
    OR NOT EXISTS(SELECT 1 FROM public.events e WHERE id=p_link)
 THEN RETURN 'Exakte ursprüngliche Team-Veranstaltung nicht nachweisbar.'; END IF;
 IF EXISTS(SELECT 1 FROM bkl_race_archive_internal.reopen_receipts WHERE event_id=p_event)
 THEN RETURN 'Dieser BKL wurde bereits wieder geöffnet.'; END IF;
 IF nullif(v_event->>'actualStart','') IS NULL OR nullif(v_event->>'actualEnd','') IS NULL
 THEN RETURN 'Ursprünglicher Rennstart und Abschluss fehlen.'; END IF;
 IF (v_event#>>'{setupProgress,checkpoints}') IS DISTINCT FROM 'true'
 OR jsonb_typeof(v_event#>'{checkpointConfig,checkpoints}') IS DISTINCT FROM 'array'
 OR nullif(v_event#>>'{checkpointConfig,target}','') IS NULL
 THEN RETURN 'Checkpoint- und Zielkonfiguration fehlt.'; END IF;
 v_slots:= (SELECT coalesce(jsonb_agg(jsonb_build_object('kind','checkpoint','ref',value->>'id','token',value->>'token','seq',ordinality)),'[]')
 FROM jsonb_array_elements(v_event#>'{checkpointConfig,checkpoints}') WITH ORDINALITY AS c(value,ordinality)) ||
 jsonb_build_array(jsonb_build_object('kind','target','ref','target','token',v_event#>>'{checkpointConfig,target}'));
 IF jsonb_array_length(v_slots)<2 OR EXISTS(
 SELECT 1 FROM jsonb_array_elements(v_slots) r WHERE nullif(r->>'ref','') IS NULL OR nullif(r->>'token','') IS NULL
 OR NOT EXISTS(SELECT 1 FROM public.bkl_qr_tokens q WHERE q.event_id=p_event AND q.active AND q.token=r->>'token'
  AND q.ref_id=r->>'ref' AND q.kind=r->>'kind' AND (q.kind<>'checkpoint' OR q.sequence_no=(r->>'seq')::integer)))
 OR (SELECT count(*) FROM public.bkl_qr_tokens WHERE event_id=p_event AND active AND kind IN ('checkpoint','target'))<>jsonb_array_length(v_slots)
 THEN RETURN 'Ausgegebene Strecken-QR-Codes sind nicht vollständig nachweisbar.'; END IF;
 -- No historic completeness records for partial runs or quiz attempts.
 -- A reset could otherwise invent scans or permit duplicate bonus attempts.
 IF EXISTS(SELECT 1 FROM public.bonus_stations WHERE event_id=p_event)
 OR EXISTS(SELECT 1 FROM public.bkl_qr_tokens WHERE event_id=p_event AND kind='bonus')
 OR (jsonb_typeof(v_event#>'{bonusConfig,stations}')='array' AND jsonb_array_length(v_event#>'{bonusConfig,stations}')>0)
 THEN RETURN 'Die vollständige alte Bonushistorie ist nicht beweisbar. Nur Archivkorrektur möglich.'; END IF;
 SELECT a.action,a.detail INTO v_action,v_audit FROM public.bkl_race_audit a
 WHERE a.event_id=p_event AND a.action IN ('race_completed','race_completed_empty') ORDER BY a.created_at DESC,a.id DESC LIMIT 1;
 SELECT count(*) INTO v_count FROM public.team_race_times WHERE event_id=p_link AND start_at IS NOT NULL;
 IF v_action IS NULL OR (v_audit->>'teams') IS DISTINCT FROM v_count::text
 THEN RETURN 'Unveränderter automatischer Abschluss ist nicht nachweisbar.'; END IF;
 IF v_count=0 THEN
  IF v_action<>'race_completed_empty' OR EXISTS(SELECT 1 FROM public.bkl_result_events WHERE source_event_id=p_event)
    THEN RETURN 'Vorhandene Ergebnisliste kann nicht sicher wieder geöffnet werden.'; END IF;
  RETURN NULL;
 END IF;
 SELECT id INTO v_result FROM public.bkl_result_events WHERE source_event_id=p_event AND published;
 IF v_action<>'race_completed' OR v_result IS NULL OR v_audit->>'result_id' IS DISTINCT FROM v_result::text
 OR NOT EXISTS(SELECT 1 FROM public.bkl_result_events WHERE id=v_result AND title=btrim(v_event->>'name') AND event_date=(v_event->>'date')::date)
 OR (SELECT count(*) FROM public.bkl_result_rows WHERE result_event_id=v_result)<>v_count
 THEN RETURN 'Originale automatisch erstellte Ergebnisliste wurde geändert oder fehlt.'; END IF;
 IF EXISTS(SELECT 1 FROM public.team_race_times t
 WHERE t.event_id=p_link AND t.start_at IS NOT NULL AND (
 t.bkl_outcome IS NOT NULL OR t.finish_source IS DISTINCT FROM 'qr' OR t.provisional_finish_at IS NULL
 OR t.finish_confirmed_at IS NULL OR t.provisional_finish_at<t.start_at OR coalesce(t.bonus_seconds,0)<>0
 OR EXISTS(SELECT 1 FROM jsonb_array_elements(v_slots) r WHERE NOT EXISTS(
  SELECT 1 FROM public.bkl_qr_scans s JOIN public.bkl_qr_tokens q ON q.token=s.token AND q.event_id=p_event
  WHERE s.event_id=p_event AND s.team_id=t.team_id AND s.accepted AND s.kind=r->>'kind' AND s.ref_id=r->>'ref'
  AND q.kind=s.kind AND q.ref_id=s.ref_id AND s.scanned_at>=t.start_at AND s.scanned_at<=t.provisional_finish_at))
 OR NOT EXISTS(SELECT 1 FROM public.bkl_qr_scans s WHERE s.event_id=p_event AND s.team_id=t.team_id AND s.accepted
  AND s.kind='target' AND s.scanned_at=t.provisional_finish_at)
 OR NOT EXISTS(SELECT 1 FROM public.bkl_result_rows r JOIN public.teams tm ON tm.id=t.team_id AND tm.event_id=p_link
  WHERE r.result_event_id=v_result AND r.source_team_id=t.team_id AND r.team_name=tm.name AND r.result_status='finished'
  AND r.raw_seconds=floor(extract(epoch FROM t.provisional_finish_at-t.start_at))::integer AND r.bonus_seconds=0
  AND r.penalty_seconds=(SELECT coalesce(sum(p.penalty_seconds),0)::integer FROM public.team_penalties p
   WHERE p.event_id=p_link AND p.team_id=t.team_id AND p.removed_at IS NULL))
 ))
 THEN RETURN 'Historische Renn-, Scan- oder Ranglistendaten sind nicht vollständig und identisch nachweisbar. Nur Archivkorrektur möglich.'; END IF;
 RETURN NULL;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_race_archive_internal.reopen_check(uuid,uuid,jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.bkl_race_reopen(p_event_id uuid,p_action text DEFAULT 'check',p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE v_actor uuid:=auth.uid(); v_event jsonb; v_link uuid; v_block text; v_result uuid;
 v_result_data jsonb; v_rows jsonb:='[]'; v_reason text:=btrim(coalesce(p_reason,''));
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR bkl_account_internal.active_session() IS NOT TRUE OR public.is_master() IS NOT TRUE
 OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=v_actor AND account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Nur freigeschaltete Master-Admins dürfen einen BKL wieder öffnen.' USING ERRCODE='42501'; END IF;
 IF p_action NOT IN ('check','reopen') OR p_action IS NULL THEN RAISE EXCEPTION 'Unbekannte Aktion'; END IF;
 SELECT app_data INTO v_event FROM public.bkl_event_state WHERE id=p_event_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'BKL nicht gefunden'; END IF;
 SELECT teams_event_id INTO v_link FROM public.bkl_race_settings WHERE event_id=p_event_id FOR SHARE;
 IF p_action='reopen' THEN
  IF length(v_reason) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Bitte den versehentlichen Abschluss begründen.'; END IF;
  PERFORM 1 FROM public.team_race_times WHERE event_id=v_link ORDER BY team_id FOR UPDATE;
  PERFORM 1 FROM public.bkl_result_events WHERE source_event_id=p_event_id FOR UPDATE;
  PERFORM 1 FROM public.bkl_result_rows WHERE result_event_id IN(SELECT id FROM public.bkl_result_events WHERE source_event_id=p_event_id) FOR UPDATE;
 END IF;
 v_block:=bkl_race_archive_internal.reopen_check(p_event_id,v_link,v_event);
 IF p_action='check' THEN RETURN jsonb_build_object('can_reopen',v_block IS NULL,'reason',v_block); END IF;
 IF v_block IS NOT NULL THEN RAISE EXCEPTION '%',v_block; END IF;
 SELECT id,to_jsonb(r) INTO v_result,v_result_data FROM public.bkl_result_events r WHERE source_event_id=p_event_id;
 IF v_result IS NOT NULL THEN
  SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.id),'[]') INTO v_rows FROM public.bkl_result_rows r WHERE result_event_id=v_result;
  UPDATE public.bkl_result_events SET published=false,updated_at=clock_timestamp() WHERE id=v_result;
  DELETE FROM public.bkl_result_rows WHERE result_event_id=v_result;
 END IF;
 INSERT INTO bkl_race_archive_internal.reopen_receipts(event_id,result_event,result_rows,reason) VALUES(p_event_id,v_result_data,v_rows,v_reason);
 UPDATE public.bkl_event_state SET app_data=(app_data-'actualEnd')||jsonb_build_object('status','running') WHERE id=p_event_id;
 INSERT INTO public.bkl_race_audit(event_id,actor_id,action,detail) VALUES(p_event_id,v_actor,'race_reopened',jsonb_build_object('reason',v_reason,'result_id',v_result,'prior_status',v_event->>'status','prior_end',v_event->>'actualEnd'));
 RETURN jsonb_build_object('ok',true);
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_race_reopen(uuid,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_race_reopen(uuid,text,text) TO authenticated;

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
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR bkl_account_internal.active_session() IS NOT TRUE OR NOT public.is_admin()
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
   PERFORM bkl_race_archive_internal.retire_operations(p_event_id,v_link);
   UPDATE bkl_race_archive_internal.reopen_receipts SET reclosed_at=clock_timestamp() WHERE event_id=p_event_id AND reclosed_at IS NULL;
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
 UPDATE bkl_race_archive_internal.reopen_receipts SET reclosed_at=v_now WHERE event_id=p_event_id AND reclosed_at IS NULL;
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
 PERFORM bkl_race_archive_internal.retire_operations(p_event_id,v_link);
 RETURN jsonb_build_object('ok',true,'result_id',v_result,'teams',v_writes);
END $function$
;
