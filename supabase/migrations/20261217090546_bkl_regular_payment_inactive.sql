BEGIN;
-- PREPARED ONLY. No release rows are created, and no existing worker is changed.
-- Each regular event needs a separately approved release window.

-- Only a newly wired, server-side regular-payment path should populate this.
-- Existing and rehearsal rows have no regular source and can never be released.
ALTER TABLE bkl_mail_internal.outbox
 ADD COLUMN IF NOT EXISTS regular_source_event_id uuid
 REFERENCES public.bkl_event_state(id) ON DELETE CASCADE;
CREATE TABLE bkl_mail_internal.regular_dispatch_release (
 event_id uuid PRIMARY KEY REFERENCES public.bkl_event_state(id) ON DELETE CASCADE,
 eligible_from timestamptz NOT NULL,
 expires_at timestamptz NOT NULL,
 CHECK (expires_at > eligible_from)
);
ALTER TABLE bkl_mail_internal.regular_dispatch_release ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON bkl_mail_internal.regular_dispatch_release FROM PUBLIC, anon, authenticated, service_role;
CREATE FUNCTION bkl_mail_internal.claim_regular_confirmation_mail(p_event_id uuid)
RETURNS TABLE(id uuid, claim uuid, recipient text, event_name text, team_name text, paid_amount numeric)
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $body$
 WITH picked AS (
  SELECT o.id
    FROM bkl_mail_internal.regular_dispatch_release g
    JOIN public.bkl_event_state e ON e.id=g.event_id
    LEFT JOIN public.bkl_race_settings rs ON rs.event_id=e.id
    JOIN bkl_mail_internal.outbox o ON o.regular_source_event_id=e.id
       AND o.event_id=coalesce(rs.teams_event_id,e.id)
    JOIN public.teams t ON t.id=o.team_id AND t.event_id=o.event_id
    JOIN auth.users u ON u.id=o.user_id
    JOIN public.profiles p ON p.id=o.user_id
   WHERE g.event_id=p_event_id
     AND now() BETWEEN g.eligible_from AND g.expires_at
     AND e.app_data->>'type'='regular' AND e.app_data->>'status' IN ('published','registration-open','registration-closed','running')
     AND o.rehearsal IS FALSE AND o.created_at>=g.eligible_from
     AND o.sent_at IS NULL AND o.claim IS NULL AND o.next_attempt_at<=now() AND o.attempts<5
     AND (o.last_error IS NULL OR o.last_error LIKE 'smtp\_retry\_%' ESCAPE '\')
     AND o.created_at>now()-interval '1 day'
     AND t.status='participation_confirmed' AND t.participation_confirmed_at IS NOT NULL AND t.payment_confirmed_at IS NOT NULL
     AND p.account_locked IS FALSE AND NOT coalesce(u.is_anonymous,false)
     AND u.email_confirmed_at IS NOT NULL AND nullif(btrim(u.email),'') IS NOT NULL AND u.email=o.recipient
     AND EXISTS (SELECT 1 FROM public.team_members m WHERE m.user_id=o.user_id
         AND m.event_id=o.event_id AND m.team_id=o.team_id AND m.status='active' AND m.removed_at IS NULL)
   ORDER BY o.created_at,o.id LIMIT 5 FOR UPDATE OF o SKIP LOCKED
 )
 UPDATE bkl_mail_internal.outbox o
    SET claim=gen_random_uuid(), attempts=o.attempts+1,
        first_attempt_at=coalesce(o.first_attempt_at,now()), next_attempt_at=now()+interval '10 minutes'
   FROM picked x WHERE x.id=o.id
 RETURNING o.id,o.claim,o.recipient,o.event_name,o.team_name,o.paid_amount;
$body$;
REVOKE ALL ON FUNCTION bkl_mail_internal.claim_regular_confirmation_mail(uuid) FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA bkl_mail_internal TO service_role;
GRANT EXECUTE ON FUNCTION bkl_mail_internal.claim_regular_confirmation_mail(uuid) TO service_role;
CREATE FUNCTION public.bkl_claim_regular_confirmation_mail(p_event_id uuid)
RETURNS TABLE(id uuid, claim uuid, recipient text, event_name text, team_name text, paid_amount numeric)
LANGUAGE sql SECURITY INVOKER SET search_path = '' AS $body$
  SELECT * FROM bkl_mail_internal.claim_regular_confirmation_mail(p_event_id);
$body$;
REVOKE ALL ON FUNCTION public.bkl_claim_regular_confirmation_mail(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_claim_regular_confirmation_mail(uuid) TO service_role;


-- Draft only. Apply after the regular claim draft. No booking or dispatch windows created.

create table bkl_mail_internal.regular_booking_release (
 event_id uuid primary key references public.bkl_event_state(id) on delete cascade,
 enabled_from timestamptz not null,
 expires_at timestamptz not null check (expires_at>enabled_from)
);
alter table bkl_mail_internal.regular_booking_release enable row level security;
revoke all on bkl_mail_internal.regular_booking_release from public,anon,authenticated,service_role;

create function bkl_mail_internal.regular_payment_admin(
  p_event_id uuid, p_team_id uuid, p_method text, p_amount numeric, p_request_id uuid
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_event jsonb; v_link uuid; v_fee numeric; v_mode text;
  v_team public.teams%rowtype;
  v_count int; v_ready int; v_due numeric; v_paid numeric;
  v_total numeric; v_payment uuid; v_prior public.payments%rowtype;
begin
  if v_actor is null or not public.is_admin() or exists (
    select 1 from public.profiles where id=v_actor and account_locked is true
  ) then raise exception 'Orga-Berechtigung erforderlich' using errcode='42501'; end if;

  select s.app_data, coalesce(r.teams_event_id,s.id) into v_event,v_link
    from public.bkl_event_state s left join public.bkl_race_settings r on r.event_id=s.id
    where s.id=p_event_id for share of s;
  if not found or not exists(select 1 from public.events where id=v_link) then
    raise exception 'Veranstaltung oder Team-Zuordnung fehlt';
  end if;
  if v_event->>'type' is distinct from 'regular'
     or coalesce(v_event->>'historicalEntry','false') = 'true'
     or not exists(select 1 from bkl_mail_internal.regular_booking_release b
                   where b.event_id=p_event_id and now()>=b.enabled_from and now()<b.expires_at for share)
  then raise exception 'Reguläre Zahlungsbuchung ist für diesen BKL nicht freigegeben' using errcode='42501'; end if;
  if exists (
    select 1 from public.bkl_event_state other
    left join public.bkl_race_settings r on r.event_id=other.id
    where other.id<>p_event_id and coalesce(r.teams_event_id,other.id)=v_link
  ) then raise exception 'Keine eindeutige Team-Zuordnung für diesen BKL'; end if;
  if coalesce(v_event->>'fee','') !~ '^[0-9]{1,6}(\.[0-9]{1,2})?$'
     or coalesce(v_event->>'feeMode','') not in ('person','team') then
    raise exception 'Startgeld oder Abrechnungsart fehlt in den BKL-Einstellungen';
  end if;
  v_fee := (v_event->>'fee')::numeric; v_mode := v_event->>'feeMode';

  if p_team_id is not null then
    if coalesce(v_event->>'type','regular') <> 'regular'
       or coalesce(v_event->>'status','') not in ('published','registration-open','registration-closed','running') then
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
          and c.accuracy_confirmed and not coalesce(u.is_anonymous,false) and u.email_confirmed_at is not null and nullif(u.email,'') is not null
          and p.id is not null and coalesce(p.account_locked,false)=false)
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
      if v_paid>=v_due and v_due>0 then
        raise exception 'Vorhandene Zahlungen bitte prüfen: Das Startgeld ist bereits gedeckt';
      end if;
      v_total := v_paid+p_amount;

      insert into public.payments(event_id,team_id,payment_method,expected_amount,paid_amount,confirmed_by,confirmed_at)
      values(v_link,p_team_id,p_method::public.payment_method,v_due,p_amount,v_actor,now()) returning id into v_payment;
      insert into bkl_mail_internal.payment_requests values(p_request_id,v_payment);
      if v_total >= v_due then
        update public.teams set status='participation_confirmed',payment_confirmed_at=now(),
          participation_confirmed_at=now(),updated_at=now() where id=p_team_id;
        insert into public.participation_approvals(event_id,team_id,approved_by,approved_at)
          values(v_link,p_team_id,v_actor,now());
        insert into bkl_mail_internal.outbox(event_id,team_id,user_id,recipient,event_name,team_name,paid_amount,rehearsal,regular_source_event_id)
          select v_link,p_team_id,m.user_id,u.email,
            coalesce(nullif(v_event->>'name',''),'Bierkistenlauf Polch'),v_team.name,v_total,false,p_event_id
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
revoke all on function bkl_mail_internal.regular_payment_admin(uuid,uuid,text,numeric,uuid) from public,anon,authenticated;
grant execute on function bkl_mail_internal.regular_payment_admin(uuid,uuid,text,numeric,uuid) to authenticated;

create function public.bkl_regular_payment_admin(
  p_event_id uuid, p_team_id uuid default null, p_method text default null,
  p_amount numeric default null, p_request_id uuid default null
) returns jsonb language sql security invoker set search_path='' as $$
  select bkl_mail_internal.regular_payment_admin(p_event_id,p_team_id,p_method,p_amount,p_request_id);
$$;
revoke all on function public.bkl_regular_payment_admin(uuid,uuid,text,numeric,uuid) from public,anon,authenticated;
grant execute on function public.bkl_regular_payment_admin(uuid,uuid,text,numeric,uuid) to authenticated;



COMMIT;
