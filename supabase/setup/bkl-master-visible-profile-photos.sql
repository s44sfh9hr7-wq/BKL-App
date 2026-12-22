-- Existing private avatars must remain private. Disclosure is explicitly opt-in.
alter table public.bkl_profile_photos
 add column master_visible boolean not null default false;

create function bkl_account_internal.master_profile_photos(p_ids uuid[])
returns table(profile_id uuid,jpeg_base64 text)
language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or public.is_master() is not true
  or bkl_account_internal.active_session() is not true
  or coalesce(auth.jwt()->>'is_anonymous','false')='true'
  or not exists(select 1 from public.profiles p where p.id=auth.uid() and p.account_locked is not true)
 then raise exception 'Master-Admin-Rechte erforderlich.' using errcode='42501';end if;
 if p_ids is null or cardinality(p_ids)>50 then raise exception 'Ungültige Kontenauswahl.';end if;
 return query select f.profile_id,f.jpeg_base64 from public.bkl_profile_photos f
  where f.master_visible is true and f.profile_id=any(p_ids);
end;$$;
revoke all on function bkl_account_internal.master_profile_photos(uuid[]) from public,anon,authenticated;
grant execute on function bkl_account_internal.master_profile_photos(uuid[]) to authenticated;

create function public.bkl_master_profile_photos(p_ids uuid[])
returns table(profile_id uuid,jpeg_base64 text)
language sql stable set search_path='' as $$
 select * from bkl_account_internal.master_profile_photos(p_ids);
$$;
revoke all on function public.bkl_master_profile_photos(uuid[]) from public,anon,authenticated;
grant execute on function public.bkl_master_profile_photos(uuid[]) to authenticated;
