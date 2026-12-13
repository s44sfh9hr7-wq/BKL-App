-- A successful first team start opens the race and the associated QR flow atomically.
-- Interpret the published planned start as Polch local time, not the browser time zone.
create or replace function public.bkl_race_start_window(p_data jsonb)
returns timestamptz language plpgsql stable set search_path='' as $$
declare
 local_start timestamp;
begin
 if nullif(p_data->>'date','') is null or nullif(p_data->>'startTime','') is null then
   return null;
 end if;
 local_start:=(p_data->>'date')::date + (p_data->>'startTime')::time;
 if not isfinite(local_start) then return null; end if;
 return (local_start at time zone 'Europe/Berlin')-interval '30 minutes';
exception when invalid_datetime_format or datetime_field_overflow then
 return null;
end
$$;
revoke all on function public.bkl_race_start_window(jsonb) from public,anon,authenticated;

create or replace function public.bkl_race_start_reason(p_data jsonb,p_now timestamptz)
returns text language plpgsql stable set search_path='' as $$
declare
 s text := p_data->>'status';
 opens_at timestamptz;
begin
 if s='running' then return null; end if;
 if s is null or s not in ('published','registration-open','registration-closed') then
   return 'Dieser BKL muss für den Rennstart veröffentlicht sein.';
 end if;
 opens_at:=public.bkl_race_start_window(p_data);
 if opens_at is null then return 'Bitte zuerst Datum und Startzeit festlegen.'; end if;
 if p_now<opens_at then return 'Der Rennstart ist frühestens 30 Minuten vor der geplanten Startzeit möglich.'; end if;
 return null;
end
$$;
revoke all on function public.bkl_race_start_reason(jsonb,timestamptz) from public,anon,authenticated;

CREATE OR REPLACE FUNCTION public.bkl_race_manage(p_event_id uuid, p_action text, p_mode text DEFAULT NULL::text, p_team_id uuid DEFAULT NULL::uuid, p_group_id uuid DEFAULT NULL::uuid, p_name text DEFAULT NULL::text, p_teams_event_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_mode text; v_link uuid; v_now timestamptz:=clock_timestamp(); v_changed integer:=0; v_id uuid; v_app jsonb; v_reason text;
begin
 if auth.uid() is null or not public.is_admin() then raise exception 'Nur Orga/Master'; end if;
 if p_action='start' then
   if exists(select 1 from public.profiles where id=auth.uid() and account_locked is true) then
     raise exception 'Nur freigeschaltete Orga/Master';
   end if;
   select app_data into v_app from public.bkl_event_state where id=p_event_id for update;
   if not found then raise exception 'BKL nicht vorhanden'; end if;
 end if;
 if not exists(select 1 from public.bkl_event_state where id=p_event_id) then raise exception 'BKL nicht vorhanden'; end if;
 insert into public.bkl_race_settings(event_id) values(p_event_id) on conflict do nothing;
 select start_mode,teams_event_id into v_mode,v_link from public.bkl_race_settings where event_id=p_event_id for update;
 if p_action='link' then
   if p_teams_event_id is null or not exists(select 1 from public.events where id=p_teams_event_id) then raise exception 'Team-Veranstaltung fehlt'; end if;
   if exists(select 1 from public.team_race_times rt join public.teams t on t.id=rt.team_id where t.event_id=v_link and rt.event_id=v_link) then raise exception 'Zuordnung nach Rennstart gesperrt'; end if;
   update public.bkl_race_settings set teams_event_id=p_teams_event_id,updated_at=v_now where event_id=p_event_id;
   delete from public.bkl_race_assignments where event_id=p_event_id;
   v_link:=p_teams_event_id;
 elsif p_action='mode' then
   if p_mode is null or p_mode not in ('mass','group','individual') then raise exception 'Startmodus ungueltig'; end if;
   if exists(select 1 from public.team_race_times where event_id=v_link) then raise exception 'Startmodus nach Rennbeginn gesperrt'; end if;
   update public.bkl_race_settings set start_mode=p_mode,updated_at=v_now where event_id=p_event_id;
   v_mode:=p_mode;
 elsif p_action='add_group' then
   if v_mode<>'group' or nullif(trim(p_name),'') is null then raise exception 'Gruppenmodus und Gruppenname erforderlich'; end if;
   insert into public.bkl_race_groups(event_id,name) values(p_event_id,trim(p_name));
 elsif p_action='sync' then
   null;
 elsif p_action='assign' then
   if v_mode<>'group' then raise exception 'Gruppenmodus erforderlich'; end if;
   if not exists(select 1 from public.bkl_race_groups where event_id=p_event_id and id=p_group_id and started_at is null) then raise exception 'Startgruppe fehlt oder gestartet'; end if;
   if not exists(select 1 from public.teams where id=p_team_id and event_id=v_link
       and status='participation_confirmed' and participation_confirmed_at is not null)
   then raise exception 'Team nicht für den Start bestätigt'; end if;
   if exists(select 1 from public.team_race_times where team_id=p_team_id and event_id=v_link) then raise exception 'Team bereits gestartet'; end if;
   insert into public.bkl_race_assignments(event_id,team_id,group_id) values(p_event_id,p_team_id,p_group_id)
   on conflict(event_id,team_id) do update set group_id=excluded.group_id;
 elsif p_action='distribute' then
   if v_mode<>'group' then raise exception 'Gruppenmodus erforderlich'; end if;
   if not exists(select 1 from public.bkl_race_groups where event_id=p_event_id and started_at is null) then raise exception 'Erst Gruppen anlegen'; end if;
   with ts as (select t.id,row_number() over(order by t.id) n from public.teams t
      where t.event_id=v_link and t.status='participation_confirmed' and t.participation_confirmed_at is not null and not exists(select 1 from public.team_race_times rt where rt.event_id=v_link and rt.team_id=t.id)),
   gs as (select g.id,row_number() over(order by g.name,g.id) n from public.bkl_race_groups g where g.event_id=p_event_id and g.started_at is null),
   ct as (select count(*) n from gs)
   insert into public.bkl_race_assignments(event_id,team_id,group_id)
   select p_event_id,ts.id,gs.id from ts cross join ct join gs on gs.n=1+((ts.n-1)%ct.n)
   on conflict(event_id,team_id) do update set group_id=excluded.group_id;
 elsif p_action='start' then
   v_now:=clock_timestamp();
   v_reason:=public.bkl_race_start_reason(v_app,v_now);
   if v_reason is not null then raise exception '%',v_reason; end if;
   if v_app->>'status' <> 'running' and v_link is distinct from p_event_id then
     raise exception 'Die alte Team-Zuordnung verhindert den Start. Bitte von Master prüfen lassen.';
   end if;
   if v_link is null then raise exception 'Zuerst Team-Veranstaltung zuordnen'; end if;
   if v_mode='group' then
      if not exists(select 1 from public.bkl_race_groups where id=p_group_id and event_id=p_event_id and started_at is null) then raise exception 'Gruppe fehlt oder bereits gestartet'; end if;
   elsif v_mode='individual' then
      if p_team_id is null then raise exception 'Team auswaehlen'; end if;
   end if;
   insert into public.team_race_times(event_id,team_id,start_at)
   select v_link,t.id,v_now from public.teams t
   left join public.bkl_race_assignments a on a.team_id=t.id and a.event_id=p_event_id
   where t.event_id=v_link
     and t.status='participation_confirmed' and t.participation_confirmed_at is not null
     and (v_mode='mass' or (v_mode='group' and a.group_id=p_group_id) or (v_mode='individual' and t.id=p_team_id))
     and not exists(select 1 from public.team_race_times rt where rt.event_id=v_link and rt.team_id=t.id);
   get diagnostics v_changed=row_count;
   if v_changed=0 then raise exception 'Keine startberechtigten, noch nicht gestarteten Teams'; end if;
   if v_app->>'status' <> 'running' then
     update public.bkl_event_state set
       app_data=app_data||jsonb_build_object('status','running','actualStart',v_now),
       updated_at=v_now where id=p_event_id;
   end if;
   if v_mode='group' then update public.bkl_race_groups set started_at=v_now where id=p_group_id and event_id=p_event_id; end if;
   insert into public.bkl_race_audit(event_id,actor_id,action,detail) values(p_event_id,auth.uid(),'start',jsonb_build_object('mode',v_mode,'count',v_changed,'group_id',p_group_id,'team_id',p_team_id));
 elsif p_action='finish' then
   if p_team_id is null then raise exception 'Team auswaehlen'; end if;
   update public.team_race_times set provisional_finish_at=v_now,finish_source='orga',manual_finish_by=auth.uid(),updated_at=v_now
   where event_id=v_link and team_id=p_team_id and provisional_finish_at is null and start_at<=v_now;
   if not found then raise exception 'Team nicht gestartet oder bereits im Ziel'; end if;
   insert into public.bkl_race_audit(event_id,team_id,actor_id,action) values(p_event_id,p_team_id,auth.uid(),'manual_finish');
 else raise exception 'Unbekannte Aktion'; end if;
 return jsonb_build_object('ok',true,'action',p_action,'at',v_now,'changed',v_changed);
end $function$;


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
    v_app jsonb;
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION 'Nur Orga/Master';
    END IF;
    SELECT app_data INTO v_app FROM public.bkl_event_state WHERE id=p_event_id;
    v_lifecycle:=v_app->>'status';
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
        'start_block_reason', public.bkl_race_start_reason(v_app,clock_timestamp()),
        'start_available_at', public.bkl_race_start_window(v_app),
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
