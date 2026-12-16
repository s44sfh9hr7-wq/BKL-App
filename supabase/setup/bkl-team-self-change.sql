-- Scoped self-service for teams that have never been submitted or used.
create or replace function bkl_team_internal.self_change(p_event_id uuid,p_team_id uuid,p_action text)
returns jsonb language plpgsql security definer set search_path = ''
as $bkl$
declare
  actor uuid:=auth.uid();
  event_data jsonb;
  linked uuid;
  is_test boolean;
  team_row public.teams%rowtype;
begin
  if actor is null or coalesce(auth.jwt()->>'is_anonymous','false')='true'
    or not exists(select 1 from public.profiles p where p.id=actor and p.account_locked is not true)
  then raise exception 'Bitte melde dich mit einem aktiven BKL-Konto an.'; end if;
  if p_action is null or p_action not in ('leave','delete_draft') or p_team_id is null
  then raise exception 'Ungültige Teamaktion.'; end if;

  select e.app_data,coalesce(s.teams_event_id,e.id) into event_data,linked
  from public.bkl_event_state e left join public.bkl_race_settings s on s.event_id=e.id
  where e.id=p_event_id for share of e;
  if not found then raise exception 'Dieses Team ist für dein Konto nicht verfügbar.'; end if;
  is_test:=coalesce(event_data->>'type','regular')='test';
  if is_test is distinct from coalesce(public.is_admin(),false)
    or (is_test and not bkl_team_internal.rehearsal_link_ok(p_event_id,linked))
    or (not is_test and exists(select 1 from public.bkl_event_state x where x.id=linked and x.app_data->>'type'='test'))
  then raise exception 'Dieses Team ist für dein Konto nicht verfügbar.'; end if;
  if coalesce(event_data->>'status','draft') not in ('published','registration-open','registration-closed')
  then raise exception 'Nach Rennbeginn sind Änderungen nur über die Orga möglich.'; end if;

  -- Same per-user lock and team-row lock as normal membership actions.
  perform pg_advisory_xact_lock(hashtextextended(linked::text||':'||actor::text,0));
  select * into team_row from public.teams t where t.id=p_team_id and t.event_id=linked for update;
  if not found or not exists(
    select 1 from public.team_members m
    where m.team_id=p_team_id and m.event_id=linked and m.user_id=actor
      and m.status='active' and m.removed_at is null
  ) then raise exception 'Du bist kein aktives Mitglied dieses Teams.'; end if;

  if team_row.status<>'forming' or team_row.submitted_at is not null
    or team_row.payment_confirmed_at is not null or team_row.participation_confirmed_at is not null
    or exists(select 1 from public.payments x where x.team_id=p_team_id)
    or exists(select 1 from public.participation_approvals x where x.team_id=p_team_id)
    or exists(select 1 from public.team_race_times x where x.team_id=p_team_id)
    or exists(select 1 from public.bkl_race_assignments x where x.team_id=p_team_id)
    or exists(select 1 from public.bkl_result_rows x where x.source_team_id=p_team_id)
    or exists(select 1 from public.team_penalties x where x.team_id=p_team_id)
    or exists(select 1 from public.checkpoint_scans x where x.team_id=p_team_id)
    or exists(select 1 from public.bonus_attempts x where x.team_id=p_team_id)
    or exists(select 1 from public.finish_actions x where x.team_id=p_team_id)
    or exists(select 1 from public.participant_replacements x where x.team_id=p_team_id)
    or exists(select 1 from public.admin_notes x where x.team_id=p_team_id)
    or exists(select 1 from public.audit_log x where x.team_id=p_team_id)
    or exists(select 1 from bkl_mail_internal.outbox x where x.team_id=p_team_id)
  then raise exception 'Dieses Team wurde bereits eingereicht oder verwaltet. Bitte wende dich an die Orga.'; end if;

  if p_action='leave' then
    if team_row.captain_id=actor then
      raise exception 'Als Kapitän kannst du nicht einfach austreten. Ein Team ohne weitere aktive Mitglieder kannst du löschen.';
    end if;
    update public.team_members m set status='removed',removed_at=statement_timestamp(),is_captain=false
      where m.team_id=p_team_id and m.user_id=actor and m.event_id=linked and m.status='active' and m.removed_at is null;
    if not found then raise exception 'Die Mitgliedschaft hat sich bereits geändert.'; end if;
    insert into public.bkl_security_audit(actor_id,action,details)
      values(actor,'team_member_left',jsonb_build_object('event_id',p_event_id,'team_id',p_team_id));
    return jsonb_build_object('ok',true,'message','Du bist aus dem Team ausgetreten.');
  end if;

  if team_row.captain_id is distinct from actor then raise exception 'Nur der Teamkapitän darf sein eigenes Team löschen.'; end if;
  if exists(select 1 from public.team_members m where m.team_id=p_team_id and m.user_id<>actor
      and m.status='active' and m.removed_at is null)
  then raise exception 'Das Team hat weitere aktive Mitglieder. Bitte wende dich an die Orga.'; end if;

  delete from public.teams t where t.id=p_team_id and t.event_id=linked and t.captain_id=actor and t.status='forming';
  if not found then raise exception 'Das Team hat sich bereits geändert.'; end if;
  insert into public.bkl_security_audit(actor_id,action,details)
    values(actor,'team_draft_deleted_by_captain',jsonb_build_object('event_id',p_event_id,'team_id',p_team_id));
  return jsonb_build_object('ok',true,'message','Das nicht eingereichte Team wurde gelöscht.');
end;
$bkl$;
revoke all on function bkl_team_internal.self_change(uuid,uuid,text) from public, anon, authenticated;
grant execute on function bkl_team_internal.self_change(uuid,uuid,text) to authenticated;
create or replace function public.bkl_team_self_change(p_event_id uuid,p_team_id uuid,p_action text)
returns jsonb language sql security invoker set search_path = ''
as $bkl$
  select bkl_team_internal.self_change(p_event_id,p_team_id,p_action);
$bkl$;
revoke all on function public.bkl_team_self_change(uuid,uuid,text) from public, anon, authenticated;
grant execute on function public.bkl_team_self_change(uuid,uuid,text) to authenticated;