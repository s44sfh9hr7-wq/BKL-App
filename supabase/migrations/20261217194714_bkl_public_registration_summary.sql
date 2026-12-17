-- One snapshot for confirmed progress, bookable capacity, and both signup buttons.
-- This deliberately exposes only aggregates for an exact, public regular event.
create or replace function public.bkl_public_registration_summary(p_event_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  with event_data as materialized (
    select e.app_data, coalesce(r.teams_event_id,e.id) as team_event,
           case when e.app_data->>'teamLimit' ~ '^[1-9][0-9]{0,8}$'
                then (e.app_data->>'teamLimit')::integer end as team_limit
    from public.bkl_event_state e
    left join public.bkl_race_settings r on r.event_id=e.id
    where e.id=p_event_id
      and coalesce(e.app_data->>'type','regular')='regular'
      and e.app_data->>'status' in ('published','registration-open','registration-closed','running')
  ), snapshot as materialized (
    select e.*, bkl_registration_internal.effective_status(e.app_data,e.team_event,statement_timestamp()) as effective,
           exists(select 1 from public.events p where p.id=e.team_event) as mapped,
           case when e.team_limit is not null then bkl_registration_internal.capacity_used(e.team_event) end as reserved
    from event_data e
  )
  select jsonb_build_object(
    'status', case when s.mapped or s.effective='running' then s.effective else null end,
    'team_limit', s.team_limit,
    'confirmed', case when s.mapped then public.bkl_public_confirmed_team_count(p_event_id) end,
    'bookable', case when s.mapped and s.effective='registration-open'
                     and s.team_limit is not null and s.reserved < s.team_limit
                     then s.team_limit-s.reserved end,
    'at_capacity', case when s.mapped and s.effective='registration-closed'
                         and s.team_limit is not null and s.reserved>=s.team_limit
                       then bkl_registration_internal.effective_status(s.app_data-'teamLimit',s.team_event,statement_timestamp())='registration-open'
                       else false end
  ) from snapshot s
$$;
revoke all on function public.bkl_public_registration_summary(uuid) from public, anon, authenticated;
grant execute on function public.bkl_public_registration_summary(uuid) to anon, authenticated;
