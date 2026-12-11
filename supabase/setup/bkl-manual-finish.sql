-- Orga-Ausfallweg: gemessene Zielzeit nachtragen, niemals einen Zieleinlauf überschreiben.
create or replace function public.bkl_race_manual_finish(
  p_event_id uuid, p_team_id uuid, p_reason text, p_local_finish timestamp without time zone default null
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_link uuid;
  v_status text;
  v_now timestamptz;
  v_finish timestamptz;
  v_reason text := regexp_replace(coalesce(p_reason,''), '^[[:space:]]+|[[:space:]]+$', '', 'g');
begin
  if v_actor is null or not public.is_admin()
    or exists (select 1 from public.profiles where id=v_actor and account_locked is true) then
    raise exception 'Nur freigeschaltete Orga/Master';
  end if;
  if char_length(v_reason) not between 1 and 500 then
    raise exception 'Bitte eine Begründung mit 1 bis 500 Zeichen angeben';
  end if;

  select app_data->>'status' into v_status
    from public.bkl_event_state where id=p_event_id for share;
  if v_status is distinct from 'running' then raise exception 'Dieser BKL läuft nicht'; end if;

  select teams_event_id into v_link
    from public.bkl_race_settings where event_id=p_event_id for share;
  if v_link is null then raise exception 'Team-Veranstaltung nicht zugeordnet'; end if;
  perform 1 from public.teams
    where event_id=v_link and id=p_team_id and status='participation_confirmed' for share;
  if not found then raise exception 'Team ist diesem BKL nicht als bestätigt zugeordnet'; end if;

  v_now := clock_timestamp();
  v_finish := v_now;
  if p_local_finish is not null then
    if not isfinite(p_local_finish) then raise exception 'Ungültige Zielzeit'; end if;
    v_finish := p_local_finish at time zone 'Europe/Berlin';
    if (v_finish at time zone 'Europe/Berlin') <> p_local_finish
       or ((v_finish - interval '1 hour') at time zone 'Europe/Berlin') = p_local_finish
       or ((v_finish + interval '1 hour') at time zone 'Europe/Berlin') = p_local_finish then
      raise exception 'Zielzeit ist wegen der Zeitumstellung ungültig oder mehrdeutig';
    end if;
  end if;
  if v_finish > v_now then raise exception 'Die Zielzeit liegt in der Zukunft'; end if;

  update public.team_race_times
    set provisional_finish_at=v_finish, finish_source='manual',
        manual_finish_reason=v_reason, manual_finish_by=v_actor, updated_at=v_now
    where event_id=v_link and team_id=p_team_id and start_at <= v_finish
      and provisional_finish_at is null and finish_confirmed_at is null;
  if not found then
    raise exception 'Zielzeit liegt vor dem Start, Team nicht gestartet oder Zielzeit bereits vorhanden';
  end if;
  insert into public.bkl_race_audit(event_id,team_id,actor_id,action,detail)
    values(p_event_id,p_team_id,v_actor,'manual_finish',
           jsonb_build_object('finish_at',v_finish,'recorded_at',v_now,'reason',v_reason));
  return jsonb_build_object('ok',true,'finish_at',v_finish);
end;
$$;
revoke all on function public.bkl_race_manual_finish(uuid,uuid,text,timestamp without time zone) from public, anon, authenticated;
grant execute on function public.bkl_race_manual_finish(uuid,uuid,text,timestamp without time zone) to authenticated;
