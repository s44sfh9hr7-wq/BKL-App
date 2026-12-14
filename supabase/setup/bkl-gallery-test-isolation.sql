begin;
-- Test events must never write objects into the existing public gallery bucket.
-- Existing event cleanup uses a separate helper/policy and is not changed.
create or replace function public.bkl_gallery_live_event(object_name text)
returns boolean language plpgsql security definer set search_path='' as $$
declare prefix text := split_part(object_name,'/',1);
begin
  if prefix !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  perform 1 from public.bkl_event_state
    where id=prefix::uuid and coalesce(app_data->>'type','regular')='regular'
    for share;
  return found;
end $$;

-- Existing released media for regular events remain available. No writes
-- for a test event may enter this public metadata path.
create policy bkl_gallery_no_test_insert
on public.bkl_gallery_media as restrictive for insert to authenticated
with check (public.bkl_gallery_live_event(event_id::text));
create policy bkl_gallery_no_test_update
on public.bkl_gallery_media as restrictive for update to authenticated
using (true)
with check (public.bkl_gallery_live_event(event_id::text));
commit;
