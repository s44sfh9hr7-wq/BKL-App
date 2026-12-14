-- Prepared migration. Do not install in the Beta until the dispatch path is tested.
begin;
create schema if not exists bkl_event_mail;
revoke all on schema bkl_event_mail from public, anon, authenticated;
create table bkl_event_mail.revisions (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.bkl_event_state(id) on delete cascade,
  event_name text not null,
  changes text[] not null,
  created_at timestamptz not null default now()
);
create table bkl_event_mail.recipients (
  revision_id uuid not null references bkl_event_mail.revisions(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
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
  if cardinality(fields)=0 then return new; end if;
  insert into bkl_event_mail.revisions(event_id,event_name,changes) values
    (new.id,coalesce(nullif(btrim(b->>'name'),''),'Bierkistenlauf Polch'),fields)
    returning id into notice;
  -- Audience is all reachable confirmed BKL accounts, not the entrant list.
  -- Store account IDs only; the worker must resolve the current confirmed address at dispatch.
  insert into bkl_event_mail.recipients(revision_id,user_id)
    select notice,u.id from auth.users u join public.profiles p on p.id=u.id
    where u.email_confirmed_at is not null and nullif(btrim(u.email),'') is not null
      and not coalesce(u.is_anonymous,false);
  return new;
end;
$$;
revoke all on function bkl_event_mail.capture_change() from public, anon, authenticated;
create trigger bkl_event_change_mail_capture
after update of app_data on public.bkl_event_state
for each row when (old.app_data is distinct from new.app_data)
execute function bkl_event_mail.capture_change();
commit;
