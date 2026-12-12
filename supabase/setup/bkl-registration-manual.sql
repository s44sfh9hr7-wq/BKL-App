-- A persisted Master hold survives automatic limits and edits from older app tabs.
create table if not exists bkl_registration_internal.event_hold (
  event_id uuid primary key references public.bkl_event_state(id) on delete cascade,
  held boolean not null default false,
  resume_status text not null check (resume_status in ('published','registration-open'))
);
revoke all on bkl_registration_internal.event_hold from public, anon, authenticated;

create or replace function bkl_registration_internal.protect_event_hold()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.app_data->>'status' in ('published','registration-open','registration-closed')
    and exists (select 1 from bkl_registration_internal.event_hold h where h.event_id=new.id and h.held)
  then
    new.app_data:=jsonb_set(new.app_data,'{status}','"registration-closed"'::jsonb);
  end if;
  return new;
end;
$$;
revoke all on function bkl_registration_internal.protect_event_hold() from public, anon, authenticated;
create trigger bkl_registration_manual_hold_guard before update of app_data on public.bkl_event_state
 for each row execute function bkl_registration_internal.protect_event_hold();

create or replace function public.bkl_master_set_registration_closed(p_event_id uuid,p_closed boolean)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_event jsonb;
  v_status text;
  v_resume text;
begin
  if auth.uid() is null or not coalesce(public.is_master(),false) then
    raise exception 'Nur Master-Admins dürfen die Anmeldung manuell steuern' using errcode='42501';
  end if;
  if p_closed is null then raise exception 'Anmeldesperre fehlt' using errcode='22023'; end if;
  select s.app_data into v_event from public.bkl_event_state s where s.id=p_event_id for update;
  v_status:=v_event->>'status';
  if v_event is null
    or coalesce(v_event->>'type','regular')<>'regular'
    or coalesce(v_status,'') not in ('published','registration-open','registration-closed')
  then
    raise exception 'Nur bei einem veröffentlichten regulären BKL möglich' using errcode='22023';
  end if;

  if p_closed then
    if v_status='registration-closed' then return v_status; end if;
    insert into bkl_registration_internal.event_hold(event_id,held,resume_status)
      values (p_event_id,true,v_status)
      on conflict (event_id) do update set held=true,resume_status=excluded.resume_status;
    v_status:='registration-closed';
  else
    if v_status<>'registration-closed' then return v_status; end if;
    update bkl_registration_internal.event_hold set held=false where event_id=p_event_id
      returning resume_status into v_resume;
    v_status:=coalesce(v_resume,'published');
  end if;
  update public.bkl_event_state s
  set app_data=jsonb_set(v_event,'{status}',to_jsonb(v_status)), updated_at=clock_timestamp()
  where s.id=p_event_id
  returning s.app_data->>'status' into v_status;
  return v_status;
end;
$$;
revoke all on function public.bkl_master_set_registration_closed(uuid,boolean) from public, anon, authenticated;
grant execute on function public.bkl_master_set_registration_closed(uuid,boolean) to authenticated;
