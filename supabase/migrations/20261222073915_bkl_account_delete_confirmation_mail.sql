SET LOCAL lock_timeout='3s';
-- No receipt is created or dispatched by this migration.
-- The account deletion transaction alone creates a receipt; PostgreSQL retains it for seven days.
ALTER TABLE bkl_account_internal.delete_receipts ALTER COLUMN recipient DROP NOT NULL;
ALTER TABLE bkl_account_internal.delete_receipts ADD COLUMN mail_claim uuid,
 ADD COLUMN mail_attempts integer NOT NULL DEFAULT 0 CHECK(mail_attempts BETWEEN 0 AND 5),
 ADD COLUMN mail_next_attempt timestamptz NOT NULL DEFAULT clock_timestamp(),
 ADD COLUMN mail_sent_at timestamptz,
 ADD COLUMN mail_error text;
ALTER TABLE bkl_account_internal.delete_receipts ADD CONSTRAINT bkl_delete_mail_safe_recipient
 CHECK ((mail_state='sent' AND recipient IS NULL AND mail_sent_at IS NOT NULL AND mail_claim IS NULL)
 OR (mail_state IN ('pending','held') AND recipient IS NOT NULL AND mail_sent_at IS NULL));
CREATE TABLE bkl_account_internal.mail_scheduled_requests(
 request_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 token_hash text NOT NULL UNIQUE,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 consumed_at timestamptz
);
ALTER TABLE bkl_account_internal.mail_scheduled_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON bkl_account_internal.mail_scheduled_requests FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION bkl_account_internal.claim_delete_receipt_mail(p_nonce text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE result jsonb;
BEGIN
 IF p_nonce IS NULL OR p_nonce !~ '^[a-f0-9]{64}$' THEN RETURN jsonb_build_object('authorized',false); END IF;
 UPDATE bkl_account_internal.mail_scheduled_requests r SET consumed_at=clock_timestamp()
 WHERE r.token_hash=encode(extensions.digest(p_nonce,'sha256'),'hex') AND r.consumed_at IS NULL
 AND r.created_at>clock_timestamp()-interval '2 minutes';
 IF NOT FOUND THEN RETURN jsonb_build_object('authorized',false); END IF;
 WITH eligible AS (
  SELECT r.request_id FROM bkl_account_internal.delete_receipts r WHERE r.mail_state='pending'
   AND r.mail_claim IS NULL AND r.mail_attempts<5 AND r.mail_next_attempt<=clock_timestamp()
   AND r.expires_at>clock_timestamp()+interval '1 minute'
   AND r.recipient IS NOT NULL AND (r.mail_error IS NULL OR r.mail_error ~ '^smtp_retry_4[0-9][0-9]$')
   ORDER BY r.created_at,r.request_id LIMIT 3 FOR UPDATE OF r SKIP LOCKED
 ), claimed AS (
  UPDATE bkl_account_internal.delete_receipts r SET mail_claim=gen_random_uuid(), mail_attempts=mail_attempts+1
  FROM eligible e WHERE r.request_id=e.request_id
  RETURNING r.request_id,r.mail_claim,r.recipient
 )
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',request_id,'claim',mail_claim,'recipient',recipient)),'[]'::jsonb) INTO result FROM claimed;
 RETURN jsonb_build_object('authorized',true,'rows',result);
END $$;
CREATE FUNCTION bkl_account_internal.finish_delete_receipt_mail(p_id uuid,p_claim uuid,p_result text,p_error text DEFAULT NULL) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF p_id IS NULL OR p_claim IS NULL OR p_result IS NULL OR p_result NOT IN('sent','retry','hold')
 OR (p_result='sent' AND p_error IS NOT NULL)
 OR (p_result='retry' AND coalesce(p_error,'') !~ '^smtp_retry_4[0-9][0-9]$')
 OR (p_result='hold' AND coalesce(p_error,'') !~ '^hold_(smtp_5[0-9][0-9]|smtp_result_unclear|invalid_recipient)$')
 THEN RETURN false; END IF;
 UPDATE bkl_account_internal.delete_receipts r SET
  mail_state=CASE WHEN p_result='sent' THEN 'sent' WHEN p_result='retry' AND r.mail_attempts<5 THEN 'pending' ELSE 'held' END,
  recipient=CASE WHEN p_result='sent' THEN NULL ELSE r.recipient END,
  mail_claim=NULL,
  mail_sent_at=CASE WHEN p_result='sent' THEN clock_timestamp() ELSE NULL END,
  mail_next_attempt=CASE WHEN p_result='retry' THEN clock_timestamp()+interval '10 minutes' ELSE r.mail_next_attempt END,
  mail_error=p_error
 WHERE r.request_id=p_id AND r.mail_claim=p_claim AND r.mail_state='pending' AND r.expires_at>clock_timestamp();
 RETURN FOUND;
END $$;
REVOKE ALL ON FUNCTION bkl_account_internal.claim_delete_receipt_mail(text),bkl_account_internal.finish_delete_receipt_mail(uuid,uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION bkl_account_internal.claim_delete_receipt_mail(text),bkl_account_internal.finish_delete_receipt_mail(uuid,uuid,text,text) TO service_role;
CREATE FUNCTION public.bkl_claim_account_delete_mail(p_nonce text) RETURNS jsonb
LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT bkl_account_internal.claim_delete_receipt_mail(p_nonce); $$;
CREATE FUNCTION public.bkl_finish_account_delete_mail(p_id uuid,p_claim uuid,p_result text,p_error text DEFAULT NULL) RETURNS boolean
LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT bkl_account_internal.finish_delete_receipt_mail(p_id,p_claim,p_result,p_error); $$;
REVOKE ALL ON FUNCTION public.bkl_claim_account_delete_mail(text),public.bkl_finish_account_delete_mail(uuid,uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.bkl_claim_account_delete_mail(text),public.bkl_finish_account_delete_mail(uuid,uuid,text,text) TO service_role;

CREATE FUNCTION bkl_account_internal.tick_delete_receipt_mail() RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE nonce text; gateway text; req bigint;
BEGIN
 IF NOT pg_try_advisory_xact_lock(240122,91) THEN RETURN NULL; END IF;
 DELETE FROM bkl_account_internal.mail_scheduled_requests WHERE created_at<clock_timestamp()-interval '2 days';
 -- Maximum 3 recipients per request and 10 account-deletion dispatch requests per rolling hour.
 -- The common dispatcher may throttle more strictly; no GMX provider capacity is inferred.
 IF (SELECT count(*) FROM bkl_account_internal.mail_scheduled_requests WHERE created_at>clock_timestamp()-interval '1 hour')>=10 THEN RETURN NULL; END IF;
 IF EXISTS(SELECT 1 FROM bkl_account_internal.mail_scheduled_requests WHERE consumed_at IS NULL AND created_at>clock_timestamp()-interval '2 minutes') THEN RETURN NULL; END IF;
 IF NOT EXISTS(SELECT 1 FROM bkl_account_internal.delete_receipts r WHERE r.mail_state='pending'
  AND r.mail_claim IS NULL AND r.mail_attempts<5 AND r.mail_next_attempt<=clock_timestamp()
  AND r.expires_at>clock_timestamp()+interval '1 minute' AND r.recipient IS NOT NULL
  AND (r.mail_error IS NULL OR r.mail_error ~ '^smtp_retry_4[0-9][0-9]$')) THEN RETURN NULL; END IF;
 SELECT decrypted_secret INTO gateway FROM vault.decrypted_secrets WHERE name='bkl_regular_gateway_jwt';
 IF nullif(gateway,'') IS NULL THEN RETURN NULL; END IF;
 nonce:=encode(extensions.gen_random_bytes(32),'hex');
 INSERT INTO bkl_account_internal.mail_scheduled_requests(token_hash) VALUES(encode(extensions.digest(nonce,'sha256'),'hex'));
 SELECT net.http_post(
  url:='https://pewwmmkxzpzdidszijmm.supabase.co/functions/v1/bkl-own-delete-mail',
  headers:=jsonb_build_object('content-type','application/json','Authorization','Bearer '||gateway,'x-bkl-scheduled-request',nonce),
  body:=jsonb_build_object('kind','account_deleted'),
  timeout_milliseconds:=45000
 ) INTO req;
 RETURN req;
END $$;
REVOKE ALL ON FUNCTION bkl_account_internal.tick_delete_receipt_mail() FROM PUBLIC,anon,authenticated,service_role;
