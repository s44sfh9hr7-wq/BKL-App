SET LOCAL lock_timeout='3s';
-- No source event, QR token, scan, or result is changed here.
CREATE SCHEMA IF NOT EXISTS bkl_event_security;
REVOKE ALL ON SCHEMA bkl_event_security FROM PUBLIC,anon,authenticated;
GRANT USAGE ON SCHEMA bkl_event_security TO anon,authenticated;

CREATE OR REPLACE FUNCTION bkl_event_security.account_allowed()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$ SELECT bkl_account_internal.active_session()
 AND EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS NOT TRUE) $$;
CREATE OR REPLACE FUNCTION bkl_event_security.admin_allowed()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$ SELECT bkl_event_security.account_allowed() AND public.is_admin() $$;
REVOKE ALL ON FUNCTION bkl_event_security.account_allowed(),bkl_event_security.admin_allowed() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION bkl_event_security.admin_allowed() TO authenticated;

CREATE OR REPLACE FUNCTION bkl_event_security.is_public_event(p_doc jsonb)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path=''
AS $$ SELECT coalesce(p_doc->>'type','regular')='regular'
 AND coalesce(p_doc->>'status','draft') IN ('published','registration-open','registration-closed','running','completed','archived') $$;
REVOKE ALL ON FUNCTION bkl_event_security.is_public_event(jsonb) FROM PUBLIC,anon,authenticated;

-- Each projected field is scalar. No opaque nested app_data, bonusConfig,
-- checkpointConfig, answer/target token, or admin fields cross this boundary.
CREATE OR REPLACE FUNCTION bkl_event_security.public_map_point(p_value jsonb,p_checkpoint boolean)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path=''
AS $f$
 SELECT CASE WHEN jsonb_typeof(p_value)='object'
  AND jsonb_typeof(p_value->'x')='number' AND jsonb_typeof(p_value->'y')='number'
  AND CASE WHEN jsonb_typeof(p_value->'x')='number' AND jsonb_typeof(p_value->'y')='number'
     THEN (p_value->>'x')::numeric BETWEEN 0 AND 100 AND (p_value->>'y')::numeric BETWEEN 0 AND 100 ELSE false END
  AND (NOT p_checkpoint OR jsonb_typeof(p_value->'routeId')='string')
 THEN jsonb_build_object('x',p_value->'x','y',p_value->'y')||
  CASE WHEN p_checkpoint THEN jsonb_build_object('routeId',p_value->'routeId') ELSE '{}'::jsonb END
 ELSE NULL END
$f$;
REVOKE ALL ON FUNCTION bkl_event_security.public_map_point(jsonb,boolean) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION bkl_event_security.public_map(p_doc jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path=''
AS $f$
 WITH cfg AS (SELECT coalesce(p_doc#>'{checkpointConfig,map}',p_doc->'mapLayout') AS m)
 SELECT jsonb_build_object(
   'start',bkl_event_security.public_map_point(m->'start',false),
   'target',bkl_event_security.public_map_point(m->'target',false),
   'checkpoints',coalesce((
     SELECT jsonb_agg(projected ORDER BY ord)
     FROM jsonb_array_elements(CASE WHEN jsonb_typeof(m->'checkpoints')='array' THEN m->'checkpoints' ELSE '[]'::jsonb END) WITH ORDINALITY AS item(raw,ord)
     CROSS JOIN LATERAL (SELECT bkl_event_security.public_map_point(raw,true) AS projected) AS q
     WHERE projected IS NOT NULL
   ),'[]'::jsonb))
 FROM cfg
$f$;
REVOKE ALL ON FUNCTION bkl_event_security.public_map(jsonb) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.bkl_public_event_metadata(p_event_id uuid DEFAULT NULL)
RETURNS TABLE(id uuid,app_data jsonb,created_at timestamptz,updated_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $f$
 SELECT e.id,
   coalesce((SELECT jsonb_object_agg(k,v) FROM jsonb_each(
     CASE WHEN jsonb_typeof(e.app_data)='object' THEN e.app_data ELSE '{}'::jsonb END
   ) AS each_field(k,v)
    WHERE k IN ('name','shortName','date','startTime','location','navTarget','distance','description','banner','status','type',
       'historicalEntry','teamLimit','minAge','regOpen','regClose','fee','feeMode','payCash','payPaypal','paypal','actualStart','actualEnd')
       AND jsonb_typeof(v) IN ('string','number','boolean','null')),'{}'::jsonb)
   || jsonb_build_object('type','regular')
   || CASE WHEN jsonb_typeof(e.app_data#>'{routeMap,url}')='string' THEN
      jsonb_build_object('routeMap',jsonb_build_object('url',e.app_data#>'{routeMap,url}')) ELSE '{}'::jsonb END
   || CASE WHEN bkl_event_security.account_allowed() AND e.app_data->>'status' IN ('running','completed','archived') THEN
      jsonb_build_object('mapLayout',bkl_event_security.public_map(e.app_data)) ELSE '{}'::jsonb END,
   e.created_at,e.updated_at
 FROM public.bkl_event_state e
 WHERE bkl_event_security.is_public_event(e.app_data)
 AND (p_event_id IS NULL OR e.id=p_event_id)
 ORDER BY e.updated_at DESC,e.id
$f$;
REVOKE ALL ON FUNCTION public.bkl_public_event_metadata(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_public_event_metadata(uuid) TO anon,authenticated;

