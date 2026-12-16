-- Account-only registration status. Reads only the authenticated person's records.
create or replace function bkl_team_internal.own_registration_status(p_event_id uuid)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $bkl$
declare
  viewer uuid := auth.uid();
  is_orga boolean;
  profile_locked boolean;
  birth date;
  event_data jsonb;
  linked uuid;
  is_test boolean;
  meeting_date date;
  min_age int;
  roster_status text;
  registration_state text;
  team_name text;
  personal_complete boolean := false;
  effective text;
begin
  if viewer is null or coalesce(auth.jwt()->>'is_anonymous','false')='true' then
    return jsonb_build_object('access','not_available');
  end if;
  select p.account_locked,p.date_of_birth into profile_locked,birth
  from public.profiles p where p.id=viewer;
  if not found then return jsonb_build_object('access','profile_missing'); end if;
  if profile_locked is true then return jsonb_build_object('access','disabled'); end if;

  select e.app_data,coalesce(s.teams_event_id,e.id) into event_data,linked
  from public.bkl_event_state e left join public.bkl_race_settings s on s.event_id=e.id
  where e.id=p_event_id
    and e.app_data->>'status' in ('published','registration-open','registration-closed','running','completed','archived');
  if not found then return jsonb_build_object('access','not_available'); end if;
  is_test := coalesce(event_data->>'type','regular')='test';
  is_orga := coalesce(public.is_admin(),false);
  -- Never confirm the existence of a private event to a regular account.
  if is_test and (not is_orga or not bkl_team_internal.rehearsal_link_ok(p_event_id,linked)) then
    return jsonb_build_object('access','not_available');
  end if;
  if not is_test and is_orga then return jsonb_build_object('access','role_ineligible'); end if;
  meeting_date := nullif(event_data->>'date','')::date;
  min_age := coalesce(nullif(event_data->>'minAge','')::int,18);
  if meeting_date is null or min_age not between 1 and 100 then
    return jsonb_build_object('access','not_available');
  end if;
  if birth is null then return jsonb_build_object('access','profile_missing'); end if;
  if extract(year from age(meeting_date,birth))<min_age then return jsonb_build_object('access','underage','min_age',min_age); end if;

  select case when m.removed_at is not null then 'removed' else m.status::text end,t.status::text,t.name
    into roster_status,registration_state,team_name
  from public.team_members m
  join public.teams t on t.id=m.team_id and t.event_id=m.event_id
  where m.user_id=viewer and m.event_id=linked
  order by case when m.removed_at is not null then 0 when m.status='active' then 2 when m.status in ('requested','invited') then 1 else 0 end desc,
    m.created_at desc,m.id
  limit 1;

  select exists(
    select 1 from public.bkl_participant_consents c
    where c.user_id=viewer and c.event_id=p_event_id
    and c.terms_accepted and c.rules_accepted and c.risks_accepted and c.accuracy_confirmed
  ) into personal_complete;

  effective := bkl_registration_internal.effective_status(event_data,linked,statement_timestamp());
  return jsonb_build_object(
    'access','ok','membership',roster_status,'team_status',registration_state,
    'team_name',case when roster_status in ('active','requested','invited') then team_name else null end,
    'consents_complete',personal_complete,'registration_open',effective='registration-open'
  );
end;
$bkl$;
revoke all on function bkl_team_internal.own_registration_status(uuid) from public, anon, authenticated;
grant execute on function bkl_team_internal.own_registration_status(uuid) to authenticated;

create or replace function public.bkl_my_registration_status(p_event_id uuid)
returns jsonb language sql stable security invoker
set search_path = ''
as $bkl$
  select bkl_team_internal.own_registration_status(p_event_id);
$bkl$;
revoke all on function public.bkl_my_registration_status(uuid) from public, anon, authenticated;
grant execute on function public.bkl_my_registration_status(uuid) to authenticated;
