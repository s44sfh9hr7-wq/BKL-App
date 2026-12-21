-- Local candidate. Read-only, narrow field projection; raw security payloads
-- and operator identities are not exposed to Orga. No changes to log writers.
CREATE OR REPLACE FUNCTION public.bkl_admin_audit_feed(
 p_since date DEFAULT NULL, p_until date DEFAULT NULL,
 p_category text DEFAULT NULL, p_action text DEFAULT NULL,
 p_event uuid DEFAULT NULL, p_team uuid DEFAULT NULL, p_actor uuid DEFAULT NULL,
 p_limit integer DEFAULT 100
) RETURNS TABLE(
 category text, action text, happened_at timestamptz, event_id uuid, team_id uuid, actor_id uuid
) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_user uuid:=auth.uid();
 v_master boolean;
BEGIN
 IF v_user IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true'
    OR NOT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=v_user AND p.account_locked IS NOT TRUE)
    OR NOT EXISTS(SELECT 1 FROM public.admin_memberships a WHERE a.user_id=v_user AND a.status='active'
                  AND a.admin_role IN ('orga','master'))
 THEN RAISE EXCEPTION 'Keine Berechtigung für das Änderungsprotokoll.' USING ERRCODE='42501'; END IF;
 v_master:=EXISTS(SELECT 1 FROM public.admin_memberships a WHERE a.user_id=v_user AND a.status='active' AND a.admin_role='master');
 IF p_since>p_until OR (p_category IS NOT NULL AND p_category NOT IN ('rennen','sicherheit')) THEN
   RAISE EXCEPTION 'Ungültiger Protokollfilter.' USING ERRCODE='22023';
 END IF;
 IF NOT v_master AND (p_actor IS NOT NULL OR p_category='sicherheit') THEN
   RAISE EXCEPTION 'Dieser Filter benötigt Master-Rechte.' USING ERRCODE='42501';
 END IF;
 RETURN QUERY
 WITH feed AS (
  SELECT 'rennen'::text cat,r.action act,r.created_at ts,r.event_id eid,r.team_id tid,
         CASE WHEN v_master THEN r.actor_id ELSE NULL::uuid END uid,r.id rank_id
  FROM public.bkl_race_audit r
  WHERE EXISTS (SELECT 1 FROM public.bkl_event_state e WHERE e.id=r.event_id)
  UNION ALL
  SELECT 'sicherheit',s.action,s.created_at,NULL::uuid,NULL::uuid,s.actor_id,s.id
  FROM public.bkl_security_audit s WHERE v_master
 )
 SELECT f.cat,f.act,f.ts,f.eid,f.tid,f.uid
 FROM feed f
 WHERE (p_since IS NULL OR f.ts>=(p_since::timestamp AT TIME ZONE 'Europe/Berlin')) AND (p_until IS NULL OR f.ts<(p_until::timestamp AT TIME ZONE 'Europe/Berlin'))
   AND (p_category IS NULL OR f.cat=p_category)
   AND (p_event IS NULL OR f.eid=p_event) AND (p_team IS NULL OR f.tid=p_team) AND (p_actor IS NULL OR f.uid=p_actor)
   AND (nullif(btrim(p_action),'') IS NULL OR position(lower(left(btrim(p_action),128)) in lower(f.act))>0)
 ORDER BY f.ts DESC NULLS LAST,f.cat,f.rank_id DESC
 LIMIT LEAST(200,GREATEST(1,coalesce(p_limit,100)));
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_admin_audit_feed(date,date,text,text,uuid,uuid,uuid,integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_admin_audit_feed(date,date,text,text,uuid,uuid,uuid,integer) TO authenticated;
