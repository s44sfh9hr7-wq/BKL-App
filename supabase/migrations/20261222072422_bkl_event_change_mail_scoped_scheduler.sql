SET LOCAL lock_timeout='3s';
-- This migration adds authorized status/controls and a shared scheduler, but
-- neither activates the existing dormant capture trigger nor any delivery.
CREATE TABLE bkl_event_mail.runtime_control (
 singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
 enabled boolean NOT NULL DEFAULT false
);
INSERT INTO bkl_event_mail.runtime_control(singleton,enabled) VALUES(true,false);
ALTER TABLE bkl_event_mail.runtime_control ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON bkl_event_mail.runtime_control FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION bkl_event_mail.admin_status(p_event uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_event jsonb;
 v_global boolean;
 v_scheduler boolean;
 v_capture boolean;
 v_dispatch boolean;
 v_expiry timestamptz;
 v_revisions bigint;
 v_pending bigint;
 v_sent bigint;
 v_held bigint;
BEGIN
 IF auth.uid() IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR public.is_admin() IS NOT TRUE
 OR NOT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS FALSE)
 THEN RAISE EXCEPTION 'Keine Berechtigung'; END IF;
 SELECT app_data INTO v_event FROM public.bkl_event_state WHERE id=p_event;
 IF NOT FOUND OR v_event->>'type' IS DISTINCT FROM 'regular' OR coalesce(v_event->>'historicalEntry','false')='true'
 OR coalesce(v_event->>'status','') NOT IN ('published','registration-open','registration-closed','running') THEN
 RETURN jsonb_build_object('event_id',p_event,'available',false);
 END IF;
 SELECT enabled INTO v_global FROM bkl_event_mail.runtime_control WHERE singleton;
 SELECT EXISTS(SELECT 1 FROM cron.job WHERE jobname='bkl-regular-mail-dispatch' AND active) INTO v_scheduler;
 SELECT now()>=capture_from AND now()<expires_at, now()>=dispatch_from AND now()<expires_at,expires_at
 INTO v_capture,v_dispatch,v_expiry FROM bkl_event_mail.release WHERE event_id=p_event;
 SELECT count(*) INTO v_revisions FROM bkl_event_mail.revisions WHERE event_id=p_event;
 SELECT count(*) FILTER(WHERE q.sent_at IS NULL AND r.created_at>now()-interval '1 day' AND q.attempts<5 AND q.claim IS NULL AND (q.last_error IS NULL OR q.last_error ~ '^smtp_retry_4[0-9]{2}$')),
 count(*) FILTER(WHERE q.sent_at IS NOT NULL),
 count(*) FILTER(WHERE q.sent_at IS NULL AND (r.created_at<=now()-interval '1 day' OR q.attempts>=5 OR q.claim IS NOT NULL OR (q.last_error IS NOT NULL AND q.last_error !~ '^smtp_retry_4[0-9]{2}$')))
 INTO v_pending,v_sent,v_held
 FROM bkl_event_mail.recipients q JOIN bkl_event_mail.revisions r ON r.id=q.revision_id WHERE r.event_id=p_event;
 RETURN jsonb_build_object('event_id',p_event,'available',true,'system_enabled',coalesce(v_global,false),
 'scheduler_ready',v_scheduler,'capture_active',coalesce(v_global,false) AND coalesce(v_capture,false),'dispatch_active',coalesce(v_global,false) AND coalesce(v_dispatch,false),
 'expires_at',v_expiry,'revisions',v_revisions,'pending',v_pending,'sent',v_sent,'held',v_held);
END;
$f$;
REVOKE ALL ON FUNCTION bkl_event_mail.admin_status(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- The browser can read aggregated counts only, not recipients nor revisions.
CREATE OR REPLACE FUNCTION public.bkl_event_change_mail_status(p_event uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=''
AS $f$ SELECT bkl_event_mail.admin_status(p_event) $f$;
REVOKE ALL ON FUNCTION public.bkl_event_change_mail_status(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.bkl_event_change_mail_status(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION bkl_event_mail.set_release(p_event uuid,p_enable boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE v_event jsonb; v_now timestamptz:=clock_timestamp(); v_existing bkl_event_mail.release%ROWTYPE;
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
CREATE OR REPLACE FUNCTION public.bkl_event_change_mail_release(p_event uuid,p_enable boolean)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=''
AS $f$ SELECT bkl_event_mail.set_release(p_event,p_enable) $f$;
REVOKE ALL ON FUNCTION public.bkl_event_change_mail_release(uuid,boolean) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.bkl_event_change_mail_release(uuid,boolean) TO authenticated;
create or replace function bkl_event_mail.capture_change()
returns trigger language plpgsql security definer set search_path='' as $$
declare
  a jsonb := old.app_data;
  b jsonb := new.app_data;
  fields text[] := array[]::text[];
  notice uuid;
begin
  -- A draft's first publication, a test BKL and archived events are not change notices.
  if not exists(select 1 from bkl_event_mail.runtime_control where singleton and enabled)
     or a->>'type' is distinct from 'regular' or b->>'type' is distinct from 'regular'
     or coalesce(a->>'historicalEntry','false')='true' or coalesce(b->>'historicalEntry','false')='true'
     or coalesce(a->>'status','') not in ('published','registration-open','registration-closed','running')
     or coalesce(b->>'status','') not in ('published','registration-open','registration-closed','running')
  then return new; end if;
  if bkl_event_mail.material_text(a->>'date') is distinct from bkl_event_mail.material_text(b->>'date')
  then fields := array_append(fields,'date'); end if;
  if bkl_event_mail.material_text(a->>'startTime') is distinct from bkl_event_mail.material_text(b->>'startTime')
  then fields := array_append(fields,'start_time'); end if;
  if bkl_event_mail.material_text(a->>'location') is distinct from bkl_event_mail.material_text(b->>'location')
     or bkl_event_mail.material_text(a->>'navTarget') is distinct from bkl_event_mail.material_text(b->>'navTarget')
  then fields := array_append(fields,'venue'); end if;
  if bkl_event_mail.rules_content(a->'rulesDocument') is distinct from bkl_event_mail.rules_content(b->'rulesDocument')
  then fields := array_append(fields,'rules'); end if;
  if cardinality(fields)=0 or not exists(
    select 1 from bkl_event_mail.release g where g.event_id=new.id
      and now()>=g.capture_from and now()<g.expires_at for share
  ) then return new; end if;
  insert into bkl_event_mail.revisions(event_id,event_name,changes) values
    (new.id,coalesce(nullif(btrim(b->>'name'),''),'Bierkistenlauf Polch'),fields)
    returning id into notice;
  -- Audience is all reachable confirmed BKL accounts, not the entrant list.
  -- Store account IDs only; the worker must resolve the current confirmed address at dispatch.
  insert into bkl_event_mail.recipients(revision_id,user_id)
    select notice,u.id from auth.users u join public.profiles p on p.id=u.id
    where u.email_confirmed_at is not null and nullif(btrim(u.email),'') is not null
      and not coalesce(u.is_anonymous,false) and p.account_locked is false;
  return new;
end;
$$;
revoke all on function bkl_event_mail.capture_change() from public, anon, authenticated;
create or replace function bkl_event_mail.claim_batch(p_event_id uuid,p_test_recipient text)
returns table(id uuid,claim uuid,recipient text,event_name text,changes text[],event_id uuid)
language sql security definer set search_path='' as $$
  with picked as (
    select q.id,u.email,r.event_name,r.changes,r.event_id
      from bkl_event_mail.recipients q
      join bkl_event_mail.revisions r on r.id=q.revision_id
      join public.bkl_event_state e on e.id=r.event_id
      join auth.users u on u.id=q.user_id
      join public.profiles p on p.id=u.id and p.account_locked is false
      join bkl_event_mail.release g on g.event_id=r.event_id
      where r.event_id=p_event_id and exists(select 1 from bkl_event_mail.runtime_control where singleton and enabled) and now()>=g.dispatch_from and now()<g.expires_at
        and r.created_at>=g.capture_from and q.sent_at is null and q.claim is null and q.next_attempt_at<=now()
        and q.attempts<5 and r.created_at>now()-interval '1 day'
        and (q.last_error is null or q.last_error ~ '^smtp_retry_4[0-9]{2}$')
        and e.app_data->>'type'='regular' and coalesce(e.app_data->>'historicalEntry','false')<>'true'
        and e.app_data->>'status' in ('published','registration-open','registration-closed','running')
        and u.email_confirmed_at is not null and nullif(btrim(u.email),'') is not null
        and not coalesce(u.is_anonymous,false)
        and (p_test_recipient is null or u.email=p_test_recipient)
      order by r.created_at,q.id limit 5 for update of q skip locked
  )
  update bkl_event_mail.recipients q
    set claim=gen_random_uuid(),attempts=q.attempts+1,next_attempt_at=now()+interval '10 minutes'
    from picked p where q.id=p.id
    returning q.id,q.claim,p.email,p.event_name,p.changes,p.event_id;
$$;
-- Extend the already approved payment schedule without starting another job.
ALTER TABLE bkl_mail_internal.regular_scheduled_requests ADD COLUMN queue_kind text NOT NULL DEFAULT 'payment' CHECK(queue_kind IN ('payment','event_change'));
CREATE OR REPLACE FUNCTION bkl_mail_internal.redeem_regular_scheduled_request(p_event uuid,p_token text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
BEGIN
 IF p_event IS NULL OR p_token IS NULL OR p_token !~ '^[a-f0-9]{64}$' THEN RETURN FALSE; END IF;
 UPDATE bkl_mail_internal.regular_scheduled_requests r
 SET consumed_at=clock_timestamp()
 WHERE r.queue_kind='payment' AND r.event_id=p_event AND r.token_hash=encode(extensions.digest(p_token,'sha256'),'hex')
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
CREATE OR REPLACE FUNCTION bkl_mail_internal.redeem_event_change_scheduled_request(p_event uuid,p_token text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
BEGIN
 IF p_event IS NULL OR p_token IS NULL OR p_token !~ '^[a-f0-9]{64}$' THEN RETURN FALSE; END IF;
 UPDATE bkl_mail_internal.regular_scheduled_requests r
 SET consumed_at=clock_timestamp()
 WHERE r.queue_kind='event_change' AND r.event_id=p_event AND r.token_hash=encode(extensions.digest(p_token,'sha256'),'hex')
  AND r.consumed_at IS NULL AND r.created_at>clock_timestamp()-interval '2 minutes'
  AND EXISTS(SELECT 1 FROM bkl_event_mail.runtime_control WHERE singleton AND enabled)
  AND EXISTS(SELECT 1 FROM bkl_event_mail.release g
   WHERE g.event_id=r.event_id AND now()>=g.dispatch_from AND now()<g.expires_at);
 RETURN FOUND;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_mail_internal.redeem_event_change_scheduled_request(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION bkl_mail_internal.redeem_event_change_scheduled_request(uuid,text) TO service_role;
CREATE OR REPLACE FUNCTION public.bkl_redeem_event_change_scheduled_request(p_event uuid,p_token text)
RETURNS boolean LANGUAGE sql SECURITY INVOKER SET search_path=''
AS $f$ SELECT bkl_mail_internal.redeem_event_change_scheduled_request(p_event,p_token); $f$;
REVOKE ALL ON FUNCTION public.bkl_redeem_event_change_scheduled_request(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.bkl_redeem_event_change_scheduled_request(uuid,text) TO service_role;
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
 ) q ORDER BY q.queued_at,q.queue_id LIMIT 1;
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT decrypted_secret INTO v_gateway FROM vault.decrypted_secrets WHERE name='bkl_regular_gateway_jwt';
 IF nullif(v_gateway,'') IS NULL THEN RETURN NULL; END IF;
 v_token:=encode(extensions.gen_random_bytes(32),'hex');
 INSERT INTO bkl_mail_internal.regular_scheduled_requests(token_hash,event_id,queue_kind)
 VALUES(encode(extensions.digest(v_token,'sha256'),'hex'),v_event,v_kind);
 v_url:=CASE v_kind WHEN 'payment' THEN 'https://pewwmmkxzpzdidszijmm.supabase.co/functions/v1/bkl-regular-payment-mail'
 WHEN 'event_change' THEN 'https://pewwmmkxzpzdidszijmm.supabase.co/functions/v1/bkl-event-change-mail' END;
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
