SET LOCAL lock_timeout='3s';
-- Self-resignation never accepts a target user. Existing master succession untouched.
CREATE OR REPLACE FUNCTION public.bkl_orga_self_release(p_membership uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_actor uuid:=auth.uid();
 v_active uuid;
 v_now timestamptz;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true'
 OR NOT EXISTS(SELECT 1 FROM auth.users u JOIN public.profiles p ON p.id=u.id
               JOIN auth.sessions s ON s.user_id=u.id
              WHERE u.id=v_actor AND u.is_anonymous IS NOT TRUE AND u.email_confirmed_at IS NOT NULL
              AND p.account_locked IS NOT TRUE AND s.id::text=auth.jwt()->>'session_id'
              AND (s.not_after IS NULL OR s.not_after>clock_timestamp()))
 THEN RAISE EXCEPTION 'Aktive Anmeldung erforderlich'; END IF;
 -- Serializes with the Master grant and four-eye removal RPCs.
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bkl-master-succession',0));
 IF EXISTS(SELECT 1 FROM public.admin_memberships a WHERE a.user_id=v_actor AND a.admin_role='master' AND a.status='active')
 THEN RAISE EXCEPTION 'Master-Rechte dürfen nur im Vier-Augen-Verfahren beendet werden.'; END IF;
 SELECT a.id INTO v_active FROM public.admin_memberships a
 WHERE a.user_id=v_actor AND a.admin_role='orga' AND a.status='active' FOR UPDATE;
 IF p_membership IS NULL THEN
   RETURN jsonb_build_object('subject',v_actor,'membership',v_active,'allowed',v_active IS NOT NULL);
 END IF;
 IF v_active IS NULL THEN
   IF EXISTS(SELECT 1 FROM public.admin_memberships WHERE id=p_membership AND user_id=v_actor
             AND admin_role='orga' AND status='relinquished')
   THEN RETURN jsonb_build_object('subject',v_actor,'released',true); END IF;
   RAISE EXCEPTION 'Keine aktive Orga-Rolle';
 END IF;
 IF v_active<>p_membership THEN RAISE EXCEPTION 'Die Orga-Rolle wurde inzwischen geändert. Bitte neu laden.'; END IF;
 v_now:=clock_timestamp();
 UPDATE public.admin_memberships SET status='relinquished',ended_at=v_now,ended_by=v_actor,
   end_reason='Freiwillige Abgabe der eigenen Orga-Rolle'
 WHERE id=v_active AND user_id=v_actor AND admin_role='orga' AND status='active';
 IF NOT FOUND THEN RAISE EXCEPTION 'Die Orga-Rolle wurde inzwischen geändert.'; END IF;
 INSERT INTO public.bkl_security_audit(actor_id,target_user_id,action,details)
 VALUES(v_actor,v_actor,'orga_relinquished',jsonb_build_object('membership',v_active,'ended_at',v_now));
 RETURN jsonb_build_object('subject',v_actor,'released',true);
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_orga_self_release(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.bkl_orga_self_release(uuid) TO authenticated;
