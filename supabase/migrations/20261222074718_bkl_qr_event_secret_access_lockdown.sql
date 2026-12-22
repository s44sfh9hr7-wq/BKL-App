SET LOCAL lock_timeout='3s';
-- Keep results visibility independent of direct access to administrative source data.
CREATE OR REPLACE FUNCTION bkl_event_security.result_source_visible(p_event_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $f$
 SELECT EXISTS(SELECT 1 FROM public.bkl_event_state e WHERE e.id=p_event_id
   AND (bkl_event_security.is_public_event(e.app_data) OR bkl_event_security.admin_allowed()))
$f$;
REVOKE ALL ON FUNCTION bkl_event_security.result_source_visible(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION bkl_event_security.result_source_visible(uuid) TO anon,authenticated;
ALTER POLICY bkl_result_events_source_visibility ON public.bkl_result_events
 USING (source_event_id IS NULL OR bkl_event_security.result_source_visible(source_event_id));

-- Raw event state is only for the current authenticated, unlocked, active Orga.
DROP POLICY IF EXISTS bkl_event_state_public_regular_read ON public.bkl_event_state;
CREATE POLICY bkl_event_state_active_orga_guard ON public.bkl_event_state AS RESTRICTIVE
 FOR ALL TO authenticated USING ((SELECT bkl_event_security.admin_allowed()))
 WITH CHECK ((SELECT bkl_event_security.admin_allowed()));
REVOKE ALL PRIVILEGES ON public.bkl_event_state FROM PUBLIC,anon;
-- Secure QR and scan tables absolutely. All actual reads/changes are existing role-
-- and event-bound server RPCs, not raw tables; no GUI direct table query remains.
REVOKE ALL PRIVILEGES ON public.bkl_qr_tokens,public.bkl_qr_scans FROM PUBLIC,anon,authenticated;
DROP POLICY IF EXISTS bkl_qr_scans_own_insert ON public.bkl_qr_scans;
-- Defense in depth if someone later grants table ACLs again.
CREATE POLICY bkl_scan_no_app_role_write ON public.bkl_qr_scans AS RESTRICTIVE
 FOR ALL TO anon,authenticated USING (false) WITH CHECK (false);
CREATE POLICY bkl_tokens_no_app_role_write ON public.bkl_qr_tokens AS RESTRICTIVE
 FOR ALL TO anon,authenticated USING (false) WITH CHECK (false);
