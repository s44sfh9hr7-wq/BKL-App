SET LOCAL lock_timeout='3s';
ALTER TABLE bkl_mail_internal.regular_scheduled_requests DROP CONSTRAINT regular_scheduled_requests_queue_kind_check;
ALTER TABLE bkl_mail_internal.regular_scheduled_requests ADD CONSTRAINT regular_scheduled_requests_queue_kind_check CHECK(queue_kind IN ('payment','event_change','replacement'));
-- Future payment/participation-mail release includes the separately approved incoming
-- replacement participation confirmation, with the same exact event and interval.
CREATE FUNCTION bkl_replacement_internal.release_with_payment()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
BEGIN
 INSERT INTO bkl_replacement_internal.dispatch_release(source_event_id,eligible_from,expires_at)
 VALUES(NEW.event_id,NEW.eligible_from,NEW.expires_at) ON CONFLICT(source_event_id) DO NOTHING;
 RETURN NEW;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_replacement_internal.release_with_payment() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER bkl_replacement_release_with_payment AFTER INSERT ON bkl_mail_internal.regular_dispatch_release
FOR EACH ROW EXECUTE FUNCTION bkl_replacement_internal.release_with_payment();
-- Existing windows, if any, are not backfilled: no historical mail is released.
CREATE OR REPLACE FUNCTION bkl_replacement_internal.redeem_scheduled_request(p_event uuid,p_token text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
BEGIN
 IF p_event IS NULL OR p_token IS NULL OR p_token !~ '^[a-f0-9]{64}$' THEN RETURN FALSE; END IF;
 UPDATE bkl_mail_internal.regular_scheduled_requests r SET consumed_at=clock_timestamp()
 WHERE r.queue_kind='replacement' AND r.event_id=p_event AND r.token_hash=encode(extensions.digest(p_token,'sha256'),'hex')
  AND r.consumed_at IS NULL AND r.created_at>clock_timestamp()-interval '2 minutes'
  AND EXISTS(SELECT 1 FROM bkl_replacement_internal.dispatch_release g
   WHERE g.source_event_id=r.event_id AND clock_timestamp()>=g.eligible_from AND clock_timestamp()<g.expires_at);
 RETURN FOUND;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_replacement_internal.redeem_scheduled_request(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION bkl_replacement_internal.redeem_scheduled_request(uuid,text) TO service_role;
CREATE OR REPLACE FUNCTION public.bkl_redeem_replacement_scheduled_request(p_event uuid,p_token text)
RETURNS boolean LANGUAGE sql SECURITY INVOKER SET search_path=''
AS $f$ SELECT bkl_replacement_internal.redeem_scheduled_request(p_event,p_token); $f$;
REVOKE ALL ON FUNCTION public.bkl_redeem_replacement_scheduled_request(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.bkl_redeem_replacement_scheduled_request(uuid,text) TO service_role;

CREATE OR REPLACE FUNCTION bkl_mail_internal.tick_regular_mail()
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_event uuid; v_kind text; v_url text; v_token text; v_gateway text; v_id bigint;
BEGIN
 IF NOT pg_try_advisory_xact_lock(240122,17) THEN RETURN NULL; END IF;
 -- Five candidates per worker call, up to 40 scheduler requests per rolling hour.
 -- Provider capacity and acceptance are separate from this bound.
 DELETE FROM bkl_mail_internal.regular_scheduled_requests WHERE created_at<clock_timestamp()-interval '2 days';
 IF (SELECT count(*) FROM bkl_mail_internal.regular_scheduled_requests WHERE created_at>clock_timestamp()-interval '1 hour')>=40 THEN RETURN NULL; END IF;
 SELECT q.event_id,q.queue_kind INTO v_event,v_kind FROM (
 SELECT g.event_id,'payment'::text AS queue_kind,o.created_at AS queued_at,o.id AS queue_id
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
  WHERE r.queue_kind='payment' AND r.event_id=g.event_id AND r.consumed_at IS NULL AND r.created_at>clock_timestamp()-interval '2 minutes')
 UNION ALL
 SELECT g.event_id,'event_change'::text AS queue_kind,r.created_at AS queued_at,em.id AS queue_id
 FROM bkl_event_mail.release g
 JOIN bkl_event_mail.runtime_control cfg ON cfg.singleton AND cfg.enabled
 JOIN public.bkl_event_state e ON e.id=g.event_id
 JOIN bkl_event_mail.revisions r ON r.event_id=g.event_id
 JOIN bkl_event_mail.recipients em ON em.revision_id=r.id
 JOIN auth.users u ON u.id=em.user_id
 JOIN public.profiles p ON p.id=em.user_id AND p.account_locked IS FALSE
 WHERE now()>=g.dispatch_from AND now()<g.expires_at AND r.created_at>=g.capture_from
 AND r.created_at>now()-interval '1 day' AND em.sent_at IS NULL AND em.claim IS NULL AND em.next_attempt_at<=now() AND em.attempts<5
 AND (em.last_error IS NULL OR em.last_error ~ '^smtp_retry_4[0-9]{2}$')
 AND e.app_data->>'type'='regular' AND coalesce(e.app_data->>'historicalEntry','false')<>'true'
 AND e.app_data->>'status' IN ('published','registration-open','registration-closed','running')
 AND u.email_confirmed_at IS NOT NULL AND nullif(btrim(u.email),'') IS NOT NULL AND NOT coalesce(u.is_anonymous,false)
 AND NOT EXISTS(SELECT 1 FROM bkl_mail_internal.regular_scheduled_requests sr
  WHERE sr.queue_kind='event_change' AND sr.event_id=g.event_id AND sr.consumed_at IS NULL AND sr.created_at>clock_timestamp()-interval '2 minutes')
 UNION ALL
 SELECT m.source_event_id AS event_id,'replacement'::text AS queue_kind,m.created_at AS queued_at,m.replacement_id AS queue_id FROM bkl_replacement_internal.mail_intents m
 join bkl_replacement_internal.dispatch_release g on g.source_event_id=m.source_event_id
 join public.bkl_event_state e on e.id=m.source_event_id
 left join public.bkl_race_settings s on s.event_id=e.id
 join public.participant_replacements r on r.id=m.replacement_id and r.event_id=coalesce(s.teams_event_id,e.id) and r.replacement_user_id=m.recipient_id
 join public.teams t on t.id=r.team_id and t.event_id=r.event_id join auth.users u on u.id=m.recipient_id join public.profiles p on p.id=m.recipient_id
 where clock_timestamp()>=g.eligible_from and clock_timestamp()<g.expires_at
 and coalesce(e.app_data->>'type','regular')='regular' and e.app_data->>'status' in ('published','registration-open','registration-closed','running','completed')
 and m.created_at>=g.eligible_from and m.created_at>clock_timestamp()-interval '1 day'
 and m.sent_at is null and m.claim is null and m.next_attempt_at<=clock_timestamp() and m.attempts<5 and (m.last_error is null or m.last_error like 'smtp\_retry\_%' escape '\')
 and t.participation_confirmed_at is not null and p.account_locked is false and not coalesce(u.is_anonymous,false) and u.email_confirmed_at is not null and u.email=m.recipient
 and not exists(select 1 from public.bkl_event_state other left join public.bkl_race_settings x on x.event_id=other.id where other.id<>e.id and coalesce(x.teams_event_id,other.id)=r.event_id)
 and exists(select 1 from public.team_members member where member.event_id=r.event_id and member.team_id=r.team_id and member.user_id=m.recipient_id and member.status='active' and member.removed_at is null)
 and not exists(select 1 from bkl_mail_internal.regular_scheduled_requests x where x.queue_kind='replacement' and x.event_id=m.source_event_id and x.consumed_at is null and x.created_at>clock_timestamp()-interval '2 minutes')

 ) q ORDER BY q.queued_at,q.queue_id LIMIT 1;
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT decrypted_secret INTO v_gateway FROM vault.decrypted_secrets WHERE name='bkl_regular_gateway_jwt';
 IF nullif(v_gateway,'') IS NULL THEN RETURN NULL; END IF;
 v_token:=encode(extensions.gen_random_bytes(32),'hex');
 INSERT INTO bkl_mail_internal.regular_scheduled_requests(token_hash,event_id,queue_kind)
 VALUES(encode(extensions.digest(v_token,'sha256'),'hex'),v_event,v_kind);
 v_url:=CASE v_kind WHEN 'payment' THEN 'https://pewwmmkxzpzdidszijmm.supabase.co/functions/v1/bkl-regular-payment-mail'
 WHEN 'event_change' THEN 'https://pewwmmkxzpzdidszijmm.supabase.co/functions/v1/bkl-event-change-mail'
 WHEN 'replacement' THEN 'https://pewwmmkxzpzdidszijmm.supabase.co/functions/v1/bkl-replacement-mail' END;
 SELECT net.http_post(
  url:=v_url,
  headers:=jsonb_build_object('content-type','application/json','Authorization','Bearer '||v_gateway,'x-bkl-scheduled-request',v_token),
  body:=jsonb_build_object('event_id',v_event),
  timeout_milliseconds:=60000
 ) INTO v_id;
 RETURN v_id;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_mail_internal.tick_regular_mail() FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION bkl_event_mail.set_release(p_event uuid,p_enable boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE v_event jsonb; v_now timestamptz:=now(); v_existing bkl_event_mail.release%ROWTYPE;
BEGIN
 IF auth.uid() IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR public.is_master() IS NOT TRUE
 OR NOT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS FALSE)
 THEN RAISE EXCEPTION 'Nur Master-Administratoren können den Versand freigeben'; END IF;
 IF p_enable IS NULL THEN RAISE EXCEPTION 'Freigabe fehlt'; END IF;
 SELECT app_data INTO v_event FROM public.bkl_event_state WHERE id=p_event FOR UPDATE;
 IF NOT FOUND OR v_event->>'type' IS DISTINCT FROM 'regular' OR coalesce(v_event->>'historicalEntry','false')='true'
 OR coalesce(v_event->>'status','') NOT IN ('published','registration-open','registration-closed','running')
 THEN RAISE EXCEPTION 'Nur veröffentlichte reguläre Veranstaltungen sind zulässig'; END IF;
 IF p_enable THEN
  IF NOT EXISTS(SELECT 1 FROM bkl_event_mail.runtime_control WHERE singleton AND enabled FOR SHARE)
  THEN RAISE EXCEPTION 'Versanddienst noch nicht freigegeben'; END IF;
  IF NOT EXISTS(SELECT 1 FROM cron.job WHERE jobname='bkl-regular-mail-dispatch' AND active)
  THEN RAISE EXCEPTION 'Automatischer Versanddienst nicht verfügbar'; END IF;
  SELECT * INTO v_existing FROM bkl_event_mail.release WHERE event_id=p_event FOR UPDATE;
  -- Retry is idempotent while active; after expiry or revocation there is no
  -- retrospective delivery of the old queue.
  IF NOT FOUND OR v_existing.dispatch_from IS NULL OR v_existing.expires_at<=v_now THEN
   INSERT INTO bkl_event_mail.release(event_id,capture_from,dispatch_from,expires_at)
   VALUES(p_event,v_now,v_now,v_now+interval '365 days')
   ON CONFLICT(event_id) DO UPDATE SET capture_from=excluded.capture_from,dispatch_from=excluded.dispatch_from,expires_at=excluded.expires_at;
  END IF;
 ELSE
  -- Keep the audit rows, but close both capture and dispatch windows.
  UPDATE bkl_event_mail.release SET dispatch_from=null,expires_at=greatest(capture_from+interval '1 microsecond',v_now)
   WHERE event_id=p_event AND expires_at>v_now;
 END IF;
 RETURN bkl_event_mail.admin_status(p_event);
END;
$f$;
REVOKE ALL ON FUNCTION bkl_event_mail.set_release(uuid,boolean) FROM PUBLIC,anon,authenticated,service_role;
