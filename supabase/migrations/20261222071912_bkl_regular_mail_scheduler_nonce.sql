SET LOCAL lock_timeout='3s';
-- Only a single event-scoped, expendable nonce enters the pg_net request queue.
-- Persistent worker and SMTP credentials remain in Edge Secrets/Vault.
CREATE TABLE bkl_mail_internal.regular_scheduled_requests (
 request_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 token_hash text NOT NULL UNIQUE,
 event_id uuid NOT NULL REFERENCES public.bkl_event_state(id) ON DELETE CASCADE,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 consumed_at timestamptz
);
ALTER TABLE bkl_mail_internal.regular_scheduled_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON bkl_mail_internal.regular_scheduled_requests FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION bkl_mail_internal.redeem_regular_scheduled_request(p_event uuid,p_token text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
BEGIN
 IF p_event IS NULL OR p_token IS NULL OR p_token !~ '^[a-f0-9]{64}$' THEN RETURN FALSE; END IF;
 UPDATE bkl_mail_internal.regular_scheduled_requests r
 SET consumed_at=clock_timestamp()
 WHERE r.event_id=p_event AND r.token_hash=encode(extensions.digest(p_token,'sha256'),'hex')
  AND r.consumed_at IS NULL AND r.created_at>clock_timestamp()-interval '2 minutes'
  AND EXISTS(SELECT 1 FROM bkl_mail_internal.regular_dispatch_release g
   WHERE g.event_id=r.event_id AND now()>=g.eligible_from AND now()<g.expires_at);
 RETURN FOUND;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_mail_internal.redeem_regular_scheduled_request(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION bkl_mail_internal.redeem_regular_scheduled_request(uuid,text) TO service_role;
CREATE OR REPLACE FUNCTION public.bkl_redeem_regular_scheduled_request(p_event uuid,p_token text)
RETURNS boolean LANGUAGE sql SECURITY INVOKER SET search_path=''
AS $f$ SELECT bkl_mail_internal.redeem_regular_scheduled_request(p_event,p_token); $f$;
REVOKE ALL ON FUNCTION public.bkl_redeem_regular_scheduled_request(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.bkl_redeem_regular_scheduled_request(uuid,text) TO service_role;
CREATE OR REPLACE FUNCTION bkl_mail_internal.tick_regular_mail()
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_event uuid; v_token text; v_gateway text; v_id bigint;
BEGIN
 IF NOT pg_try_advisory_xact_lock(240122,17) THEN RETURN NULL; END IF;
 -- Five candidates per worker call, up to 40 scheduler requests per rolling hour.
 -- Provider capacity and acceptance are separate from this bound.
 DELETE FROM bkl_mail_internal.regular_scheduled_requests WHERE created_at<clock_timestamp()-interval '2 days';
 IF (SELECT count(*) FROM bkl_mail_internal.regular_scheduled_requests WHERE created_at>clock_timestamp()-interval '1 hour')>=40 THEN RETURN NULL; END IF;
 SELECT g.event_id INTO v_event
 FROM bkl_mail_internal.regular_dispatch_release g
 JOIN public.bkl_event_state e ON e.id=g.event_id
 LEFT JOIN public.bkl_race_settings rs ON rs.event_id=e.id
 JOIN bkl_mail_internal.outbox o ON o.regular_source_event_id=e.id AND o.event_id=coalesce(rs.teams_event_id,e.id)
 JOIN public.teams t ON t.id=o.team_id AND t.event_id=o.event_id
 JOIN auth.users u ON u.id=o.user_id
 JOIN public.profiles p ON p.id=o.user_id
 WHERE now()>=g.eligible_from AND now()<g.expires_at
 AND e.app_data->>'type'='regular' AND e.app_data->>'status' IN ('published','registration-open','registration-closed','running')
 AND o.rehearsal IS FALSE AND o.created_at>=g.eligible_from AND o.created_at>now()-interval '1 day'
 AND o.sent_at IS NULL AND o.claim IS NULL AND o.next_attempt_at<=now() AND o.attempts<5
 AND (o.last_error IS NULL OR o.last_error LIKE 'smtp\_retry\_%' ESCAPE '\')
 AND t.status='participation_confirmed' AND t.participation_confirmed_at IS NOT NULL AND t.payment_confirmed_at IS NOT NULL
 AND p.account_locked IS FALSE AND NOT coalesce(u.is_anonymous,false)
 AND u.email_confirmed_at IS NOT NULL AND nullif(btrim(u.email),'') IS NOT NULL AND u.email=o.recipient
 AND EXISTS(SELECT 1 FROM public.team_members m WHERE m.user_id=o.user_id AND m.event_id=o.event_id AND m.team_id=o.team_id AND m.status='active' AND m.removed_at IS NULL)
 AND NOT EXISTS(SELECT 1 FROM bkl_mail_internal.regular_scheduled_requests r
  WHERE r.event_id=g.event_id AND r.consumed_at IS NULL AND r.created_at>clock_timestamp()-interval '2 minutes')
 ORDER BY o.created_at,o.id LIMIT 1;
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT decrypted_secret INTO v_gateway FROM vault.decrypted_secrets WHERE name='bkl_regular_gateway_jwt';
 IF nullif(v_gateway,'') IS NULL THEN RETURN NULL; END IF;
 v_token:=encode(extensions.gen_random_bytes(32),'hex');
 INSERT INTO bkl_mail_internal.regular_scheduled_requests(token_hash,event_id) VALUES(encode(extensions.digest(v_token,'sha256'),'hex'),v_event);
 SELECT net.http_post(
  url:='https://pewwmmkxzpzdidszijmm.supabase.co/functions/v1/bkl-regular-payment-mail',
  headers:=jsonb_build_object('content-type','application/json','Authorization','Bearer '||v_gateway,'x-bkl-scheduled-request',v_token),
  body:=jsonb_build_object('event_id',v_event),
  timeout_milliseconds:=60000
 ) INTO v_id;
 RETURN v_id;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_mail_internal.tick_regular_mail() FROM PUBLIC,anon,authenticated,service_role;
