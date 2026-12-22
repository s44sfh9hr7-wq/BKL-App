-- A small, private, replaceable avatar. Never expose it via profiles SELECT *.
-- Separate table avoids expanding all profile reads and automatically follows profile deletion.
create table public.bkl_profile_photos (
  profile_id uuid primary key references public.profiles(id) on delete cascade,
  jpeg_base64 text not null,
  constraint bkl_profile_photo_jpeg check (
    length(jpeg_base64) between 4 and 196608
    and (length(jpeg_base64) % 4) = 0
    and left(jpeg_base64,4) = '/9j/'
    and jpeg_base64 ~ '^[A-Za-z0-9+/]+={0,2}$'
    and substring(decode(jpeg_base64,'base64') from 1 for 3) = decode('ffd8ff','hex')
    and right(encode(decode(jpeg_base64,'base64'),'hex'),4) = 'ffd9'
  )
);
alter table public.bkl_profile_photos enable row level security;
revoke all on public.bkl_profile_photos from public, anon, authenticated;
grant select,insert,update,delete on public.bkl_profile_photos to authenticated;
create policy own_active_profile_photo on public.bkl_profile_photos
  for all to authenticated
  using (
    profile_id = (select auth.uid())
    and exists(select 1 from public.profiles p where p.id = bkl_profile_photos.profile_id and p.account_locked is false)
  )
  with check (
    profile_id = (select auth.uid())
    and exists(select 1 from public.profiles p where p.id = bkl_profile_photos.profile_id and p.account_locked is false)
  );
