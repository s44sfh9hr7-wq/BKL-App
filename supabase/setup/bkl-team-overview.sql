-- Read-only team overview. No email addresses, real names, or individual consent answers.
begin;
create schema if not exists bkl_team_internal;
revoke all on schema bkl_team_internal from public, anon, authenticated;
grant usage on schema bkl_team_internal to authenticated;
create or replace function bkl_team_internal.own_overview(p_event_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  with viewer as (
    select p.id from public.profiles p
    where p.id = (select auth.uid()) and p.account_locked is not true
  ), event_scope as (
    select coalesce(s.teams_event_id,e.id) as team_event_id
    from public.bkl_event_state e
    left join public.bkl_race_settings s on s.event_id=e.id
    where e.id=p_event_id
      and e.app_data->>'status' in ('published','registration-open','registration-closed','running','completed','archived')
      and coalesce(e.app_data->>'type','regular') <> 'test'
  ), chosen as (
    select t.id,t.event_id,t.name,t.status,t.captain_id,m.status as membership_status,v.id as viewer_id
    from viewer v
    cross join event_scope e
    join public.team_members m on m.event_id=e.team_event_id and m.user_id=v.id
    join public.teams t on t.id=m.team_id and t.event_id=e.team_event_id
    where m.removed_at is null and m.status in ('active','invited','requested')
    order by (m.status='active') desc, m.created_at desc, m.id
    limit 1
  )
  select jsonb_build_object('ok',true,'team',(
    select jsonb_build_object(
      'id',c.id,'name',c.name,'status',c.status,'captain_id',
      case when c.captain_id=c.viewer_id then c.viewer_id else null end,
      'membership_status',c.membership_status,'members',coalesce((
        select jsonb_agg(jsonb_build_object(
          'alias',p.alias,'status',m.status,'captain',c.captain_id=m.user_id,'self',m.user_id=c.viewer_id,
          'ready',case when c.captain_id=c.viewer_id and m.status='active' then exists(
            select 1 from public.bkl_participant_consents a
            where a.event_id=p_event_id and a.user_id=m.user_id
              and a.terms_accepted and a.rules_accepted and a.risks_accepted and a.accuracy_confirmed
          ) else null end
        ) order by (c.captain_id=m.user_id) desc, lower(p.alias), m.id)
        from public.team_members m
        join public.profiles p on p.id=m.user_id
        where c.membership_status='active'
          and m.team_id=c.id and m.event_id=c.event_id and m.removed_at is null
          and (m.status='active' or (c.captain_id=c.viewer_id and m.status in ('invited','requested')))
      ),'[]'::jsonb)
    ) from chosen c
  ));
$$;
revoke all on function bkl_team_internal.own_overview(uuid) from public, anon, authenticated;
grant execute on function bkl_team_internal.own_overview(uuid) to authenticated;
create or replace function public.bkl_my_team_overview(p_event_id uuid)
returns jsonb language sql stable security invoker set search_path = '' as $$
  select bkl_team_internal.own_overview(p_event_id);
$$;
revoke all on function public.bkl_my_team_overview(uuid) from public, anon, authenticated;
grant execute on function public.bkl_my_team_overview(uuid) to authenticated;
commit;
