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

grant usage on schema bkl_mail_internal to service_role;
grant select,update on bkl_mail_internal.outbox to service_role;
grant select,insert on public.email_log to service_role;
grant select,update on public.participation_approvals to service_role;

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
commit;
