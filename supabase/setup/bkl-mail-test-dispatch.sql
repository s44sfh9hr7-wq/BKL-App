-- BKL Loeschtest only. Does not create a cron job, enable dispatch, or write secrets.
begin;
create schema if not exists bkl_mail_dispatch;
revoke all on schema bkl_mail_dispatch from public, anon, authenticated, service_role;
create table bkl_mail_dispatch.gate (
  singleton boolean primary key default true check(singleton),
  enabled boolean not null default false
);
insert into bkl_mail_dispatch.gate default values;
alter table bkl_mail_dispatch.gate enable row level security;
revoke all on table bkl_mail_dispatch.gate from public,anon,authenticated,service_role;

create function bkl_mail_dispatch.request_test_delivery()
returns bigint language plpgsql security invoker set search_path='' as $$
declare
  gateway_jwt text;
  worker_token text;
  test_recipient text;
begin
  if not exists(select 1 from bkl_mail_dispatch.gate where enabled) then return null; end if;
  select max(decrypted_secret) into test_recipient
    from vault.decrypted_secrets where name='bkl_test_mail_recipient' having count(*)=1;
  if test_recipient is null or test_recipient !~ '^[^[:space:]@<>(),;]+@[^[:space:]@<>(),;]+$'
     or not exists(select 1 from bkl_mail_internal.outbox
       where recipient=test_recipient and sent_at is null and claim is null
         and next_attempt_at<=now() and (last_error is null or left(last_error,11)='smtp_retry_')
         and (first_attempt_at is null or first_attempt_at>now()-interval '23 hours'))
  then return null; end if;
  select max(decrypted_secret) into gateway_jwt
    from vault.decrypted_secrets where name='bkl_test_mail_gateway_jwt' having count(*)=1;
  select max(decrypted_secret) into worker_token
    from vault.decrypted_secrets where name='bkl_test_mail_worker_token' having count(*)=1;
  if gateway_jwt is null or length(worker_token)<32 or worker_token is null
     or gateway_jwt !~ '^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$'
     or worker_token !~ '^[A-Za-z0-9_-]+$'
  then return null; end if;
  return net.http_post(
    url:='https://loacebumjvljocdzjmip.supabase.co/functions/v1/bkl-confirmation-mail',
    headers:=jsonb_build_object('Content-Type','application/json','Authorization','Bearer '||gateway_jwt,
       'x-bkl-worker-token',worker_token),
    body:='{}'::jsonb,
    timeout_milliseconds:=25000
  );
end;
$$;
revoke all on function bkl_mail_dispatch.request_test_delivery() from public,anon,authenticated,service_role;
commit;
