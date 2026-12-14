begin;
-- Keep existing publication and Master policies; require signed-in accounts in addition.
create policy bkl_result_events_account_required
on public.bkl_result_events as restrictive for select to anon, authenticated
using ((select auth.uid()) is not null and not coalesce((select auth.jwt()->>'is_anonymous')='true',false));
create policy bkl_result_rows_account_required
on public.bkl_result_rows as restrictive for select to anon, authenticated
using ((select auth.uid()) is not null and not coalesce((select auth.jwt()->>'is_anonymous')='true',false));
commit;
