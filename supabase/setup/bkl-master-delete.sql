begin;

create schema bkl_delete_internal;
revoke all on schema bkl_delete_internal from public, anon, authenticated;
create table bkl_delete_internal.retired (
  event_id uuid primary key,
  label text,
  finished boolean not null default false
);
alter table bkl_delete_internal.retired enable row level security;

-- Keep the existing Master-only read policy. App roles cannot modify or
-- truncate the central audit, including through direct table access.
revoke insert, update, delete, truncate, references, trigger
  on public.bkl_security_audit from public, anon, authenticated;
grant select on public.bkl_security_audit to authenticated;

-- A completed deletion retains only the retired ID, so stale clients cannot recreate it.
create function bkl_delete_internal.prevent_restore() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from bkl_delete_internal.retired where event_id=new.id) then
    raise exception 'Dieser BKL wurde endgültig gelöscht.';
  end if;
  return new;
end $$;
create trigger bkl_prevent_retired_app_event before insert on public.bkl_event_state
  for each row execute function bkl_delete_internal.prevent_restore();
create trigger bkl_prevent_retired_team_event before insert on public.events
  for each row execute function bkl_delete_internal.prevent_restore();

create or replace function public.bkl_event_delete_protection() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_master() or not exists
    (select 1 from bkl_delete_internal.retired where event_id=old.id and not finished)
  then raise exception 'Bitte die Master-Löschfunktion verwenden.' using errcode='42501'; end if;
  return old;
end $$;

-- Existing standalone result publications may still have no source. New linked
-- result rows must reference a live event and cascade only for that exact ID.
alter table public.bkl_result_events add constraint bkl_result_source_delete_fk
  foreign key (source_event_id) references public.bkl_event_state(id) on delete cascade not valid;

create function public.bkl_gallery_live_event(object_name text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare prefix text := split_part(object_name,'/',1);
begin
  if prefix !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  perform 1 from public.bkl_event_state where id=prefix::uuid for key share;
  return found;
end $$;

create function public.bkl_gallery_retired_event(object_name text) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare prefix text := split_part(object_name,'/',1);
begin
  if not public.is_master() or prefix !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  return exists(select 1 from bkl_delete_internal.retired where event_id=prefix::uuid and not finished);
end $$;

create policy "bkl gallery live event required" on storage.objects as restrictive
  for insert to authenticated with check (
    case when bucket_id='bkl-gallery' then public.bkl_gallery_live_event(name) else true end
  );
create policy "bkl master cleanup read" on storage.objects for select to authenticated
  using (bucket_id='bkl-gallery' and public.bkl_gallery_retired_event(name));
create policy "bkl master cleanup delete" on storage.objects for delete to authenticated
  using (bucket_id='bkl-gallery' and public.bkl_gallery_retired_event(name));

-- Calling again resumes the same job. Never delete storage metadata through SQL.
-- The client deletes the exact paths through the Storage API, then rechecks.
create function public.bkl_master_delete_event(p_event_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  event_label text;
  current_job bkl_delete_internal.retired%rowtype;
  files jsonb;
  cmp record;
  mismatch boolean;
begin
  if auth.uid() is null or not public.is_master() or exists
    (select 1 from public.profiles where id=auth.uid() and account_locked is true)
  then raise exception 'Nur aktive Master-Admins dürfen einen BKL löschen.' using errcode='42501'; end if;
  if p_event_id is null then raise exception 'Kein BKL ausgewählt.'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bkl delete:' || p_event_id,0));
  select * into current_job from bkl_delete_internal.retired where event_id=p_event_id;

  if not found then
    select coalesce(nullif(app_data->>'name',''),'Unbenannter BKL') into event_label
      from public.bkl_event_state where id=p_event_id for update;
    if not found then raise exception 'Der ausgewählte BKL wurde nicht gefunden.'; end if;
    perform 1 from public.events where id=p_event_id for update;

    if exists(select 1 from public.bkl_race_settings
        where (event_id=p_event_id and teams_event_id is not null and teams_event_id<>p_event_id)
        or (event_id<>p_event_id and teams_event_id=p_event_id))
    then raise exception 'Es gibt eine Team-Verknüpfung zu einem anderen BKL. Nichts wurde gelöscht.'; end if;

    -- Lock referenced rows before checking for cross-event references that
    -- could otherwise cascade into a different edition.
    perform 1 from public.teams where event_id=p_event_id for update;
    perform 1 from public.checkpoints where event_id=p_event_id for update;
    perform 1 from public.bonus_stations where event_id=p_event_id for update;
    perform 1 from public.qr_tokens where event_id=p_event_id for update;
    perform 1 from public.bkl_qr_tokens where event_id=p_event_id for update;
    perform 1 from public.penalty_catalog where event_id=p_event_id for update;
    for cmp in select * from (values
      ('admin_notes','team_id','teams','id'),('audit_log','team_id','teams','id'),
      ('bkl_race_assignments','team_id','teams','id'),
      ('bonus_attempts','team_id','teams','id'),('checkpoint_scans','team_id','teams','id'),
      ('finish_actions','team_id','teams','id'),('participant_replacements','team_id','teams','id'),
      ('participation_approvals','team_id','teams','id'),('payments','team_id','teams','id'),
      ('team_members','team_id','teams','id'),('team_penalties','team_id','teams','id'),
      ('team_race_times','team_id','teams','id'),('bkl_qr_scans','team_id','teams','id'),
      ('bonus_attempts','bonus_station_id','bonus_stations','id'),
      ('bonus_stations','prerequisite_checkpoint_id','checkpoints','id'),
      ('checkpoint_scans','checkpoint_id','checkpoints','id'),('qr_tokens','checkpoint_id','checkpoints','id'),
      ('checkpoint_scans','qr_token_id','qr_tokens','id'),
      ('bkl_qr_scans','token','bkl_qr_tokens','token'),
      ('team_penalties','catalog_penalty_id','penalty_catalog','id')
    ) as refs(child, ref, parent, target) loop
      execute format('select exists(select 1 from public.%I c join public.%I p on c.%I=p.%I where (p.event_id=$1) is distinct from (c.event_id=$1))',
        cmp.child,cmp.parent,cmp.ref,cmp.target) into mismatch using p_event_id;
      if mismatch then raise exception 'Es gibt Datenverknüpfungen zu einem anderen BKL. Nichts wurde gelöscht.'; end if;
    end loop;
    if exists(select 1 from public.bkl_result_rows r join public.bkl_result_events e on e.id=r.result_event_id
        join public.teams t on t.id=r.source_team_id
        where (t.event_id=p_event_id) is distinct from (e.source_event_id=p_event_id))
    then raise exception 'Eine Rangliste verweist auf ein Team eines anderen BKL. Nichts wurde gelöscht.'; end if;

    -- Do not infer ownership of shared or non-standard storage paths.
    if exists(select 1 from public.bkl_gallery_media where event_id=p_event_id
        and storage_path not like 'external:%' and split_part(storage_path,'/',1)<>p_event_id::text)
      or exists(select 1 from public.bkl_gallery_media where event_id<>p_event_id
        and split_part(storage_path,'/',1)=p_event_id::text)
      or exists(select 1 from public.gallery_media where event_id=p_event_id and storage_path is not null
        and storage_path not like 'external:%' and split_part(storage_path,'/',1)<>p_event_id::text)
      or exists(select 1 from public.gallery_media where event_id<>p_event_id
        and split_part(storage_path,'/',1)=p_event_id::text)
    then raise exception 'Galerie-Dateien sind nicht eindeutig diesem BKL zugeordnet. Nichts wurde gelöscht.'; end if;

    insert into bkl_delete_internal.retired(event_id,label) values(p_event_id,event_label);
    delete from public.bkl_qr_scans where event_id=p_event_id;
    delete from public.checkpoint_scans where event_id=p_event_id;
    delete from public.bonus_attempts where event_id=p_event_id;
    delete from public.bonus_stations where event_id=p_event_id;
    delete from public.team_penalties where event_id=p_event_id;
    delete from public.email_log where event_id=p_event_id;
    delete from public.audit_log where event_id=p_event_id;
    delete from public.bkl_event_state where id=p_event_id;
    if not found then raise exception 'Der ausgewählte BKL wurde nicht gelöscht.'; end if;
    delete from public.events where id=p_event_id;

    -- Record who committed the irreversible database deletion, even if file
    -- cleanup is still pending. A resumed cleanup never enters this block.
    insert into public.bkl_security_audit(actor_id,action,details)
      values(auth.uid(),'event_deleted',jsonb_build_object('event_id',p_event_id));

  end if;

  select coalesce(jsonb_agg(name),'[]'::jsonb) into files from (
    select name from storage.objects where bucket_id='bkl-gallery'
      and name like p_event_id::text || '/%' order by name limit 100
  ) as batch;
  if jsonb_array_length(files)=0 then
    update bkl_delete_internal.retired set finished=true, label=null
      where event_id=p_event_id and not finished;
  end if;
  return jsonb_build_object('done',jsonb_array_length(files)=0,'paths',files);
end $$;

create function public.bkl_master_pending_deletions() returns table (event_id uuid,label text)
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_master() or exists
    (select 1 from public.profiles where id=auth.uid() and account_locked is true)
  then raise exception 'Nur aktive Master-Admins dürfen ausstehende Löschungen sehen.' using errcode='42501'; end if;
  return query select r.event_id,r.label from bkl_delete_internal.retired r where not r.finished order by r.label;
end $$;

revoke all on function bkl_delete_internal.prevent_restore() from public, anon, authenticated;
revoke all on function public.bkl_event_delete_protection() from public, anon, authenticated;
revoke all on function public.bkl_gallery_live_event(text), public.bkl_gallery_retired_event(text),
  public.bkl_master_delete_event(uuid), public.bkl_master_pending_deletions() from public, anon, authenticated;
grant execute on function public.bkl_gallery_live_event(text), public.bkl_gallery_retired_event(text),
  public.bkl_master_delete_event(uuid), public.bkl_master_pending_deletions() to authenticated;
commit;
