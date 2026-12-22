SET LOCAL lock_timeout='3s';
CREATE OR REPLACE FUNCTION bkl_mail_internal.regular_payment_admin(p_event_id uuid, p_team_id uuid, p_method text, p_amount numeric, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := auth.uid();
  v_event jsonb; v_link uuid; v_fee numeric; v_mode text;
  v_team public.teams%rowtype;
  v_documents jsonb; v_consented int;
  v_count int; v_ready int; v_due numeric; v_paid numeric;
  v_total numeric; v_payment uuid; v_prior public.payments%rowtype;
  v_request_receipt uuid; v_request_outcome text; v_booking_enabled boolean;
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
  then raise exception 'Reguläre Zahlungsverwaltung ist für diesen BKL nicht verfügbar' using errcode='42501'; end if;
  v_booking_enabled := exists(select 1 from bkl_mail_internal.regular_booking_release b
                   where b.event_id=p_event_id and now()>=b.enabled_from and now()<b.expires_at for share);
  IF p_team_id IS NOT NULL AND NOT v_booking_enabled THEN
    RAISE EXCEPTION 'Reguläre Zahlungsbuchung ist für diesen BKL nicht freigegeben' using errcode='42501';
  END IF;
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
        or v_prior.payment_method::text<>p_method or v_prior.paid_amount<>p_amount
        or v_prior.confirmed_by is distinct from v_actor then
        raise exception 'Buchungsschlüssel wurde bereits verwendet';
      end if;
      v_request_receipt:=p_request_id; v_request_outcome:='booked';
    elsif v_team.status in ('submitted','payment_open') then
      -- Same parent -> team -> document lock order as registration submission.
      -- Committed retries are handled above and do not revalidate or book twice.
      v_documents := bkl_registration_internal.lock_regular_consent_snapshot(p_event_id);
      if bkl_registration_internal.consent_revision_verdict(p_event_id,false,true,v_documents,v_documents)
          is distinct from 'complete' then
        raise exception 'Die Teilnahmeunterlagen für diesen BKL sind noch nicht vollständig.';
      end if;
      select count(*), count(*) filter (where v.verdict='complete'),
        count(*) filter (where v.verdict='complete'
          and not coalesce(u.is_anonymous,false) and u.email_confirmed_at is not null and nullif(u.email,'') is not null
          and p.id is not null and coalesce(p.account_locked,false)=false)
      into v_count,v_consented,v_ready
      from public.team_members m
      left join public.bkl_participant_consents c on c.event_id=p_event_id and c.user_id=m.user_id
      left join auth.users u on u.id=m.user_id
      left join public.profiles p on p.id=m.user_id
      cross join lateral (
        select bkl_registration_internal.consent_revision_verdict(p_event_id,false,
          c.terms_accepted and c.rules_accepted and c.risks_accepted and c.accuracy_confirmed,
          v_documents,c.accepted_documents) as verdict
      ) v
      where m.team_id=p_team_id and m.event_id=v_link and m.status='active' and m.removed_at is null;
      if v_count not between 2 and 4 then
        raise exception 'Ein Team benötigt zwei bis vier aktive Mitglieder';
      elsif v_count<>v_consented then
        raise exception 'Persönliche Pflichtbestätigungen fehlen oder sind nicht mehr aktuell.';
      elsif v_count<>v_ready then
        raise exception 'Es fehlen gültige Teammitglieder oder bestätigte E-Mail-Adressen';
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
      v_request_receipt:=p_request_id; v_request_outcome:='booked';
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
    else
      v_request_receipt:=p_request_id; v_request_outcome:='already_confirmed_no_booking';
    end if;
  end if;

  return coalesce((
    select jsonb_agg(to_jsonb(d) order by d.name)
    from (
      select t.id,t.name,t.status,t.participation_confirmed_at,v_booking_enabled as booking_enabled,
        case when p_team_id=t.id then v_request_receipt end as request_receipt,
        case when p_team_id=t.id then v_request_outcome end as request_outcome,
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
$function$;
