ALTER TABLE public.master_actions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.master_actions FROM PUBLIC, anon, authenticated;

-- The first Master is bootstrapped separately. Routine removal can never leave fewer than two.
CREATE OR REPLACE FUNCTION public.bkl_master_succession(p_action text, p_target uuid DEFAULT NULL, p_request uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
 v_actor uuid:=auth.uid();
 v_actor_role uuid;
 v_target_role uuid;
 v_request public.master_actions%ROWTYPE;
 v_now timestamptz;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true'
 THEN RAISE EXCEPTION 'Master-Anmeldung erforderlich'; END IF;
 IF p_action IS DISTINCT FROM 'list' THEN
   PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bkl-master-succession',0));
 END IF;
 SELECT a.id INTO v_actor_role FROM public.admin_memberships a JOIN public.profiles p ON p.id=a.user_id
 JOIN auth.users u ON u.id=a.user_id
 WHERE a.user_id=v_actor AND a.admin_role='master' AND a.status='active'
 AND p.account_locked IS NOT TRUE AND u.email_confirmed_at IS NOT NULL;
 IF v_actor_role IS NULL THEN RAISE EXCEPTION 'Nur aktive Master-Admins'; END IF;
 IF p_action='list' THEN
   RETURN coalesce((
     SELECT jsonb_agg(jsonb_build_object('id',r.id,'target',r.target_user_id,'requested_by',r.requested_by)
       ORDER BY r.requested_at DESC)
     FROM public.master_actions r JOIN public.admin_memberships a
       ON a.user_id=r.requested_by AND a.id::text=r.payload->>'requester_membership'
       AND a.admin_role='master' AND a.status='active'
     JOIN public.admin_memberships t ON t.user_id=r.target_user_id AND t.id::text=r.payload->>'target_membership'
       AND t.admin_role='master' AND t.status='active'
     WHERE r.action_type='remove_master' AND r.executed_at IS NULL AND r.cancelled_at IS NULL
       AND r.requested_at > clock_timestamp()-interval '7 days'
   ),'[]'::jsonb);
 END IF;
 v_now:=clock_timestamp();
 IF p_action='approve' THEN
   SELECT * INTO v_request FROM public.master_actions WHERE id=p_request AND action_type='remove_master' FOR UPDATE;
   IF NOT FOUND OR v_request.executed_at IS NOT NULL OR v_request.cancelled_at IS NOT NULL
      OR v_request.requested_at<=v_now-interval '7 days'
   THEN RAISE EXCEPTION 'Dieser Antrag ist nicht mehr offen'; END IF;
   p_target:=v_request.target_user_id;
   IF v_actor=v_request.requested_by THEN RAISE EXCEPTION 'Ein anderer Master muss bestätigen'; END IF;
 ELSIF p_action IS DISTINCT FROM 'request' THEN RAISE EXCEPTION 'Unbekannte Aktion';
 END IF;
 IF p_target IS NULL OR p_target=v_actor THEN RAISE EXCEPTION 'Betroffener Master darf nicht mitentscheiden'; END IF;
 SELECT a.id INTO v_target_role FROM public.admin_memberships a
   WHERE a.user_id=p_target AND a.admin_role='master' AND a.status='active' FOR UPDATE;
 IF v_target_role IS NULL THEN RAISE EXCEPTION 'Kein aktiver Ziel-Master'; END IF;
 IF (SELECT count(DISTINCT a.user_id) FROM public.admin_memberships a
     JOIN public.profiles p ON p.id=a.user_id JOIN auth.users u ON u.id=a.user_id
     WHERE a.admin_role='master' AND a.status='active' AND a.user_id<>p_target
     AND p.account_locked IS NOT TRUE AND u.email_confirmed_at IS NOT NULL)<2
 THEN RAISE EXCEPTION 'Erst einen weiteren Master ernennen. Zwei aktive Master müssen verbleiben.'; END IF;
 IF p_action='request' THEN
   SELECT * INTO v_request FROM public.master_actions
   WHERE action_type='remove_master' AND target_user_id=p_target AND executed_at IS NULL AND cancelled_at IS NULL
     AND requested_at>v_now-interval '7 days' AND payload->>'target_membership'=v_target_role::text
     AND EXISTS (SELECT 1 FROM public.admin_memberships a WHERE a.user_id=requested_by AND a.id::text=payload->>'requester_membership' AND a.admin_role='master' AND a.status='active')
   ORDER BY requested_at DESC LIMIT 1;
   IF FOUND THEN RETURN jsonb_build_object('ok',true,'request_id',v_request.id,'already_open',true); END IF;
   INSERT INTO public.master_actions(action_type,requested_by,target_user_id,payload)
   VALUES('remove_master',v_actor,p_target,jsonb_build_object('requester_membership',v_actor_role,'target_membership',v_target_role))
   RETURNING * INTO v_request;
   RETURN jsonb_build_object('ok',true,'request_id',v_request.id);
 END IF;
 IF v_request.requested_by=p_target OR v_request.payload->>'target_membership' IS DISTINCT FROM v_target_role::text
 OR NOT EXISTS (
   SELECT 1 FROM public.admin_memberships a JOIN public.profiles p ON p.id=a.user_id JOIN auth.users u ON u.id=a.user_id
   WHERE a.user_id=v_request.requested_by AND a.id::text=v_request.payload->>'requester_membership'
   AND a.admin_role='master' AND a.status='active' AND p.account_locked IS NOT TRUE AND u.email_confirmed_at IS NOT NULL
 ) THEN RAISE EXCEPTION 'Der ursprüngliche Master-Antrag ist nicht mehr gültig'; END IF;
 UPDATE public.master_actions SET confirmed_by=v_actor,confirmed_at=v_now WHERE id=v_request.id;
 UPDATE public.admin_memberships SET status='removed',ended_at=v_now,ended_by=v_actor,end_reason='Vier-Augen-Prinzip'
 WHERE id=v_target_role;
 UPDATE public.master_actions SET executed_at=v_now WHERE id=v_request.id;
 INSERT INTO public.bkl_security_audit(actor_id,target_user_id,action,details)
 VALUES(v_actor,p_target,'master_role_revoked',jsonb_build_object('requested_by',v_request.requested_by,'request_id',v_request.id));
 RETURN jsonb_build_object('ok',true);
END $$;
REVOKE ALL ON FUNCTION public.bkl_master_succession(text,uuid,uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.bkl_master_succession(text,uuid,uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.bkl_guard_master_membership()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
 IF OLD.admin_role='master' AND OLD.status='active' THEN
   IF TG_OP='UPDATE' AND NEW.user_id=OLD.user_id AND NEW.admin_role='master' AND NEW.status='active'
   THEN RETURN NEW; END IF;
   IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Zuerst die Master-Rechte im Vier-Augen-Verfahren entziehen'; END IF;
   IF NEW.user_id IS DISTINCT FROM OLD.user_id OR NEW.admin_role IS DISTINCT FROM OLD.admin_role
     OR NEW.status IS DISTINCT FROM 'removed' THEN RAISE EXCEPTION 'Master-Rechte dürfen nur im Vier-Augen-Verfahren entzogen werden'; END IF;
   IF NOT EXISTS (
     SELECT 1 FROM public.master_actions r WHERE r.target_user_id=OLD.user_id AND r.action_type='remove_master'
       AND r.target_user_id<>r.requested_by AND r.target_user_id<>r.confirmed_by AND r.requested_by<>r.confirmed_by
       AND r.payload->>'target_membership'=OLD.id::text AND r.confirmed_by=auth.uid()
       AND r.confirmed_at IS NOT NULL AND r.executed_at IS NULL AND r.cancelled_at IS NULL
   ) THEN RAISE EXCEPTION 'Master-Rechte dürfen nur im Vier-Augen-Verfahren entzogen werden'; END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.bkl_guard_master_membership() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER bkl_guard_active_master_membership BEFORE UPDATE OR DELETE ON public.admin_memberships
 FOR EACH ROW EXECUTE FUNCTION public.bkl_guard_master_membership();

CREATE OR REPLACE FUNCTION public.bkl_master_grant_role(p_user_id uuid,p_role text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_actor uuid:=auth.uid();
BEGIN
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bkl-master-succession',0));
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR NOT public.is_master()
  OR NOT EXISTS (SELECT 1 FROM public.profiles p JOIN auth.users u ON u.id=p.id WHERE p.id=v_actor AND p.account_locked IS NOT TRUE AND u.email_confirmed_at IS NOT NULL)
 THEN RAISE EXCEPTION 'Nur aktive Master-Admins'; END IF;
 IF p_role IS NULL OR p_role NOT IN ('orga','master') THEN RAISE EXCEPTION 'Unzulässige Rolle'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.profiles p JOIN auth.users u ON u.id=p.id WHERE p.id=p_user_id AND p.account_locked IS NOT TRUE AND u.email_confirmed_at IS NOT NULL)
 THEN RAISE EXCEPTION 'Ein aktives Konto mit bestätigter E-Mail ist erforderlich'; END IF;
 IF EXISTS (SELECT 1 FROM public.admin_memberships WHERE user_id=p_user_id AND admin_role='master' AND status='active') THEN RETURN; END IF;
 IF p_role='master' AND NOT EXISTS (SELECT 1 FROM public.admin_memberships WHERE user_id=p_user_id AND admin_role='orga' AND status='active')
 THEN RAISE EXCEPTION 'Zuerst zum Orga-Team ernennen'; END IF;
 IF EXISTS (SELECT 1 FROM public.admin_memberships WHERE user_id=p_user_id AND admin_role::text=p_role AND status='active') THEN RETURN; END IF;
 UPDATE public.admin_memberships SET status='active',appointed_by=v_actor,appointed_at=now(),accepted_at=now()
 WHERE user_id=p_user_id AND admin_role::text=p_role AND status='pending';
 IF NOT FOUND THEN
   INSERT INTO public.admin_memberships(user_id,admin_role,status,appointed_by,accepted_at)
   VALUES(p_user_id,p_role::public.admin_role,'active',v_actor,now());
 END IF;
 INSERT INTO public.bkl_security_audit(actor_id,target_user_id,action,details)
 VALUES(v_actor,p_user_id,'admin_role_granted',jsonb_build_object('role',p_role));
END $$;
REVOKE ALL ON FUNCTION public.bkl_master_grant_role(uuid,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.bkl_master_grant_role(uuid,text) TO authenticated;
