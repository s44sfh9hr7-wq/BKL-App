-- Confirm the recorded finish without changing the race clock or publishing results.
create or replace function public.bkl_race_confirm_finish(
 p_event_id uuid,p_team_id uuid,p_recorded_finish timestamptz
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
 v_actor uuid := auth.uid();
 v_status text;
 v_link uuid;
 v_race public.team_race_times%rowtype;
 v_confirmed timestamptz;
begin
 if v_actor is null or not public.is_admin()
   or exists(select 1 from public.profiles where id=v_actor and account_locked is true) then
   raise exception 'Nur freigeschaltete Orga/Master';
 end if;
 select app_data->>'status' into v_status
 from public.bkl_event_state where id=p_event_id for share;
 if v_status is distinct from 'running' then raise exception 'Dieser BKL läuft nicht'; end if;

 select teams_event_id into v_link from public.bkl_race_settings
 where event_id=p_event_id for share;
 if v_link is null then raise exception 'Team-Veranstaltung nicht zugeordnet'; end if;
 if exists(select 1 from public.bkl_race_settings where teams_event_id=v_link and event_id<>p_event_id) then
   raise exception 'Team-Veranstaltung nicht eindeutig zugeordnet';
 end if;
 perform 1 from public.teams where id=p_team_id and event_id=v_link
   and status='participation_confirmed' and participation_confirmed_at is not null for share;
 if not found then raise exception 'Team ist diesem BKL nicht als bestätigt zugeordnet'; end if;

 select * into v_race from public.team_race_times where event_id=v_link and team_id=p_team_id for update;
 if not found or v_race.start_at is null or v_race.provisional_finish_at is null
   or v_race.provisional_finish_at<v_race.start_at
   or v_race.finish_source is null or v_race.finish_source not in ('qr','manual') then
   raise exception 'Keine gültige Zielzeit vorhanden';
 end if;
 if p_recorded_finish is distinct from v_race.provisional_finish_at then
   raise exception 'Zielzeit hat sich geändert. Bitte neu laden und erneut prüfen';
 end if;
 if v_race.finish_confirmed_at is not null then
   return jsonb_build_object('ok',true,'already_confirmed',true,
     'finish_at',v_race.provisional_finish_at,'confirmed_at',v_race.finish_confirmed_at);
 end if;
 v_confirmed:=clock_timestamp();
 update public.team_race_times set finish_confirmed_at=v_confirmed,finish_confirmed_by=v_actor
 where event_id=v_link and team_id=p_team_id;
 insert into public.bkl_race_audit(event_id,team_id,actor_id,action,detail)
 values(p_event_id,p_team_id,v_actor,'finish_confirmed',
        jsonb_build_object('finish_at',v_race.provisional_finish_at,'source',v_race.finish_source));
 return jsonb_build_object('ok',true,'already_confirmed',false,
   'finish_at',v_race.provisional_finish_at,'confirmed_at',v_confirmed);
end
$$;
revoke all on function public.bkl_race_confirm_finish(uuid,uuid,timestamptz) from public,anon,authenticated;
grant execute on function public.bkl_race_confirm_finish(uuid,uuid,timestamptz) to authenticated;

CREATE OR REPLACE FUNCTION public.bkl_race_admin_state(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_link uuid;
    v_mode text;
    v_status text;
    v_lifecycle text;
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Nur Orga/Master';
    END IF;
    SELECT app_data->>'status' INTO v_lifecycle FROM public.bkl_event_state WHERE id=p_event_id;
    v_status := public.bkl_race_auto_link(p_event_id);
    SELECT teams_event_id, start_mode
    INTO v_link, v_mode
    FROM public.bkl_race_settings
    WHERE event_id = p_event_id;
    RETURN jsonb_build_object(
        'linked_event_id', v_link,
        'link_status', v_status,
        'mode', COALESCE(v_mode, 'mass'),
        'race_running', COALESCE(v_lifecycle='running',false),
        'groups', (
            SELECT COALESCE(
                jsonb_agg(
                    jsonb_build_object(
                        'id', id,
                        'name', name,
                        'started_at', started_at
                    )
                    ORDER BY name
                ),
                '[]'::jsonb
            )
            FROM public.bkl_race_groups
            WHERE event_id = p_event_id
        ),
        'teams', (
            SELECT COALESCE(
                jsonb_agg(
                    jsonb_build_object(
                        'id', t.id,
                        'name', t.name,
                        'start_eligible', coalesce(t.status = 'participation_confirmed',false)
                                          AND t.participation_confirmed_at IS NOT NULL,
                        'group_id', a.group_id,
                        'started_at', rt.start_at,
                        'finished_at', rt.provisional_finish_at,
                        'confirmed_at', rt.finish_confirmed_at,
                        'finish_source', rt.finish_source,
                        'bonus_seconds', coalesce(rt.bonus_seconds,0),
                        'active_penalty_seconds', case when rt.provisional_finish_at is not null then
                          (select coalesce(sum(p.penalty_seconds),0) from public.team_penalties p
                           where p.event_id=v_link and p.team_id=t.id and p.removed_at is null)
                          else 0 end
                    )
                    ORDER BY t.name
                ),
                '[]'::jsonb
            )
            FROM public.teams t
            LEFT JOIN public.bkl_race_assignments a
                ON a.team_id = t.id
               AND a.event_id = p_event_id
            LEFT JOIN public.team_race_times rt
                ON rt.team_id = t.id
               AND rt.event_id = v_link
            WHERE t.event_id = v_link
        )
    );
END;
$function$;
