SET LOCAL lock_timeout='3s';
CREATE SCHEMA IF NOT EXISTS bkl_account_internal;
REVOKE ALL ON SCHEMA bkl_account_internal FROM PUBLIC,anon,authenticated,service_role;
GRANT USAGE ON SCHEMA bkl_account_internal TO authenticated,service_role;
CREATE TABLE bkl_account_internal.delete_receipts(
 request_id uuid PRIMARY KEY,
 recipient text NOT NULL,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 expires_at timestamptz NOT NULL DEFAULT clock_timestamp()+interval '7 days',
 mail_state text NOT NULL DEFAULT 'pending' CHECK (mail_state IN ('pending','sent','held'))
);
ALTER TABLE bkl_account_internal.delete_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON bkl_account_internal.delete_receipts FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION bkl_account_internal.delete_blocker(p_uid uuid) RETURNS text
LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE r record; linked boolean;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM auth.users u JOIN public.profiles p ON p.id=u.id
  WHERE u.id=p_uid AND coalesce(u.is_anonymous,false)=false AND u.email_confirmed_at IS NOT NULL
  AND nullif(u.email,'') IS NOT NULL AND p.account_locked IS NOT TRUE) THEN RETURN 'unavailable'; END IF;
 IF EXISTS(SELECT 1 FROM public.admin_memberships WHERE user_id=p_uid)
 THEN RETURN 'admin_history'; END IF;
 IF EXISTS(SELECT 1 FROM storage.objects WHERE owner=p_uid OR owner_id=p_uid::text OR (bucket_id='bkl-gallery' AND split_part(name,'/',2)=p_uid::text))
 THEN RETURN 'storage_history'; END IF;
 IF EXISTS(SELECT 1 FROM storage.buckets WHERE owner_id=p_uid::text)
 OR EXISTS(SELECT 1 FROM storage.s3_multipart_uploads WHERE owner_id=p_uid::text)
 OR EXISTS(SELECT 1 FROM storage.s3_multipart_uploads_parts WHERE owner_id=p_uid::text)
 THEN RETURN 'storage_history'; END IF;
 IF EXISTS(SELECT 1 FROM auth.mfa_factors WHERE user_id=p_uid AND status='verified')
 THEN RETURN 'mfa_unavailable'; END IF;
 -- No historical row may be removed, relabelled, or anonymized by this restricted release.
 FOR r IN
  SELECT n.nspname AS ns,t.relname AS tab,a.attname AS col,c.confdeltype AS action, cardinality(c.conkey) AS key_count
  FROM pg_catalog.pg_constraint c JOIN pg_catalog.pg_class t ON t.oid=c.conrelid
  JOIN pg_catalog.pg_namespace n ON n.oid=t.relnamespace
  JOIN pg_catalog.pg_attribute a ON a.attrelid=t.oid AND a.attnum=c.conkey[1]
  WHERE c.contype='f' AND c.confrelid='auth.users'::regclass
    AND NOT (n.nspname='auth' AND c.confdeltype='c')
    AND NOT (n.nspname='public' AND t.relname IN ('profiles','user_consents','notifications') AND c.confdeltype='c')
 LOOP
   IF r.key_count<>1 THEN RETURN 'linked_history'; END IF;
   EXECUTE format('SELECT EXISTS(SELECT 1 FROM %I.%I WHERE %I=$1)',r.ns,r.tab,r.col)
     USING p_uid INTO linked;
   IF linked THEN RETURN 'linked_history'; END IF;
 END LOOP;
 -- Explicit known operational/safety attribution that has no auth FK.
 IF EXISTS(SELECT 1 FROM public.bkl_race_audit WHERE actor_id=p_uid)
 OR EXISTS(SELECT 1 FROM public.bkl_security_audit WHERE target_user_id=p_uid)
 OR EXISTS(SELECT 1 FROM public.bkl_news WHERE created_by=p_uid)
 OR EXISTS(SELECT 1 FROM bkl_registration_internal.event_consent_declarations WHERE approved_by=p_uid)
 OR EXISTS(SELECT 1 FROM bkl_registration_internal.consent_revision_receipts WHERE user_id=p_uid)
 THEN RETURN 'linked_history'; END IF;
 RETURN null;
END $$;
REVOKE ALL ON FUNCTION bkl_account_internal.delete_blocker(uuid) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION bkl_account_internal.own_delete_preview(p_uid uuid,p_session uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE reason text;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM auth.sessions WHERE id=p_session AND user_id=p_uid AND (not_after IS NULL OR not_after>clock_timestamp())) THEN
  RETURN jsonb_build_object('allowed',false,'reason','signin'); END IF;
 reason:=bkl_account_internal.delete_blocker(p_uid);
 RETURN jsonb_build_object('subject',p_uid,'allowed',reason IS NULL,'reason',reason,'activeTeams',false);
END $$;

CREATE FUNCTION bkl_account_internal.own_delete_commit(p_uid uuid,p_session uuid,p_fresh_session uuid,p_request uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE reason text; recipient text;
BEGIN
 IF p_uid IS NULL OR p_session IS NULL OR p_fresh_session IS NULL OR p_request IS NULL OR p_session=p_fresh_session THEN
  RETURN jsonb_build_object('status','not_deleted'); END IF;
 -- Parent key lock prevents new FK references and serializes repeated requests.
 SELECT u.email INTO recipient FROM auth.users u WHERE u.id=p_uid FOR UPDATE;
 IF NOT FOUND THEN RETURN jsonb_build_object('status','unknown'); END IF;
 IF NOT EXISTS(SELECT 1 FROM auth.sessions WHERE id=p_session AND user_id=p_uid AND (not_after IS NULL OR not_after>clock_timestamp()))
 OR NOT EXISTS(SELECT 1 FROM auth.sessions WHERE id=p_fresh_session AND user_id=p_uid
     AND created_at>=clock_timestamp()-interval '2 minutes' AND (not_after IS NULL OR not_after>clock_timestamp()))
 OR NOT EXISTS(SELECT 1 FROM auth.mfa_amr_claims 
    WHERE session_id=p_fresh_session AND authentication_method='password'
      AND created_at>=clock_timestamp()-interval '2 minutes')
 THEN RETURN jsonb_build_object('status','not_deleted'); END IF;
 reason:=bkl_account_internal.delete_blocker(p_uid);
 IF reason IS NOT NULL THEN RETURN jsonb_build_object('status','not_deleted','reason',reason); END IF;
 BEGIN
  DELETE FROM auth.users WHERE id=p_uid;
  IF NOT FOUND THEN RETURN jsonb_build_object('status','unknown'); END IF;
  INSERT INTO bkl_account_internal.delete_receipts(request_id,recipient) VALUES(p_request,recipient);
 EXCEPTION WHEN foreign_key_violation OR unique_violation THEN
  RETURN jsonb_build_object('status','not_deleted','reason','impact_changed');
 END;
 RETURN jsonb_build_object('status','deleted','confirmationMail','queued');
END $$;

CREATE FUNCTION bkl_account_internal.own_delete_receipt_status(p_request uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT coalesce((SELECT jsonb_build_object('status','deleted','confirmationMail',CASE WHEN mail_state='sent' THEN 'sent' WHEN mail_state='held' THEN 'held' ELSE 'queued' END)
 FROM bkl_account_internal.delete_receipts WHERE request_id=p_request AND expires_at>statement_timestamp()),jsonb_build_object('status','unknown'))
$$;
REVOKE ALL ON FUNCTION bkl_account_internal.own_delete_preview(uuid,uuid),bkl_account_internal.own_delete_commit(uuid,uuid,uuid,uuid),bkl_account_internal.own_delete_receipt_status(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION bkl_account_internal.own_delete_preview(uuid,uuid),bkl_account_internal.own_delete_commit(uuid,uuid,uuid,uuid),bkl_account_internal.own_delete_receipt_status(uuid) TO service_role;
CREATE FUNCTION public.bkl_own_delete_preview(p_uid uuid,p_session uuid) RETURNS jsonb
LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT bkl_account_internal.own_delete_preview(p_uid,p_session); $$;
CREATE FUNCTION public.bkl_own_delete_commit(p_uid uuid,p_session uuid,p_fresh_session uuid,p_request uuid) RETURNS jsonb
LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT bkl_account_internal.own_delete_commit(p_uid,p_session,p_fresh_session,p_request); $$;
CREATE FUNCTION public.bkl_own_delete_receipt_status(p_request uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $$ SELECT bkl_account_internal.own_delete_receipt_status(p_request); $$;
REVOKE ALL ON FUNCTION public.bkl_own_delete_preview(uuid,uuid),public.bkl_own_delete_commit(uuid,uuid,uuid,uuid),public.bkl_own_delete_receipt_status(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_own_delete_preview(uuid,uuid),public.bkl_own_delete_commit(uuid,uuid,uuid,uuid),public.bkl_own_delete_receipt_status(uuid) TO service_role;
-- Deletion proof is independent of the deleted auth row. Recipient and capability expire together.
CREATE FUNCTION bkl_account_internal.purge_expired_delete_receipts() RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE n bigint; BEGIN
 DELETE FROM bkl_account_internal.delete_receipts WHERE expires_at<=clock_timestamp();
 GET DIAGNOSTICS n=ROW_COUNT; RETURN n;
END $$;
REVOKE ALL ON FUNCTION bkl_account_internal.purge_expired_delete_receipts() FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION bkl_account_internal.active_session() RETURNS boolean
LANGUAGE sql SECURITY DEFINER STABLE SET search_path='' AS $$
 SELECT auth.uid() IS NOT NULL AND COALESCE(auth.jwt()->>'is_anonymous','false')<>'true'
 AND EXISTS(SELECT 1 FROM auth.users u JOIN auth.sessions s ON s.user_id=u.id
  WHERE u.id=auth.uid() AND u.is_anonymous IS NOT TRUE AND s.id::text=auth.jwt()->>'session_id'
    AND (s.not_after IS NULL OR s.not_after>statement_timestamp()))
$$;
REVOKE ALL ON FUNCTION bkl_account_internal.active_session() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION bkl_account_internal.active_session() TO authenticated;
CREATE FUNCTION bkl_account_internal.lock_live_upload_account() RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 -- Serialize with account deletion even if storage.objects has no auth.users FK.
 PERFORM 1 FROM auth.users u WHERE u.id=auth.uid() AND u.is_anonymous IS NOT TRUE FOR KEY SHARE;
 IF NOT FOUND THEN RETURN false; END IF;
 RETURN bkl_account_internal.active_session() AND EXISTS(
 SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS NOT TRUE);
END $$;
REVOKE ALL ON FUNCTION bkl_account_internal.lock_live_upload_account() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION bkl_account_internal.lock_live_upload_account() TO authenticated;
-- Restrictive policies compose with existing RLS; permissions and all existing event/role criteria are unchanged.
CREATE POLICY bkl_account_live_gallery_upload ON storage.objects AS RESTRICTIVE
 FOR INSERT TO authenticated WITH CHECK (bkl_account_internal.lock_live_upload_account());
CREATE POLICY bkl_account_live_results_event_read ON public.bkl_result_events AS RESTRICTIVE
 FOR SELECT TO authenticated USING ((SELECT bkl_account_internal.active_session()));
CREATE POLICY bkl_account_live_results_row_read ON public.bkl_result_rows AS RESTRICTIVE
 FOR SELECT TO authenticated USING ((SELECT bkl_account_internal.active_session()));
CREATE POLICY bkl_account_live_event_account_read ON public.events AS RESTRICTIVE
 FOR SELECT TO authenticated USING ((SELECT bkl_account_internal.active_session()));
CREATE POLICY bkl_account_live_qr_insert ON public.bkl_qr_scans AS RESTRICTIVE
 FOR INSERT TO authenticated WITH CHECK ((SELECT bkl_account_internal.active_session()));
