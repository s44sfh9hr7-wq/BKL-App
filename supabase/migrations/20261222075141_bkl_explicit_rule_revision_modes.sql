SET LOCAL lock_timeout='3s';
-- Immutable per-event transition evidence. A row is created only by the publishing RPC
-- under the exact event lock. Never rewrite a personal acceptance receipt after publication.
CREATE TABLE bkl_registration_internal.rule_change_history (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 event_id uuid NOT NULL REFERENCES public.bkl_event_state(id) ON DELETE CASCADE,
 from_rule jsonb,
 to_rule jsonb NOT NULL,
 to_version numeric NOT NULL,
 mode text NOT NULL CHECK(mode IN ('inform','renew')),
 changed_by uuid NOT NULL,
 changed_at timestamptz NOT NULL,
 UNIQUE(event_id,to_version)
);
ALTER TABLE bkl_registration_internal.rule_change_history ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON bkl_registration_internal.rule_change_history FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION bkl_registration_internal.rule_snapshot(p_document jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE SECURITY INVOKER SET search_path=''
AS $f$ SELECT CASE WHEN jsonb_typeof(p_document->'rules')='array'
 THEN jsonb_build_object('version',p_document->'version','entries',p_document->'rules') END; $f$;
REVOKE ALL ON FUNCTION bkl_registration_internal.rule_snapshot(jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.bkl_rules_publish(p_event uuid,p_expected jsonb,p_entries jsonb,p_mode text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_actor uuid:=auth.uid(); v_event jsonb; v_prior jsonb; v_from jsonb; v_to jsonb;
 v_version numeric; v_now timestamptz;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR public.is_master() IS NOT TRUE
 OR bkl_account_internal.active_session() IS NOT TRUE
 OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=v_actor AND account_locked IS NOT TRUE
 ) THEN RAISE EXCEPTION 'Nur Master-Admins dürfen Regelwerke speichern'; END IF;
 IF p_mode IS NULL OR p_mode NOT IN ('inform','renew') THEN RAISE EXCEPTION 'Bitte Änderungsart ausdrücklich auswählen'; END IF;
 IF jsonb_typeof(p_entries) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Regelwerk ist ungültig'; END IF;
 IF jsonb_array_length(p_entries) NOT BETWEEN 1 AND 100
 OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_entries) e
 WHERE jsonb_typeof(e)<>'string' OR length(btrim(e#>>'{}')) NOT BETWEEN 1 AND 4000
 OR e#>>'{}'<>btrim(e#>>'{}')) THEN RAISE EXCEPTION 'Regelwerk muss 1 bis 100 gültige Regeln enthalten'; END IF;
 SELECT app_data INTO v_event FROM public.bkl_event_state WHERE id=p_event FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Veranstaltung nicht gefunden'; END IF;
 IF v_event->>'status'='running' THEN RAISE EXCEPTION 'Das Regelwerk ist während des Rennens gesperrt.'; END IF;
 IF v_event->>'status' NOT IN ('draft','published','registration-open','registration-closed','completed','archived') THEN
   RAISE EXCEPTION 'Veranstaltungsstatus ungültig'; END IF;
 IF v_event->>'status' IN ('completed','archived') AND p_mode='renew' THEN
   RAISE EXCEPTION 'Für einen abgeschlossenen BKL ist nur eine Archivkorrektur ohne erneute Zustimmung möglich.'; END IF;
 v_prior:=v_event->'rulesDocument';
 v_from:=bkl_registration_internal.rule_snapshot(v_prior);
 IF p_expected IS DISTINCT FROM v_from THEN RAISE EXCEPTION 'Regelwerk wurde inzwischen geändert. Bitte neu laden.'; END IF;
 IF v_prior->'rules'=p_entries THEN RETURN v_prior; END IF;
 IF v_prior->>'version' IS NOT NULL AND v_prior->>'version' !~ '^[0-9]{1,6}(\.[0-9]{1,3})?$' THEN
   RAISE EXCEPTION 'Vorhandene Regelversion ist ungültig. Bitte prüfen.'; END IF;
 v_version:=coalesce((v_prior->>'version')::numeric,1.0)+0.1;
 v_now:=clock_timestamp();
 v_to:=jsonb_build_object('version',v_version,'entries',p_entries);
 INSERT INTO bkl_registration_internal.rule_change_history(event_id,from_rule,to_rule,to_version,mode,changed_by,changed_at)
 VALUES(p_event,v_from,v_to,v_version,p_mode,v_actor,v_now);
 -- Preserve the distinct penalty catalog; store mode as metadata, not as evidence of consent.
 v_prior:=(coalesce(v_prior,'{}'::jsonb) - 'actions') || jsonb_build_object(
   'rules',p_entries,'version',v_version,'changed',to_char(v_now AT TIME ZONE 'Europe/Berlin','DD.MM.YYYY HH24:MI'),
   'changeMode',p_mode,'penalties',coalesce(v_prior->'penalties','[]'::jsonb));
 UPDATE public.bkl_event_state SET app_data=jsonb_set(app_data,'{rulesDocument}',v_prior,true),updated_at=v_now WHERE id=p_event;
 INSERT INTO public.bkl_security_audit(actor_id,action,details)
 VALUES(v_actor,'rules_version_published',jsonb_build_object('event_id',p_event,'old',v_from->'version','new',v_version,'mode',p_mode));
 RETURN v_prior;
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_rules_publish(uuid,jsonb,jsonb,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.bkl_rules_publish(uuid,jsonb,jsonb,text) TO authenticated;

-- Retire the older endpoint's implicit mode choice. Calls lacking new explicit
-- fields cannot publish, even from a cached client.
CREATE OR REPLACE FUNCTION public.bkl_rules_save(p_event_id uuid,p_rules jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
BEGIN
 IF p_rules IS NULL OR NOT (p_rules?'expectedRule') OR NOT (p_rules?'changeMode') THEN
   RAISE EXCEPTION 'Bitte App neu laden und Änderungsart ausdrücklich auswählen.'; END IF;
 PERFORM public.bkl_rules_publish(p_event_id,nullif(p_rules->'expectedRule','null'::jsonb),p_rules->'rules',p_rules->>'changeMode');
 RETURN true;
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_rules_save(uuid,jsonb) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.bkl_rules_save(uuid,jsonb) TO authenticated;

-- No bypass by directly saving privileged event JSON from an authenticated app.
-- Other server-owned event operations can preserve rules or alter only penalties.
CREATE FUNCTION bkl_registration_internal.guard_rule_document_update()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $f$
BEGIN
 IF ((OLD.app_data->'rulesDocument') - 'penalties' - 'actions') IS DISTINCT FROM
    ((NEW.app_data->'rulesDocument') - 'penalties' - 'actions')
 THEN
   IF current_user IN ('anon','authenticated') THEN RAISE EXCEPTION 'Regelwerk nur über die versionierte Regelwerk-Freigabe speichern.'; END IF;
 END IF;
 RETURN NEW;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_registration_internal.guard_rule_document_update() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER bkl_rule_version_guard BEFORE UPDATE OF app_data ON public.bkl_event_state
FOR EACH ROW EXECUTE FUNCTION bkl_registration_internal.guard_rule_document_update();

-- Readiness is distinct from exact current document acknowledgement. A prior
-- receipt remains valid solely across a contiguous chain of information-only
-- transitions, with all other documents still identical. Never expose receipts.
CREATE FUNCTION bkl_registration_internal.consent_readiness_verdict(
 p_event uuid,p_user uuid,p_rehearsal boolean,p_flags boolean,p_current jsonb,p_accepted jsonb)
RETURNS text LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=''
AS $f$
DECLARE
 v_result text; v_cursor jsonb; v_prev jsonb; v_mode text; v_count integer:=0;
BEGIN
 v_result:=bkl_registration_internal.consent_revision_verdict(p_event,p_rehearsal,p_flags,p_current,p_accepted);
 IF p_rehearsal IS TRUE OR v_result IN ('missing','documents_unavailable') THEN RETURN v_result; END IF;
 IF p_user IS NULL OR jsonb_typeof(p_accepted) IS DISTINCT FROM 'object'
 OR NOT EXISTS(SELECT 1 FROM bkl_registration_internal.consent_revision_receipts r
   WHERE r.event_id=p_event AND r.user_id=p_user AND r.documents=p_accepted-'event_name') THEN
   RETURN 'outdated';
 END IF;
 IF v_result='complete' THEN RETURN 'complete'; END IF;
 IF jsonb_typeof(p_accepted->'rules') IS DISTINCT FROM 'object' THEN RETURN 'outdated'; END IF;
 IF bkl_registration_internal.consent_revision_verdict(p_event,false,true,p_current,
  jsonb_set(p_accepted,'{rules}',p_current->'rules',true)) IS DISTINCT FROM 'complete'
 THEN RETURN 'outdated'; END IF;
 v_cursor:=p_current->'rules';
 LOOP
   v_count:=v_count+1;IF v_count>512 THEN RETURN 'outdated'; END IF;
   SELECT h.from_rule,h.mode INTO v_prev,v_mode FROM bkl_registration_internal.rule_change_history h
   WHERE h.event_id=p_event AND h.to_rule=v_cursor;
   IF NOT FOUND OR v_mode<>'inform' OR v_prev IS NULL OR v_prev=v_cursor THEN RETURN 'outdated'; END IF;
   IF v_prev=p_accepted->'rules' THEN RETURN 'complete'; END IF;
   v_cursor:=v_prev;
 END LOOP;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_registration_internal.consent_readiness_verdict(uuid,uuid,boolean,boolean,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;

-- A new renew selection can withhold a paid team's start entitlement without
-- cancelling its payment/confirmation or blocking the overall event.
CREATE FUNCTION bkl_registration_internal.team_rule_renewal_ready(p_event uuid,p_team uuid)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=''
AS $f$
DECLARE v_data jsonb; v_link uuid; v_current jsonb;
BEGIN
 SELECT e.app_data,coalesce(r.teams_event_id,e.id) INTO v_data,v_link FROM public.bkl_event_state e
 LEFT JOIN public.bkl_race_settings r ON r.event_id=e.id WHERE e.id=p_event;
 -- Existing unchanged or private rehearsals do not acquire a new legal gate.
 IF NOT FOUND OR coalesce(v_data->>'type','regular')<>'regular'
 OR NOT EXISTS(SELECT 1 FROM bkl_registration_internal.rule_change_history h WHERE event_id=p_event AND mode='renew')
 THEN RETURN true; END IF;
 v_current:=bkl_registration_internal.approved_consent_snapshot(p_event);
 IF bkl_registration_internal.consent_revision_verdict(p_event,false,true,v_current,v_current) IS DISTINCT FROM 'complete'
 THEN RETURN false; END IF;
 RETURN
 (SELECT count(*) FROM public.team_members m WHERE m.event_id=v_link AND m.team_id=p_team AND m.status='active' AND m.removed_at IS NULL) BETWEEN 2 AND 4
 AND NOT EXISTS(SELECT 1 FROM public.team_members m LEFT JOIN public.bkl_participant_consents c
    ON c.event_id=p_event AND c.user_id=m.user_id
 WHERE m.event_id=v_link AND m.team_id=p_team AND m.status='active' AND m.removed_at IS NULL
 AND bkl_registration_internal.consent_readiness_verdict(p_event,m.user_id,false,
     c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed,
     v_current,c.accepted_documents) IS DISTINCT FROM 'complete');
END;
$f$;
REVOKE ALL ON FUNCTION bkl_registration_internal.team_rule_renewal_ready(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
