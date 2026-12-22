SET LOCAL lock_timeout='3s';
-- Replacement transaction, exact consent and dormant delivery. No test/real data are written.
-- Local draft; does not expose a public endpoint or change membership.
create schema bkl_replacement_internal;
revoke all on schema bkl_replacement_internal from public, anon, authenticated, service_role;
create function bkl_replacement_internal.eligibility(p_event uuid,p_team uuid,p_removed uuid,p_incoming uuid,p_actor uuid)
returns text language plpgsql stable security invoker set search_path='' as $$
declare
  data jsonb;
  linked uuid;
  is_test boolean;
  event_day date;
  min_age int;
  dob date;
begin
  if not exists (
    select 1 from public.admin_memberships a join public.profiles p on p.id=a.user_id
      join auth.users u on u.id=p.id
    where a.user_id=p_actor and a.status='active' and a.admin_role in ('orga','master')
      and p.account_locked is false and not coalesce(u.is_anonymous,false)
  ) then return 'actor_not_allowed'; end if;
  select e.app_data,coalesce(r.teams_event_id,e.id) into data,linked
    from public.bkl_event_state e left join public.bkl_race_settings r on r.event_id=e.id
    where e.id=p_event;
  if not found or coalesce(data->>'status','') not in ('published','registration-open','registration-closed','running') then
    return 'event_not_available';
  end if;
  is_test:=coalesce(data->>'type','regular')='test';
  if coalesce(data->>'type','regular') not in ('regular','test')
      or (is_test and not coalesce(bkl_team_internal.rehearsal_link_ok(p_event,linked),false))
      or (not is_test and exists(
        select 1 from public.bkl_event_state e left join public.bkl_race_settings s on e.id=s.event_id
         where coalesce(s.teams_event_id,e.id)=linked and e.id<>p_event
      )) then return 'event_not_available';
  end if;
  if not exists(select 1 from public.teams t where t.id=p_team and t.event_id=linked
      and t.status='participation_confirmed' and t.participation_confirmed_at is not null) then
    return 'team_not_confirmed';
  end if;
  if exists(select 1 from public.team_race_times rr
      where rr.team_id=p_team and rr.event_id=linked and rr.start_at is not null) then return 'team_already_started'; end if;
  if p_removed is null or p_incoming is null or p_removed=p_incoming then return 'invalid_members'; end if;
  if not exists(select 1 from public.team_members m
       where m.event_id=linked and m.team_id=p_team and m.user_id=p_removed and m.status='active' and m.removed_at is null)
    then return 'outgoing_not_active'; end if;
  -- Captain transition needs its own explicit policy; never copy a captain flag silently.
  if exists(select 1 from public.teams t where t.id=p_team and t.captain_id=p_removed)
     or exists(select 1 from public.team_members m where m.team_id=p_team and m.user_id=p_removed and m.is_captain)
    then return 'captain_transition_required'; end if;
  if exists(select 1 from public.team_members m where m.event_id=linked and m.user_id=p_incoming
      and m.removed_at is null and m.status in ('active','requested','invited'))
    then return 'incoming_already_assigned'; end if;
  select p.date_of_birth into dob from public.profiles p join auth.users u on u.id=p.id
    where p.id=p_incoming and p.account_locked is false and not coalesce(u.is_anonymous,false)
      and u.email_confirmed_at is not null and nullif(btrim(u.email),'') is not null
      and is_test = exists(select 1 from public.admin_memberships a where a.user_id=p.id
        and a.status='active' and a.admin_role in ('orga','master'));
  if not found or dob is null then return 'incoming_ineligible'; end if;
  begin
    event_day:=nullif(data->>'date','')::date;
    min_age:=coalesce(nullif(data->>'minAge','')::int,18);
  exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation or numeric_value_out_of_range then
    return 'event_not_available';
  end;
  if event_day is null or min_age not between 1 and 100 then return 'event_not_available'; end if;
  if extract(year from age(event_day,dob))<min_age then return 'incoming_ineligible'; end if;
  return 'eligible_for_offer';
end;
$$;
revoke all on function bkl_replacement_internal.eligibility(uuid,uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Local draft; no public RPC, membership writes, or mail.
create table bkl_replacement_internal.offers (
 id uuid primary key default gen_random_uuid(),
 source_event_id uuid not null references public.bkl_event_state(id) on delete cascade,
 team_id uuid not null references public.teams(id) on delete cascade,
 outgoing_id uuid not null references auth.users(id) on delete cascade,
 incoming_id uuid not null references auth.users(id) on delete cascade,
 requested_by uuid not null references auth.users(id) on delete cascade,
 reason text not null check(length(reason) between 1 and 300),
 materials jsonb not null,
 created_at timestamptz not null default statement_timestamp(),
 expires_at timestamptz not null,
 accepted_at timestamptz,
 status text not null default 'pending' check(status in ('pending','accepted','expired','completed')),
 check(outgoing_id<>incoming_id),
 check(expires_at>created_at)
);
create unique index bkl_replacement_offer_outgoing on bkl_replacement_internal.offers(source_event_id,team_id,outgoing_id)
 where status in ('pending','accepted');
create unique index bkl_replacement_offer_incoming on bkl_replacement_internal.offers(source_event_id,incoming_id)
 where status in ('pending','accepted');
alter table bkl_replacement_internal.offers enable row level security;
revoke all on bkl_replacement_internal.offers from public,anon,authenticated,service_role;

create function bkl_replacement_internal.current_materials(p_event uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('rules',e.app_data->'rulesDocument','terms_version',l.version,'terms_path',l.storage_path)
 from public.bkl_event_state e cross join public.bkl_legal_documents l
 where e.id=p_event and l.document_type='terms' and l.version>0
   and nullif(btrim(l.storage_path),'') is not null
   and jsonb_typeof(e.app_data->'rulesDocument')='object';
$$;
revoke all on function bkl_replacement_internal.current_materials(uuid) from public,anon,authenticated,service_role;

create function bkl_replacement_internal.create_offer(p_event uuid,p_team uuid,p_removed uuid,p_incoming uuid,p_reason text)
returns uuid language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid(); result_id uuid; current_doc jsonb; current_at timestamptz:=clock_timestamp();
begin
 if bkl_replacement_internal.eligibility(p_event,p_team,p_removed,p_incoming,actor)<>'eligible_for_offer'
    or nullif(btrim(p_reason),'') is null or length(btrim(p_reason))>300 then return null; end if;
 current_doc:=bkl_replacement_internal.current_materials(p_event);
 if current_doc is null then return null; end if;
 update bkl_replacement_internal.offers set status='expired'
 where source_event_id=p_event and (expires_at<=current_at or materials is distinct from current_doc) and status in ('pending','accepted')
   and (incoming_id=p_incoming or (team_id=p_team and outgoing_id=p_removed));
 insert into bkl_replacement_internal.offers(source_event_id,team_id,outgoing_id,incoming_id,requested_by,reason,materials,created_at,expires_at)
 values(p_event,p_team,p_removed,p_incoming,actor,btrim(p_reason),current_doc,current_at,current_at+interval '2 hours')
 on conflict do nothing returning id into result_id;
 if result_id is not null then return result_id; end if;
 select o.id into result_id from bkl_replacement_internal.offers o
 where o.source_event_id=p_event and o.team_id=p_team and o.outgoing_id=p_removed and o.incoming_id=p_incoming
   and o.materials=current_doc and o.status in ('pending','accepted') and o.expires_at>current_at;
 return result_id;
end;
$$;
revoke all on function bkl_replacement_internal.create_offer(uuid,uuid,uuid,uuid,text) from public,anon,authenticated,service_role;


-- Isolated prototype: no public endpoint or worker. Requires the approved consent candidate.
alter table bkl_replacement_internal.offers add column replacement_id uuid
 references public.participant_replacements(id) on delete set null;
create table bkl_replacement_internal.mail_intents (
 replacement_id uuid primary key references public.participant_replacements(id) on delete cascade,
 source_event_id uuid not null references public.bkl_event_state(id) on delete cascade,
 recipient_id uuid not null references auth.users(id) on delete cascade,
 recipient text not null,
 event_name text not null,
 team_name text not null,
 created_at timestamptz not null default now(),
 attempts integer not null default 0,
 next_attempt_at timestamptz not null default now(),
 claim uuid,
 sent_at timestamptz,
 provider_id text,
 last_error text
);
alter table bkl_replacement_internal.mail_intents enable row level security;
revoke all on bkl_replacement_internal.mail_intents from public,anon,authenticated,service_role;

create function bkl_replacement_internal.complete_offer(p_event uuid,p_offer uuid)
returns uuid language plpgsql security invoker set search_path='' as $f$
declare
 actor uuid:=auth.uid(); evt jsonb; linked uuid; offer bkl_replacement_internal.offers%rowtype;
 snapshot jsonb; own_consent public.bkl_participant_consents%rowtype; replacement uuid; team_name text;
begin
 -- Serialize with race start and team writes; fail closed on missing exact linkage.
 select app_data into evt from public.bkl_event_state where id=p_event for update;
 if not found or coalesce(evt->>'type','regular')<>'regular' or not exists(
   select 1 from public.admin_memberships a join public.profiles p on p.id=a.user_id
   join auth.users u on u.id=p.id where a.user_id=actor and a.status='active'
   and a.admin_role in ('orga','master') and p.account_locked is false
   and not coalesce(u.is_anonymous,false)
 ) then return null; end if;
 select teams_event_id into linked from public.bkl_race_settings
 where event_id=p_event for update;
 linked:=coalesce(linked,p_event);
 if exists(select 1 from public.bkl_event_state e left join public.bkl_race_settings s on s.event_id=e.id where e.id<>p_event and coalesce(s.teams_event_id,e.id)=linked) then return null; end if;
 select * into offer from bkl_replacement_internal.offers
 where id=p_offer and source_event_id=p_event for update;
 if not found then return null; end if;
 if offer.status='completed' then return offer.replacement_id; end if;
 if offer.status<>'accepted' or offer.accepted_at is null or offer.expires_at<=clock_timestamp()
 then return null; end if;
 select name into team_name from public.teams where id=offer.team_id and event_id=linked for update;
 if not found then return null; end if;
 -- Lock existing active role and profile rows before checking eligibility again.
 perform 1 from public.admin_memberships where user_id in (actor,offer.incoming_id)
 order by user_id for share;
 perform 1 from public.profiles where id in (actor,offer.incoming_id) order by id for share;
 perform 1 from auth.users where id in (actor,offer.incoming_id) order by id for share;
 if bkl_replacement_internal.eligibility(p_event,offer.team_id,offer.outgoing_id,offer.incoming_id,actor)
      is distinct from 'eligible_for_offer' then return null; end if;
 snapshot:=bkl_registration_internal.lock_regular_consent_snapshot(p_event);
 if bkl_replacement_internal.current_materials(p_event) is distinct from offer.materials
 then return null; end if;
 select * into own_consent from public.bkl_participant_consents
 where event_id=p_event and user_id=offer.incoming_id for share;
 if not found or bkl_registration_internal.consent_revision_verdict(p_event,false,
    own_consent.terms_accepted and own_consent.rules_accepted and own_consent.risks_accepted and own_consent.accuracy_confirmed,
    snapshot,own_consent.accepted_documents) is distinct from 'complete' then return null; end if;
 update public.team_members set status='removed',removed_at=clock_timestamp()
 where team_id=offer.team_id and event_id=linked and user_id=offer.outgoing_id
 and status='active' and removed_at is null and not is_captain;
 if not found then raise exception 'Teambesetzung hat sich geändert.'; end if;
 insert into public.team_members(team_id,event_id,user_id,status,is_captain,joined_at)
 values(offer.team_id,linked,offer.incoming_id,'active',false,clock_timestamp())
 on conflict(team_id,user_id) do update set status='active',removed_at=null,
 is_captain=false,joined_at=excluded.joined_at
 where team_members.status='removed' and team_members.event_id=excluded.event_id;
 if not found then raise exception 'Ersatzkonto konnte nicht zugeordnet werden.'; end if;
 insert into public.participant_replacements(event_id,team_id,removed_user_id,replacement_user_id,replaced_by,reason)
 values(linked,offer.team_id,offer.outgoing_id,offer.incoming_id,actor,offer.reason) returning id into replacement;
 insert into public.notifications(user_id,event_id,notification_type,title,message)
 values(offer.outgoing_id,linked,'participant_replacement','Teilnahme geändert',
 'Deine Teilnahme im Team „'||coalesce(team_name,'BKL')||'“ wurde von der Orga beendet.');
 insert into public.audit_log(category,action,actor_user_id,event_id,team_id,target_user_id,target_type,target_id,reason,old_values,new_values,metadata)
 values('participation','participant_replaced',actor,linked,offer.team_id,offer.incoming_id,'participant_replacement',replacement::text,offer.reason,
 jsonb_build_object('participant_id',offer.outgoing_id),jsonb_build_object('participant_id',offer.incoming_id),
 jsonb_build_object('source_event_id',p_event,'offer_id',p_offer));
 insert into bkl_replacement_internal.mail_intents(replacement_id,source_event_id,recipient_id,recipient,event_name,team_name)
 select replacement,p_event,offer.incoming_id,u.email,coalesce(nullif(evt->>'name',''),'Bierkistenlauf Polch'),team_name from auth.users u where u.id=offer.incoming_id and u.email_confirmed_at is not null and nullif(btrim(u.email),'') is not null;
 if not found then raise exception 'Bestätigte E-Mail des Ersatzkontos fehlt.'; end if;
 update bkl_replacement_internal.offers set status='completed',replacement_id=replacement where id=offer.id;
 return replacement;
end;
$f$;
revoke all on function bkl_replacement_internal.complete_offer(uuid,uuid) from public,anon,authenticated,service_role;


-- Add after consent release, eligibility.sql, offers.sql, receipt-history and complete_offer draft. 
-- Leave old legacy recipient-api.sql OUT of migration. 
CREATE OR REPLACE FUNCTION bkl_replacement_internal.current_materials(p_event uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=''
AS $f$
DECLARE d jsonb;
BEGIN
 d:=bkl_registration_internal.approved_consent_snapshot(p_event);
 IF bkl_registration_internal.consent_revision_verdict(p_event,false,true,d,d)='complete' THEN RETURN d-'event_name'; END IF;
 RETURN NULL;
END;
$f$;
-- Parent lock is acquired before create/accept/finalize to serialize with team/race writes.
CREATE FUNCTION public.bkl_orga_replacement(p_event uuid,p_team uuid,p_action text DEFAULT 'list',
 p_outgoing uuid DEFAULT NULL,p_email text DEFAULT NULL,p_reason text DEFAULT NULL,p_offer uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE actor uuid:=auth.uid(); linked uuid; t text; v_in uuid; v_offer uuid;
BEGIN
 IF actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR NOT EXISTS(
 SELECT 1 FROM public.admin_memberships a JOIN public.profiles p ON p.id=a.user_id JOIN auth.users u ON u.id=p.id
 WHERE u.is_anonymous IS NOT TRUE AND a.user_id=actor AND a.status='active' AND a.admin_role IN ('orga','master') AND p.account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Keine Berechtigung'; END IF;
 IF p_action NOT IN ('list','create','complete') THEN RAISE EXCEPTION 'Ungültige Aktion'; END IF;
 SELECT coalesce(s.teams_event_id,e.id),e.app_data->>'status' INTO linked,t FROM public.bkl_event_state e
 LEFT JOIN public.bkl_race_settings s ON s.event_id=e.id WHERE e.id=p_event AND coalesce(e.app_data->>'type','regular')='regular'
 FOR UPDATE OF e;
 IF linked IS NULL OR t NOT IN ('published','registration-open','registration-closed','running') OR EXISTS(
 SELECT 1 FROM public.bkl_event_state e LEFT JOIN public.bkl_race_settings s ON s.event_id=e.id
 WHERE e.id<>p_event AND coalesce(s.teams_event_id,e.id)=linked)
 OR NOT EXISTS(SELECT 1 FROM public.teams WHERE id=p_team AND event_id=linked)
 THEN RAISE EXCEPTION 'Kein eindeutig zugeordneter regulärer BKL'; END IF;
 IF p_action='create' THEN
   IF btrim(coalesce(p_email,''))='' THEN RAISE EXCEPTION 'E-Mail-Adresse des Ersatzkontos erforderlich'; END IF;
   SELECT (array_agg(id))[1] INTO v_in FROM auth.users WHERE lower(btrim(email))=lower(btrim(p_email)) AND email_confirmed_at IS NOT NULL AND is_anonymous IS NOT TRUE HAVING count(*)=1;
   IF v_in IS NULL OR bkl_replacement_internal.eligibility(p_event,p_team,p_outgoing,v_in,actor)<>'eligible_for_offer'
   THEN RAISE EXCEPTION 'Wechsel nicht möglich. Prüfe Konto, Alter, Teamstatus, Kapitän und Rennstart.'; END IF;
   PERFORM bkl_registration_internal.lock_regular_consent_snapshot(p_event);
   v_offer:=bkl_replacement_internal.create_offer(p_event,p_team,p_outgoing,v_in,p_reason);
   IF v_offer IS NULL THEN RAISE EXCEPTION 'Unterlagen fehlen oder eine offene Anfrage besteht bereits.'; END IF;
   RETURN jsonb_build_object('ok',true,'id',v_offer);
 ELSIF p_action='complete' THEN
   IF NOT EXISTS(SELECT 1 FROM bkl_replacement_internal.offers WHERE id=p_offer AND source_event_id=p_event AND team_id=p_team) THEN RAISE EXCEPTION 'Anfrage gehört nicht zu diesem Team'; END IF;
   v_offer:=bkl_replacement_internal.complete_offer(p_event,p_offer);
   IF v_offer IS NULL THEN RAISE EXCEPTION 'Wechsel noch nicht möglich. Prüfe Zustimmung, Unterlagen und Rennstart.'; END IF;
   RETURN jsonb_build_object('ok',true,'id',v_offer,'mail_status',coalesce((SELECT CASE WHEN m.sent_at IS NOT NULL THEN 'sent' WHEN m.last_error IS NOT NULL THEN 'error' ELSE 'queued' END FROM bkl_replacement_internal.mail_intents m WHERE m.replacement_id=v_offer),'unknown'));
 END IF;
 RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id',o.id,'outgoing',o.outgoing_id,'incoming_name',coalesce(nullif(p.alias,''),concat_ws(' ',p.first_name,p.last_name)),
 'status',CASE WHEN o.status IN ('pending','accepted') AND (o.expires_at<=clock_timestamp() OR o.materials IS DISTINCT FROM bkl_replacement_internal.current_materials(p_event)) THEN 'expired' ELSE o.status END,'expires_at',o.expires_at,'mail_status',CASE WHEN m.sent_at IS NOT NULL THEN 'sent' WHEN m.last_error IS NOT NULL THEN 'error' WHEN m.replacement_id IS NOT NULL THEN 'queued' ELSE NULL END) ORDER BY o.created_at DESC)
 FROM bkl_replacement_internal.offers o JOIN public.profiles p ON p.id=o.incoming_id LEFT JOIN bkl_replacement_internal.mail_intents m on m.replacement_id=o.replacement_id WHERE o.source_event_id=p_event AND o.team_id=p_team),'[]'::jsonb);
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_orga_replacement(uuid,uuid,text,uuid,text,text,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_orga_replacement(uuid,uuid,text,uuid,text,text,uuid) TO authenticated;

CREATE FUNCTION public.bkl_my_replacement_offer(p_event_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $f$
 SELECT jsonb_build_object('id',o.id,'event_id',o.source_event_id,'team_name',t.name,'status',o.status,'expires_at',o.expires_at,'documents',o.materials)
 FROM bkl_replacement_internal.offers o JOIN public.teams t ON t.id=o.team_id
 WHERE o.source_event_id=p_event_id AND o.incoming_id=auth.uid() AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true'
 AND o.status IN ('pending','accepted') AND o.expires_at>statement_timestamp() AND o.materials=bkl_replacement_internal.current_materials(p_event_id)
 AND bkl_replacement_internal.eligibility(p_event_id,o.team_id,o.outgoing_id,o.incoming_id,o.requested_by)='eligible_for_offer';
$f$;
REVOKE ALL ON FUNCTION public.bkl_my_replacement_offer(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_my_replacement_offer(uuid) TO authenticated;

CREATE FUNCTION public.bkl_accept_replacement_offer(p_event uuid,p_offer uuid,p_documents jsonb,
 p_terms boolean,p_rules boolean,p_privacy boolean,p_risks boolean,p_alcohol boolean,p_accuracy boolean,p_photo boolean DEFAULT false)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE actor uuid:=auth.uid(); o bkl_replacement_internal.offers%ROWTYPE; d jsonb;
BEGIN
 IF actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR
 NOT (p_terms IS TRUE AND p_rules IS TRUE AND p_privacy IS TRUE AND p_risks IS TRUE AND p_alcohol IS TRUE AND p_accuracy IS TRUE)
 THEN RETURN false; END IF;
 PERFORM 1 FROM public.bkl_event_state WHERE id=p_event AND coalesce(app_data->>'type','regular')='regular' FOR UPDATE;
 IF NOT FOUND THEN RETURN false; END IF;
 SELECT * INTO o FROM bkl_replacement_internal.offers WHERE id=p_offer AND source_event_id=p_event AND incoming_id=actor FOR UPDATE;
 IF NOT FOUND OR o.status NOT IN ('pending','accepted') OR o.expires_at<=clock_timestamp()
 OR bkl_replacement_internal.eligibility(p_event,o.team_id,o.outgoing_id,actor,o.requested_by)<>'eligible_for_offer' THEN RETURN false; END IF;
 d:=bkl_registration_internal.lock_regular_consent_snapshot(p_event);
 IF bkl_registration_internal.consent_revision_verdict(p_event,false,true,d,p_documents)<>'complete'
 OR o.materials IS DISTINCT FROM d-'event_name' THEN RETURN false; END IF;
 IF o.status='accepted' THEN
   RETURN EXISTS(SELECT 1 FROM public.bkl_participant_consents c WHERE c.event_id=p_event AND c.user_id=actor
    AND bkl_registration_internal.consent_revision_verdict(p_event,false,c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed,d,c.accepted_documents)='complete');
 END IF;
 INSERT INTO public.bkl_participant_consents(event_id,user_id,terms_accepted,rules_accepted,risks_accepted,accuracy_confirmed,photo_consent,accepted_at,accepted_documents)
 VALUES(p_event,actor,true,true,true,true,coalesce(p_photo,false),clock_timestamp(),d)
 ON CONFLICT(event_id,user_id) DO UPDATE SET terms_accepted=true,rules_accepted=true,risks_accepted=true,accuracy_confirmed=true,
 photo_consent=excluded.photo_consent,accepted_at=excluded.accepted_at,accepted_documents=excluded.accepted_documents;
 UPDATE bkl_replacement_internal.offers SET status='accepted',accepted_at=clock_timestamp() WHERE id=o.id;
 RETURN true;
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_accept_replacement_offer(uuid,uuid,jsonb,boolean,boolean,boolean,boolean,boolean,boolean,boolean) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_accept_replacement_offer(uuid,uuid,jsonb,boolean,boolean,boolean,boolean,boolean,boolean,boolean) TO authenticated;

CREATE FUNCTION public.bkl_my_replacement_notices()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $f$
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',n.id,'title',n.title,'message',n.message,'created_at',n.created_at) ORDER BY n.created_at DESC),'[]'::jsonb)
 FROM (SELECT * FROM public.notifications WHERE user_id=auth.uid() AND notification_type='participant_replacement'
 AND EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS NOT TRUE)
 AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true' ORDER BY created_at DESC LIMIT 50) n
$f$;
REVOKE ALL ON FUNCTION public.bkl_my_replacement_notices() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_my_replacement_notices() TO authenticated;



-- No release rows or scheduled sends are created by this migration.
-- Only service_role may claim/acknowledge a replacement mail. An unknown
-- delivery outcome is held and cannot create an automatic duplicate.
create table bkl_replacement_internal.dispatch_release (
 source_event_id uuid primary key references public.bkl_event_state(id) on delete cascade,
 eligible_from timestamptz not null,
 expires_at timestamptz not null,
 check(expires_at>eligible_from)
);
alter table bkl_replacement_internal.dispatch_release enable row level security;
revoke all on bkl_replacement_internal.dispatch_release from public,anon,authenticated,service_role;
grant usage on schema bkl_replacement_internal to service_role;
create function bkl_replacement_internal.claim_mail(p_event_id uuid)
returns table(id uuid,claim uuid,recipient text,event_name text,team_name text)
language sql security definer set search_path='' as $f$
with picked as (
 select m.replacement_id from bkl_replacement_internal.mail_intents m
 join bkl_replacement_internal.dispatch_release g on g.source_event_id=m.source_event_id
 join public.bkl_event_state e on e.id=m.source_event_id
 left join public.bkl_race_settings s on s.event_id=e.id
 join public.participant_replacements r on r.id=m.replacement_id and r.event_id=coalesce(s.teams_event_id,e.id) and r.replacement_user_id=m.recipient_id
 join public.teams t on t.id=r.team_id and t.event_id=r.event_id
 join auth.users u on u.id=m.recipient_id
 join public.profiles p on p.id=m.recipient_id
 where m.source_event_id=p_event_id
 and clock_timestamp()>=g.eligible_from and clock_timestamp()<g.expires_at
 and coalesce(e.app_data->>'type','regular')='regular'
 and e.app_data->>'status' in ('published','registration-open','registration-closed','running','completed')
 and m.created_at>=g.eligible_from and m.created_at>clock_timestamp()-interval '1 day'
 and m.sent_at is null and m.claim is null and m.next_attempt_at<=clock_timestamp() and m.attempts<5
 and (m.last_error is null or m.last_error like 'smtp\_retry\_%' escape '\')
 and t.participation_confirmed_at is not null and p.account_locked is false
 and not coalesce(u.is_anonymous,false) and u.email_confirmed_at is not null and u.email=m.recipient
 and not exists(select 1 from public.bkl_event_state other left join public.bkl_race_settings x on x.event_id=other.id where other.id<>e.id and coalesce(x.teams_event_id,other.id)=r.event_id)
 and exists(select 1 from public.team_members member where member.event_id=r.event_id and member.team_id=r.team_id and member.user_id=m.recipient_id and member.status='active' and member.removed_at is null)
 order by m.created_at,m.replacement_id limit 5 for update of m skip locked
)
update bkl_replacement_internal.mail_intents m set claim=gen_random_uuid(),attempts=m.attempts+1,next_attempt_at=clock_timestamp()+interval '10 minutes'
from picked x where x.replacement_id=m.replacement_id
returning m.replacement_id,m.claim,m.recipient,m.event_name,m.team_name;
$f$;
revoke all on function bkl_replacement_internal.claim_mail(uuid) from public,anon,authenticated,service_role;
grant execute on function bkl_replacement_internal.claim_mail(uuid) to service_role;
create function public.bkl_claim_replacement_mail(p_event_id uuid)
returns table(id uuid,claim uuid,recipient text,event_name text,team_name text)
language sql security invoker set search_path='' as $f$ select * from bkl_replacement_internal.claim_mail(p_event_id); $f$;
revoke all on function public.bkl_claim_replacement_mail(uuid) from public,anon,authenticated,service_role;
grant execute on function public.bkl_claim_replacement_mail(uuid) to service_role;
create function bkl_replacement_internal.finish_mail(p_id uuid,p_claim uuid,p_provider_id text,p_error text)
returns boolean language plpgsql security definer set search_path='' as $f$
declare item bkl_replacement_internal.mail_intents%rowtype; linked uuid;
begin
 if p_id is null or p_claim is null or (p_provider_id is not null and p_error is not null)
 or (p_provider_id is null and (p_error is null or p_error !~ '^(smtp_retry_4[0-9]{2}|hold_smtp_5[0-9]{2}|hold_smtp_result_unclear|hold_invalid_recipient)$'))
 or (p_provider_id is not null and p_provider_id !~ '^<bkl-replacement-[a-f0-9-]+@gmx\.de>$') then return false; end if;
 select * into item from bkl_replacement_internal.mail_intents m where m.replacement_id=p_id and m.claim=p_claim and m.sent_at is null for update;
 if not found then return false; end if;
 select event_id into linked from public.participant_replacements where id=p_id;
 if not found then return false; end if;
 if p_provider_id is not null then
  update bkl_replacement_internal.mail_intents m set sent_at=clock_timestamp(),provider_id=p_provider_id,claim=null,last_error=null where replacement_id=p_id;
  update public.participant_replacements set replacement_email_sent_at=clock_timestamp() where id=p_id;
  insert into public.email_log(user_id,event_id,notification_type,recipient_email,subject,delivery_status,provider_message_id,sent_at)
  values(item.recipient_id,linked,'participant_replacement',item.recipient,'Deine Teilnahme am BKL ist bestätigt','sent',p_provider_id,clock_timestamp());
 else
  update bkl_replacement_internal.mail_intents m set claim=null,last_error=p_error where replacement_id=p_id;
  if p_error not like 'smtp\_retry\_%' escape '\' then
   insert into public.email_log(user_id,event_id,notification_type,recipient_email,subject,delivery_status,failed_at,error_message)
   values(item.recipient_id,linked,'participant_replacement',item.recipient,'Deine Teilnahme am BKL ist bestätigt','failed',clock_timestamp(),p_error);
  end if;
 end if;
 return true;
end;
$f$;
revoke all on function bkl_replacement_internal.finish_mail(uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function bkl_replacement_internal.finish_mail(uuid,uuid,text,text) to service_role;
create function public.bkl_finish_replacement_mail(p_id uuid,p_claim uuid,p_provider_id text,p_error text)
returns boolean language sql security invoker set search_path='' as $f$ select bkl_replacement_internal.finish_mail(p_id,p_claim,p_provider_id,p_error); $f$;
revoke all on function public.bkl_finish_replacement_mail(uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.bkl_finish_replacement_mail(uuid,uuid,text,text) to service_role;
