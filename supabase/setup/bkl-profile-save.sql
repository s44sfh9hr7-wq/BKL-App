-- Restore exactly the three editable self-profile fields without opening privileged columns.
alter policy profiles_update_own on public.profiles
to authenticated
using (id = (select auth.uid()) and not account_locked and (select bkl_account_internal.active_session()))
with check (
 id = (select auth.uid()) and not account_locked and (select bkl_account_internal.active_session())
 and length(btrim(first_name)) between 1 and 200
 and length(btrim(last_name)) between 1 and 200
 and length(btrim(alias)) between 2 and 200
);
grant update (first_name,last_name,alias) on public.profiles to authenticated;
