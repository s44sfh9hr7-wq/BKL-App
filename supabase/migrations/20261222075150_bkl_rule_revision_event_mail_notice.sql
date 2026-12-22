SET LOCAL lock_timeout='3s';
ALTER TABLE bkl_event_mail.revisions ADD COLUMN reaccept_rules boolean NOT NULL DEFAULT false;
DO $patch$ DECLARE v_src text; v_old text; v_new text; BEGIN
 v_src:=pg_get_functiondef('bkl_event_mail.capture_change()'::regprocedure);
 v_old:=$before$  insert into bkl_event_mail.revisions(event_id,event_name,changes) values
    (new.id,coalesce(nullif(btrim(b->>'name'),''),'Bierkistenlauf Polch'),fields)$before$;
 v_new:=$after$  insert into bkl_event_mail.revisions(event_id,event_name,changes,reaccept_rules) values
    (new.id,coalesce(nullif(btrim(b->>'name'),''),'Bierkistenlauf Polch'),fields,
     'rules'=ANY(fields) AND EXISTS(SELECT 1 FROM bkl_registration_internal.rule_change_history h
      WHERE h.event_id=new.id AND h.mode='renew'
      AND h.from_rule IS NOT DISTINCT FROM bkl_registration_internal.rule_snapshot(a->'rulesDocument')
      AND h.to_rule=bkl_registration_internal.rule_snapshot(b->'rulesDocument')))$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Patch-Anker: bkl_event_mail.capture_change'; END IF;
 v_src:=replace(v_src,v_old,v_new);
 v_old:=$before$  if bkl_event_mail.rules_content(a->'rulesDocument') is distinct from bkl_event_mail.rules_content(b->'rulesDocument')
  then fields := array_append(fields,'rules'); end if;$before$;
 v_new:=$after$  if bkl_event_mail.rules_content(a->'rulesDocument') is distinct from bkl_event_mail.rules_content(b->'rulesDocument')
   OR EXISTS(SELECT 1 FROM bkl_registration_internal.rule_change_history h
    WHERE h.event_id=new.id AND h.mode='renew'
    AND h.from_rule IS NOT DISTINCT FROM bkl_registration_internal.rule_snapshot(a->'rulesDocument')
    AND h.to_rule=bkl_registration_internal.rule_snapshot(b->'rulesDocument'))
  then fields := array_append(fields,'rules'); end if;$after$;
 IF (length(v_src)-length(replace(v_src,v_old,'')))<>length(v_old) THEN RAISE EXCEPTION 'Veränderter Regelinhalt-Anker: bkl_event_mail.capture_change'; END IF;
 EXECUTE replace(v_src,v_old,v_new);
END; $patch$;
-- Existing per-event release/claim/recipient checks remain authoritative. Add
-- only delivery context for the exact claimed recipient and revision.
CREATE FUNCTION public.bkl_claim_event_change_mail_v2(p_event_id uuid,p_test_recipient text)
RETURNS TABLE(id uuid,claim uuid,recipient text,event_name text,changes text[],event_id uuid,
              reaccept_rules boolean,active_participant boolean)
LANGUAGE sql SECURITY DEFINER SET search_path=''
AS $f$
 SELECT p.id,p.claim,p.recipient,p.event_name,p.changes,p.event_id,
    r.reaccept_rules AND eligible.active_participant
       AND bkl_registration_internal.consent_readiness_verdict(
           p.event_id,q.user_id,false,
           c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed,
           bkl_registration_internal.approved_consent_snapshot(p.event_id),c.accepted_documents) IS DISTINCT FROM 'complete',
    eligible.active_participant
 FROM bkl_event_mail.claim_batch(p_event_id,p_test_recipient) p
 JOIN bkl_event_mail.recipients q ON q.id=p.id
 JOIN bkl_event_mail.revisions r ON r.id=q.revision_id AND r.event_id=p.event_id
 JOIN public.bkl_event_state e ON e.id=p.event_id
 LEFT JOIN public.bkl_race_settings s ON s.event_id=e.id
 LEFT JOIN public.bkl_participant_consents c ON c.event_id=p.event_id AND c.user_id=q.user_id
 CROSS JOIN LATERAL (
    SELECT EXISTS(
      SELECT 1 FROM public.team_members m JOIN public.teams t ON t.id=m.team_id AND t.event_id=m.event_id
      WHERE m.event_id=coalesce(s.teams_event_id,e.id) AND m.user_id=q.user_id
      AND m.status='active' AND m.removed_at IS NULL
      AND t.status IN ('forming','submitted','payment_open','payment_confirmed','participation_confirmed','review_required')
      AND NOT EXISTS(SELECT 1 FROM public.admin_memberships a WHERE a.user_id=q.user_id AND a.status='active' AND a.admin_role IN ('orga','master'))
    ) AS active_participant
 ) eligible;
$f$;
REVOKE ALL ON FUNCTION public.bkl_claim_event_change_mail_v2(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.bkl_claim_event_change_mail_v2(uuid,text) TO service_role;
