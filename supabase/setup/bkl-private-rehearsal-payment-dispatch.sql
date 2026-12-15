begin;

create schema if not exists bkl_mail_internal;
revoke all on schema bkl_mail_internal from public, anon, authenticated;
grant usage on schema bkl_mail_internal to authenticated;
create table bkl_mail_internal.payment_requests (
  request_id uuid primary key,
  payment_id uuid not null references public.payments(id) on delete cascade
);
create table bkl_mail_internal.outbox (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  team_id uuid not null references public.teams(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  recipient text not null,
  rehearsal boolean not null default false,
  event_name text not null,
  team_name text not null,
  paid_amount numeric not null,
  created_at timestamptz not null default now(),
  first_attempt_at timestamptz,
  next_attempt_at timestamptz not null default now(),
  claim uuid,
  attempts integer not null default 0,
  sent_at timestamptz,
  provider_id text,
  last_error text,
  unique (team_id, user_id)
);
alter table bkl_mail_internal.payment_requests enable row level security;
alter table bkl_mail_internal.outbox enable row level security;
revoke all on all tables in schema bkl_mail_internal from public, anon, authenticated;

create function bkl_mail_internal.payment_admin(
  p_event_id uuid, p_team_id uuid, p_method text, p_amount numeric, p_request_id uuid
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_event jsonb; v_link uuid; v_fee numeric; v_mode text;
  v_rehearsal boolean;
  v_team public.teams%rowtype;
  v_count int; v_ready int; v_due numeric; v_paid numeric;
  v_total numeric; v_payment uuid; v_prior public.payments%rowtype;
begin
  if v_actor is null or coalesce(auth.jwt()->>'is_anonymous','false')='true' or not public.is_admin() or not exists (
    select 1 from public.profiles where id=v_actor and account_locked is not true
  ) then raise exception 'Orga-Berechtigung erforderlich' using errcode='42501'; end if;

  select s.app_data, coalesce(r.teams_event_id,s.id) into v_event,v_link
    from public.bkl_event_state s left join public.bkl_race_settings r on r.event_id=s.id
    where s.id=p_event_id for share of s;
  if not found or not exists(select 1 from public.events where id=v_link) then
    raise exception 'Veranstaltung oder Team-Zuordnung fehlt';
  end if;
  v_rehearsal := coalesce(v_event->>'type','regular')='test';
  if not v_rehearsal or not bkl_team_internal.rehearsal_link_ok(p_event_id,v_link) then
    raise exception 'Zahlung und Mailversand sind hier nur für den privaten Probelauf freigegeben';
  end if;
  if coalesce(v_event->>'fee','') !~ '^[0-9]{1,6}(\.[0-9]{1,2})?$'
     or coalesce(v_event->>'feeMode','') not in ('person','team') then
    raise exception 'Startgeld oder Abrechnungsart fehlt in den BKL-Einstellungen';
  end if;
  v_fee := (v_event->>'fee')::numeric; v_mode := v_event->>'feeMode';

  if p_team_id is not null then
    if coalesce(v_event->>'status','') not in ('published','registration-open','registration-closed','running') then
      raise exception 'Für diese Veranstaltung kann keine Zahlung verbucht werden';
    end if;
    if p_request_id is null or coalesce(p_method,'') not in ('cash','paypal')
       or p_amount is null or p_amount < 0 or p_amount > 999999 or p_amount <> round(p_amount,2) then
      raise exception 'Bitte eine Zahlungsart und einen gültigen Eurobetrag angeben';
    end if;
    select * into v_team from public.teams where id=p_team_id and event_id=v_link for update;
    if not found then raise exception 'Team nicht in dieser Veranstaltung'; end if;
    select p.* into v_prior from bkl_mail_internal.payment_requests k
      join public.payments p on p.id=k.payment_id where k.request_id=p_request_id;
    if found then
      if v_prior.team_id<>p_team_id or v_prior.event_id<>v_link
        or v_prior.payment_method::text<>p_method or v_prior.paid_amount<>p_amount then
        raise exception 'Buchungsschlüssel wurde bereits verwendet';
      end if;
    elsif v_team.status in ('submitted','payment_open') then
      select count(*), count(*) filter (where c.terms_accepted and c.rules_accepted and c.risks_accepted
          and c.accuracy_confirmed and u.email_confirmed_at is not null and nullif(u.email,'') is not null
          and p.id is not null and coalesce(p.account_locked,false)=false
          and exists(select 1 from public.admin_memberships a where a.user_id=m.user_id and a.admin_role in ('orga','master') and a.status='active'))
      into v_count,v_ready
      from public.team_members m
      left join public.bkl_participant_consents c on c.event_id=p_event_id and c.user_id=m.user_id
      left join auth.users u on u.id=m.user_id
      left join public.profiles p on p.id=m.user_id
      where m.team_id=p_team_id and m.event_id=v_link and m.status='active' and m.removed_at is null;
      if v_count not between 2 and 4 or v_count<>v_ready then
        raise exception 'Es fehlen gültige Teammitglieder, Pflichtbestätigungen oder bestätigte E-Mail-Adressen';
      end if;
      v_due := v_fee * case when v_mode='person' then v_count else 1 end;
      if p_amount=0 and v_due>0 then raise exception 'Bitte den eingegangenen Betrag eintragen'; end if;
      select coalesce(sum(paid_amount),0) into v_paid from public.payments
        where team_id=p_team_id and event_id=v_link and confirmed_at is not null;
      v_total := v_paid+p_amount;

      insert into public.payments(event_id,team_id,payment_method,expected_amount,paid_amount,confirmed_by,confirmed_at)
      values(v_link,p_team_id,p_method::public.payment_method,v_due,p_amount,v_actor,now()) returning id into v_payment;
      insert into bkl_mail_internal.payment_requests values(p_request_id,v_payment);
      if v_total >= v_due then
        update public.teams set status='participation_confirmed',payment_confirmed_at=now(),
          participation_confirmed_at=now(),updated_at=now() where id=p_team_id;
        insert into public.participation_approvals(event_id,team_id,approved_by,approved_at)
          values(v_link,p_team_id,v_actor,now());
        insert into bkl_mail_internal.outbox(event_id,team_id,user_id,recipient,rehearsal,event_name,team_name,paid_amount)
          select v_link,p_team_id,m.user_id,'test-inbox@example.invalid',true,
            coalesce(nullif(v_event->>'name',''),'Bierkistenlauf Polch'),v_team.name,v_total
          from public.team_members m join auth.users u on u.id=m.user_id
          where m.team_id=p_team_id and m.event_id=v_link and m.status='active' and m.removed_at is null;
        if not found then raise exception 'Keine Empfänger gefunden'; end if;
      else
        update public.teams set status='payment_open',updated_at=now() where id=p_team_id;
      end if;
    elsif v_team.status <> 'participation_confirmed' then
      raise exception 'Dieses Team ist nicht zur Zahlung freigegeben';
    end if;
  end if;

  return coalesce((
    select jsonb_agg(to_jsonb(d) order by d.name)
    from (
      select t.id,t.name,t.status,t.participation_confirmed_at,
        (select count(*) from public.team_members m where m.team_id=t.id and m.event_id=v_link
          and m.status='active' and m.removed_at is null) as members,
        coalesce((select p.expected_amount from public.payments p where p.team_id=t.id
          and p.event_id=v_link and t.status='participation_confirmed' order by p.created_at desc limit 1),
          v_fee * case when v_mode='team' then 1 else
            (select count(*) from public.team_members m where m.team_id=t.id and m.event_id=v_link
             and m.status='active' and m.removed_at is null) end) as expected,
        (select coalesce(sum(paid_amount),0) from public.payments p where p.team_id=t.id
          and p.event_id=v_link and p.confirmed_at is not null) as paid,
        (select count(*) from bkl_mail_internal.outbox o where o.team_id=t.id and o.sent_at is not null) as sent,
        (select count(*) from bkl_mail_internal.outbox o where o.team_id=t.id and o.sent_at is null) as pending,
        (select count(*) from bkl_mail_internal.outbox o where o.team_id=t.id
          and o.sent_at is null and o.last_error is not null) as mail_errors
      from public.teams t where t.event_id=v_link and t.status in
        ('submitted','payment_open','payment_confirmed','participation_confirmed','review_required')
        and (p_team_id is null or t.id=p_team_id)
    ) d
  ),'[]'::jsonb);
end
$$;
revoke all on function bkl_mail_internal.payment_admin(uuid,uuid,text,numeric,uuid) from public,anon,authenticated;
grant execute on function bkl_mail_internal.payment_admin(uuid,uuid,text,numeric,uuid) to authenticated;

create function public.bkl_payment_admin(
  p_event_id uuid, p_team_id uuid default null, p_method text default null,
  p_amount numeric default null, p_request_id uuid default null
) returns jsonb language sql security invoker set search_path='' as $$
  select bkl_mail_internal.payment_admin(p_event_id,p_team_id,p_method,p_amount,p_request_id);
$$;
revoke all on function public.bkl_payment_admin(uuid,uuid,text,numeric,uuid) from public,anon,authenticated;
grant execute on function public.bkl_payment_admin(uuid,uuid,text,numeric,uuid) to authenticated;

grant usage on schema bkl_mail_internal to service_role;
grant select,update on bkl_mail_internal.outbox to service_role;
grant select,insert on public.email_log to service_role;
grant select,update on public.participation_approvals to service_role;

create function public.bkl_claim_confirmation_mail(p_test_recipient text default null,
  p_rehearsal_event uuid default null, p_rehearsal_team uuid default null)
returns table(id uuid,claim uuid,recipient text,event_name text,team_name text,paid_amount numeric)
language sql security invoker set search_path='' as $$
  with picked as (
    select o.id from bkl_mail_internal.outbox o
      where o.sent_at is null and o.claim is null and o.next_attempt_at<=now()
        and o.rehearsal is true
        and p_test_recipient='test-inbox@example.invalid' and o.recipient=p_test_recipient
        and o.event_id=p_rehearsal_event and o.team_id=p_rehearsal_team
        and coalesce(o.last_error,'') not like 'hold_%'
        and (o.first_attempt_at is null or o.first_attempt_at>now()-interval '23 hours')
      order by o.created_at,o.id limit 10 for update skip locked
  )
  update bkl_mail_internal.outbox o set
    claim=gen_random_uuid(),attempts=o.attempts+1,
    first_attempt_at=coalesce(o.first_attempt_at,now()),next_attempt_at=now()+interval '10 minutes'
    from picked p where o.id=p.id
    returning o.id,o.claim,o.recipient,o.event_name,o.team_name,o.paid_amount;
$$;
revoke all on function public.bkl_claim_confirmation_mail(text,uuid,uuid) from public,anon,authenticated;
grant execute on function public.bkl_claim_confirmation_mail(text,uuid,uuid) to service_role;

create function public.bkl_finish_confirmation_mail(p_id uuid,p_claim uuid,p_provider_id text,p_error text)
returns boolean language plpgsql security invoker set search_path='' as $$
declare v_mail bkl_mail_internal.outbox%rowtype;
begin
  update bkl_mail_internal.outbox set
    sent_at=case when p_provider_id is not null then now() else null end,
    provider_id=p_provider_id, last_error=left(p_error,200),claim=null
    where id=p_id and claim=p_claim and sent_at is null returning * into v_mail;
  if not found then return false; end if;
  if p_provider_id is not null then
    insert into public.email_log(user_id,event_id,notification_type,recipient_email,subject,delivery_status,
       provider_message_id,sent_at)
    values(v_mail.user_id,v_mail.event_id,'participation_confirmed',v_mail.recipient,
       'Zahlung eingegangen: Euer BKL-Team ist bestätigt','sent',p_provider_id,now());
    -- Serialize concurrent completions so the final worker sees all prior deliveries.
    perform 1 from public.participation_approvals where team_id=v_mail.team_id
      and event_id=v_mail.event_id for update;
    update public.participation_approvals a set confirmation_email_sent_at=now()
      where a.team_id=v_mail.team_id and a.event_id=v_mail.event_id
        and not exists(select 1 from bkl_mail_internal.outbox o where o.team_id=v_mail.team_id and o.sent_at is null);
  end if;
  return true;
end
$$;
revoke all on function public.bkl_finish_confirmation_mail(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.bkl_finish_confirmation_mail(uuid,uuid,text,text) to service_role;
create function public.bkl_authorize_rehearsal_mail(p_event_id uuid,p_team_id uuid)
returns boolean language sql stable security definer set search_path='' as $rehearsal$
 select auth.uid() is not null AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true'
 AND public.is_admin()
 AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS NOT TRUE)
 AND bkl_team_internal.rehearsal_link_ok(p_event_id,p_event_id)
 AND EXISTS (SELECT 1 FROM public.bkl_event_state e WHERE e.id=p_event_id
   AND e.app_data->>'type'='test' AND e.app_data->>'status' in ('published','registration-open','registration-closed','running'))
 AND EXISTS (SELECT 1 FROM public.teams t WHERE t.id=p_team_id AND t.event_id=p_event_id
   AND t.status='participation_confirmed' AND t.participation_confirmed_at IS NOT NULL)
$rehearsal$;
revoke all on function public.bkl_authorize_rehearsal_mail(uuid,uuid) from public,anon,authenticated;
grant execute on function public.bkl_authorize_rehearsal_mail(uuid,uuid) to authenticated;
commit;
