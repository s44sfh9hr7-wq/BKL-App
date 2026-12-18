-- Dormant installation. Requires deliberate trigger activation and per-event release.
begin;
set local lock_timeout='3s';
create schema if not exists bkl_event_mail;
revoke all on schema bkl_event_mail from public, anon, authenticated;
-- None are created by this migration; capture and sending are independently gated.
create table bkl_event_mail.release (
 event_id uuid primary key references public.bkl_event_state(id) on delete cascade,
 capture_from timestamptz not null,
 expires_at timestamptz not null check (expires_at>capture_from),
 dispatch_from timestamptz,
 check(dispatch_from is null or (dispatch_from>=capture_from and dispatch_from<expires_at))
);
alter table bkl_event_mail.release enable row level security;
revoke all on bkl_event_mail.release from public,anon,authenticated,service_role;

create table bkl_event_mail.revisions (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.bkl_event_state(id) on delete cascade,
  event_name text not null,
  changes text[] not null,
  created_at timestamptz not null default now()
);
create table bkl_event_mail.recipients (
  id uuid not null unique default gen_random_uuid(),
  revision_id uuid not null references bkl_event_mail.revisions(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  claim uuid,
  attempts integer not null default 0,
  next_attempt_at timestamptz not null default now(),
  sent_at timestamptz,
  provider_id text,
  last_error text,
  primary key(revision_id,user_id)
);
alter table bkl_event_mail.revisions enable row level security;
alter table bkl_event_mail.recipients enable row level security;
revoke all on all tables in schema bkl_event_mail from public, anon, authenticated;

create function bkl_event_mail.material_text(p_value text)
returns text language sql immutable security invoker set search_path='' as $$
  select nullif(btrim(regexp_replace(coalesce(p_value,''),'[[:space:]]+',' ','g')),'');
$$;
revoke all on function bkl_event_mail.material_text(text) from public, anon, authenticated;

create function bkl_event_mail.rules_content(p_doc jsonb)
returns jsonb language sql immutable security invoker set search_path='' as $$
  select jsonb_build_object(
    'rules',coalesce((select jsonb_agg(rule order by ord)
      from (select bkl_event_mail.material_text(value) as rule, ord
        from jsonb_array_elements_text(case when jsonb_typeof(p_doc->'rules')='array'
               then p_doc->'rules' else '[]'::jsonb end) with ordinality as x(value,ord)) clean
      where rule is not null),'[]'::jsonb),
    'penalties',coalesce((select jsonb_agg(item order by item)
      from (select distinct jsonb_build_array(bkl_event_mail.material_text(value->>'name'),
         case when value->>'minutes' ~ '^[0-9]{1,6}(\.[0-9]{1,4})?$'
           then to_jsonb((value->>'minutes')::numeric) else to_jsonb(value->>'minutes') end) as item
         from jsonb_array_elements(case when jsonb_typeof(p_doc->'penalties')='array'
           then p_doc->'penalties' else '[]'::jsonb end) x(value)
         where jsonb_typeof(value)='object') clean),'[]'::jsonb)
  );
$$;
revoke all on function bkl_event_mail.rules_content(jsonb) from public, anon, authenticated;

create function bkl_event_mail.capture_change()
returns trigger language plpgsql security definer set search_path='' as $$
declare
  a jsonb := old.app_data;
  b jsonb := new.app_data;
  fields text[] := array[]::text[];
  notice uuid;
begin
  -- A draft's first publication, a test BKL and archived events are not change notices.
  if coalesce(a->>'type','regular') <> 'regular' or coalesce(b->>'type','regular') <> 'regular'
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
create trigger bkl_event_change_mail_capture
after update of app_data on public.bkl_event_state
for each row when (old.app_data is distinct from new.app_data)
execute function bkl_event_mail.capture_change();
alter table public.bkl_event_state disable trigger bkl_event_change_mail_capture;

-- Only the server role can execute either wrapper. Private security-definer
-- functions avoid exposing auth.users or granting mail-table access to the browser.
create function bkl_event_mail.claim_batch(p_event_id uuid,p_test_recipient text)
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
      where r.event_id=p_event_id and now()>=g.dispatch_from and now()<g.expires_at
        and r.created_at>=g.capture_from and q.sent_at is null and q.claim is null and q.next_attempt_at<=now()
        and q.attempts<5 and r.created_at>now()-interval '1 day'
        and (q.last_error is null or q.last_error ~ '^smtp_retry_4[0-9]{2}$')
        and coalesce(e.app_data->>'type','regular')='regular'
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
create function bkl_event_mail.finish_batch(p_id uuid,p_claim uuid,p_provider_id text,p_error text)
returns boolean language sql security definer set search_path='' as $$
  with written as (
    update bkl_event_mail.recipients q
    set sent_at=case when p_provider_id is not null then now() else null end,
        provider_id=p_provider_id, last_error=case when p_provider_id is null
          then coalesce(left(p_error,200),'hold_missing_receipt') else null end,
        claim=null
    where q.id=p_id and q.claim=p_claim and q.sent_at is null
      returning 1
  ) select exists(select 1 from written);
$$;
revoke all on function bkl_event_mail.claim_batch(uuid,text) from public,anon,authenticated;
revoke all on function bkl_event_mail.finish_batch(uuid,uuid,text,text) from public,anon,authenticated;
grant usage on schema bkl_event_mail to service_role;
grant execute on function bkl_event_mail.claim_batch(uuid,text) to service_role;
grant execute on function bkl_event_mail.finish_batch(uuid,uuid,text,text) to service_role;

create function public.bkl_claim_event_change_mail(p_event_id uuid,p_test_recipient text default null)
returns table(id uuid,claim uuid,recipient text,event_name text,changes text[],event_id uuid)
language sql security invoker set search_path='' as $$
  select * from bkl_event_mail.claim_batch(p_event_id,p_test_recipient);
$$;
create function public.bkl_finish_event_change_mail(p_id uuid,p_claim uuid,p_provider_id text,p_error text)
returns boolean language sql security invoker set search_path='' as $$
  select bkl_event_mail.finish_batch(p_id,p_claim,p_provider_id,p_error);
$$;
revoke all on function public.bkl_claim_event_change_mail(uuid,text) from public,anon,authenticated;
revoke all on function public.bkl_finish_event_change_mail(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.bkl_claim_event_change_mail(uuid,text) to service_role;
grant execute on function public.bkl_finish_event_change_mail(uuid,uuid,text,text) to service_role;
commit;

