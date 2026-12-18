begin;
CREATE OR REPLACE FUNCTION public.bkl_race_my_time(p_event_id uuid)
RETURNS TABLE(started_at timestamptz,finished_at timestamptz,server_now timestamptz)
LANGUAGE sql SECURITY DEFINER SET search_path=''
AS $$
 SELECT rt.start_at,rt.provisional_finish_at,clock_timestamp()
 FROM public.bkl_event_state e
 JOIN public.bkl_race_settings s ON s.event_id=e.id
 JOIN public.team_members m ON m.event_id=s.teams_event_id AND m.user_id=auth.uid()
 JOIN public.teams t ON t.id=m.team_id AND t.event_id=m.event_id
 JOIN public.team_race_times rt ON rt.team_id=t.id AND rt.event_id=t.event_id
 WHERE e.id=p_event_id
   AND e.app_data->>'status' in ('running','completed')
   AND auth.uid() IS NOT NULL AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true'
   AND EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS NOT TRUE)
   AND m.status='active' AND m.removed_at IS NULL
   AND t.status='participation_confirmed' AND t.participation_confirmed_at IS NOT NULL
   AND rt.start_at IS NOT NULL
   AND (
     (coalesce(e.app_data->>'type','regular')='regular'
     AND NOT EXISTS (
       SELECT 1 FROM public.bkl_event_state other
       LEFT JOIN public.bkl_race_settings mapping ON mapping.event_id=other.id
       WHERE other.id<>e.id AND coalesce(mapping.teams_event_id,other.id)=s.teams_event_id
     ))
     OR (e.app_data->>'type'='test' AND public.is_admin()
         AND bkl_team_internal.rehearsal_link_ok(e.id,s.teams_event_id))
   )
 ORDER BY rt.start_at DESC,t.id
 LIMIT 1
$$;
REVOKE ALL ON FUNCTION public.bkl_race_my_time(uuid) FROM public,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_race_my_time(uuid) TO authenticated;

commit;
