SET LOCAL lock_timeout='3s';
-- Public participant view exposes only the virtual midpoint of the public
-- course section. Never expose a bonus station identifier, name, actual
-- location, QR token, answer or correct option.
CREATE OR REPLACE FUNCTION public.bkl_live_progress(p_event_id uuid)
RETURNS TABLE(team_id uuid,team_name text,last_kind text,last_ref_id text,last_label text,last_scan_at timestamptz,map_x numeric,map_y numeric)
LANGUAGE sql SECURITY DEFINER SET search_path=''
AS $f$
WITH link AS (
 SELECT coalesce(r.teams_event_id,e.id) AS team_event_id,bkl_event_security.public_map(e.app_data) AS m
 FROM public.bkl_event_state e LEFT JOIN public.bkl_race_settings r ON r.event_id=e.id
 WHERE e.id=p_event_id
   AND bkl_account_internal.active_session()
   AND auth.uid() IS NOT NULL AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true'
   AND EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS NOT TRUE)
   AND (
     (coalesce(e.app_data->>'type','regular')='regular'
      AND e.app_data->>'status' IN ('published','registration-open','registration-closed','running','completed','archived')
      AND NOT EXISTS (
        SELECT 1 FROM public.bkl_event_state p LEFT JOIN public.bkl_race_settings pr ON pr.event_id=p.id
        WHERE p.id<>e.id AND coalesce(pr.teams_event_id,p.id)=coalesce(r.teams_event_id,e.id)
      ))
     OR (e.app_data->>'type'='test' AND public.is_admin()
         AND bkl_team_internal.rehearsal_link_ok(e.id,coalesce(r.teams_event_id,e.id)))
   )
),
route AS (
 SELECT q.ref_id,q.kind,q.sequence_no,
   CASE WHEN q.kind='checkpoint' THEN p.pt ELSE l.m->'target' END AS point
 FROM link l
 JOIN public.bkl_qr_tokens q ON q.event_id=p_event_id AND q.active AND q.kind IN ('checkpoint','target')
 LEFT JOIN LATERAL (
  SELECT x AS pt FROM jsonb_array_elements(l.m->'checkpoints') x WHERE x->>'routeId'=q.ref_id LIMIT 1
 ) p ON q.kind='checkpoint'
), counts AS (
 SELECT count(*) FILTER(WHERE kind='checkpoint')::integer AS n FROM route
), candidates AS (
 SELECT s.team_id,s.kind,s.ref_id,s.scanned_at,q.label,q.map_x,q.map_y,
  CASE WHEN s.kind IN ('target','finish','ziel') THEN 9223372036854775807::bigint
       WHEN s.kind='checkpoint' THEN q.sequence_no::bigint*2 END AS progress
 FROM link l JOIN public.bkl_qr_scans s ON s.event_id=p_event_id AND s.accepted
 JOIN public.bkl_qr_tokens q ON q.event_id=s.event_id AND q.token=s.token AND q.kind=s.kind
   AND q.ref_id IS NOT DISTINCT FROM s.ref_id
 WHERE s.kind IN ('checkpoint','target','finish','ziel')
 UNION ALL
 SELECT s.team_id,'bonus'::text,NULL::text,s.scanned_at,'Bonusstation (virtuelle Position)'::text,
    ((ends.left_pt->>'x')::numeric+(ends.right_pt->>'x')::numeric)/2,
    ((ends.left_pt->>'y')::numeric+(ends.right_pt->>'y')::numeric)/2,
    b.segment_number::bigint*2-1
 FROM link l
 JOIN public.bkl_qr_scans s ON s.event_id=p_event_id AND s.accepted AND s.kind='bonus'
 JOIN public.bkl_qr_tokens q ON q.event_id=s.event_id AND q.token=s.token AND q.kind='bonus' AND q.ref_id=s.ref_id
 JOIN public.bonus_stations b ON b.event_id=p_event_id AND b.id::text=s.ref_id
 CROSS JOIN counts c
 LEFT JOIN route prev ON prev.kind='checkpoint' AND prev.sequence_no=b.segment_number-1 AND b.segment_number>1
 LEFT JOIN route nxt ON nxt.kind='checkpoint' AND nxt.sequence_no=b.segment_number AND b.segment_number<=c.n
 CROSS JOIN LATERAL (SELECT
   CASE WHEN b.segment_number=1 THEN coalesce(nullif(l.m->'start','null'::jsonb),l.m->'target') ELSE prev.point END AS left_pt,
   CASE WHEN b.segment_number=c.n+1 THEN l.m->'target' ELSE nxt.point END AS right_pt
 ) ends
 WHERE b.segment_number BETWEEN 1 AND c.n+1
   AND c.n>0 AND jsonb_typeof(ends.left_pt)='object' AND jsonb_typeof(ends.right_pt)='object'
   AND (b.segment_number=1 OR EXISTS(
       SELECT 1 FROM public.bkl_qr_scans s0
       WHERE s0.event_id=p_event_id AND s0.team_id=s.team_id AND s0.accepted AND s0.kind='checkpoint'
         AND s0.ref_id=prev.ref_id AND s0.scanned_at<=s.scanned_at))
), ranked AS (
 SELECT c.*,row_number() OVER(PARTITION BY c.team_id ORDER BY c.progress DESC NULLS LAST,c.scanned_at DESC) AS rn
 FROM candidates c
)
SELECT t.id,t.name,r.kind,r.ref_id,coalesce(r.label,'START'),r.scanned_at,r.map_x,r.map_y
FROM public.teams t CROSS JOIN link l LEFT JOIN ranked r ON r.team_id=t.id AND r.rn=1
WHERE t.event_id=l.team_event_id
$f$;
REVOKE ALL ON FUNCTION public.bkl_live_progress(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_live_progress(uuid) TO authenticated;
