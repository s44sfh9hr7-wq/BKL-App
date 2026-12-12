-- Install with the matching form after approved terms and event rules exist.
-- Existing attestations are not backfilled: the revision was never recorded.
begin;
create schema if not exists bkl_registration_internal;
revoke all on schema bkl_registration_internal from public, anon, authenticated;
create table if not exists bkl_registration_internal.attestations (
  event_id uuid not null references public.bkl_event_state(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  accepted_at timestamptz not null default clock_timestamp(),
  receipt_id uuid primary key default gen_random_uuid(),
  terms_path text not null,
  terms_version integer not null,
  rules_revision text not null,
  rules_shown jsonb not null,
  photo_opt_in boolean not null
);
revoke all on table bkl_registration_internal.attestations from public, anon, authenticated;

create or replace function bkl_registration_internal.documents(p_data jsonb,p_terms public.bkl_legal_documents)
returns jsonb language sql immutable set search_path = '' as $$
  select case when p_terms.storage_path is not null
    and jsonb_typeof(p_data->'rulesDocument'->'rules')='array'
    and exists (select 1 from jsonb_array_elements_text(
      case when jsonb_typeof(p_data->'rulesDocument'->'rules')='array'
        then p_data->'rulesDocument'->'rules' else '[]'::jsonb end
    ) as t(rule) where length(btrim(rule))>0)
  then jsonb_build_object(
    'event_name',p_data->>'name',
    'terms_title',p_terms.title,'terms_path',p_terms.storage_path,'terms_version',p_terms.version,
    'rules_version',p_data->'rulesDocument'->>'version',
    'rules',p_data->'rulesDocument'->'rules',
    'rules_revision',encode(sha256(convert_to(jsonb_build_object(
       'rules',p_data->'rulesDocument'->'rules','version',p_data->'rulesDocument'->>'version'
    )::text,'UTF8')),'hex')
  ) end;
$$;
revoke all on function bkl_registration_internal.documents(jsonb,public.bkl_legal_documents) from public, anon, authenticated;

create or replace function public.bkl_registration_documents(p_event_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select bkl_registration_internal.documents(e.app_data,t)
  from public.bkl_event_state e cross join public.bkl_legal_documents t
  where e.id=p_event_id and t.document_type='terms' and auth.uid() is not null
    and e.app_data->>'status' in ('published','registration-open')
    and coalesce(e.app_data->>'type','regular')<>'test';
$$;
revoke all on function public.bkl_registration_documents(uuid) from public, anon, authenticated;
grant execute on function public.bkl_registration_documents(uuid) to authenticated;

create or replace function public.bkl_participant_register_versioned(
  p_event_id uuid,p_terms_path text,p_terms_version integer,p_rules_revision text,p_terms boolean,p_rules boolean,
  p_risks boolean,p_accuracy boolean,p_photo boolean default false
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_data jsonb;
  v_terms public.bkl_legal_documents;
  v_docs jsonb;
  v_result jsonb;
begin
  if auth.uid() is null then raise exception 'Bitte zuerst anmelden'; end if;
  select app_data into v_data from public.bkl_event_state where id=p_event_id for share;
  if v_data is null or coalesce(v_data->>'type','regular')='test' then
    raise exception 'Teilnahme für diese Veranstaltung nicht verfügbar';
  end if;
  select * into v_terms from public.bkl_legal_documents where document_type='terms' for share;
  v_docs:=bkl_registration_internal.documents(v_data,v_terms);
  if v_docs is null then raise exception 'Teilnahmebedingungen oder Regelwerk noch nicht veröffentlicht'; end if;
  if v_docs->>'terms_path' is distinct from p_terms_path
    or v_terms.version is distinct from p_terms_version
    or v_docs->>'rules_revision' is distinct from p_rules_revision then
    raise exception using errcode='P0001',message='BKL_REGISTRATION_DOCUMENTS_CHANGED';
  end if;
  v_result:=public.bkl_participant_register(p_event_id,p_terms,p_rules,p_risks,p_accuracy,p_photo);
  insert into bkl_registration_internal.attestations(event_id,user_id,terms_path,terms_version,rules_revision,rules_shown,photo_opt_in)
    values(p_event_id,auth.uid(),v_terms.storage_path,v_terms.version,p_rules_revision,v_docs->'rules',coalesce(p_photo,false));
  return v_result;
end;
$$;
revoke all on function public.bkl_participant_register_versioned(uuid,text,integer,text,boolean,boolean,boolean,boolean,boolean)
  from public, anon, authenticated;
grant execute on function public.bkl_participant_register_versioned(uuid,text,integer,text,boolean,boolean,boolean,boolean,boolean)
  to authenticated;
revoke all on function public.bkl_participant_register(uuid,boolean,boolean,boolean,boolean,boolean) from public, anon, authenticated;

-- Attestations can only be recorded via the checked RPC, not by altering the old flags.
alter table public.bkl_participant_consents enable row level security;
revoke insert, update, delete, truncate on public.bkl_participant_consents from public, anon, authenticated;
commit;
