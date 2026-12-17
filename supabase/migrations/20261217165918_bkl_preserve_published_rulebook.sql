begin;
create function bkl_registration_internal.preserve_published_rulebook()
returns trigger language plpgsql security invoker set search_path='' as $fn$
begin
  -- PostgREST table writes act as the browser role. The two dedicated, separately
  -- authorized rules/penalty RPCs execute their writes as the database owner.
  if current_user in ('authenticated','anon')
     and (old.app_data->'rulesDocument') is distinct from (new.app_data->'rulesDocument') then
    if old.app_data ? 'rulesDocument' then
      new.app_data := jsonb_set(coalesce(new.app_data,'{}'::jsonb),'{rulesDocument}',old.app_data->'rulesDocument');
    else
      new.app_data := new.app_data-'rulesDocument';
    end if;
  end if;
  return new;
end;
$fn$;
revoke all on function bkl_registration_internal.preserve_published_rulebook() from public,anon,authenticated;
create trigger bkl_00_preserve_published_rulebook
before update of app_data on public.bkl_event_state
for each row when (old.app_data is distinct from new.app_data)
execute function bkl_registration_internal.preserve_published_rulebook();
commit;
