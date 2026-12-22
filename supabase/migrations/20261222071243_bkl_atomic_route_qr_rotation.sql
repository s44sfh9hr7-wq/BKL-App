SET LOCAL lock_timeout='3s';
CREATE SCHEMA IF NOT EXISTS bkl_route_internal;
REVOKE ALL ON SCHEMA bkl_route_internal FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION bkl_route_internal.guard_issued_token()
RETURNS trigger LANGUAGE plpgsql SET search_path=''
AS $f$
BEGIN
 IF OLD.kind IN ('checkpoint','target') THEN
   IF (NEW.token,NEW.event_id,NEW.kind,NEW.ref_id) IS DISTINCT FROM
      (OLD.token,OLD.event_id,OLD.kind,OLD.ref_id) THEN
     RAISE EXCEPTION 'Die Veranstaltungszuordnung ausgegebener QR-Codes ist unveränderlich';
   END IF;
   IF NOT OLD.active AND NEW.active THEN
     RAISE EXCEPTION 'Ein ersetzter Strecken-QR kann nicht erneut aktiviert werden. Bitte neu laden.';
   END IF;
 END IF;
 RETURN NEW;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_route_internal.guard_issued_token() FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION bkl_route_internal.guard_checkpoint_config()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_config jsonb:=NEW.app_data->'checkpointConfig';
 v_slots jsonb;
 v_slot jsonb;
 v_kind text;
 v_ref text;
 v_token text;
BEGIN
 IF v_config IS NOT DISTINCT FROM OLD.app_data->'checkpointConfig' THEN RETURN NEW; END IF;
 IF v_config IS NULL OR v_config='null'::jsonb THEN
   IF jsonb_typeof(OLD.app_data->'checkpointConfig')='object' THEN
     NEW.app_data:=jsonb_set(NEW.app_data,'{checkpointConfig}',OLD.app_data->'checkpointConfig',true);
   END IF;
   RETURN NEW;
 END IF;
 IF jsonb_typeof(v_config) IS DISTINCT FROM 'object'
    OR jsonb_typeof(v_config->'checkpoints') IS DISTINCT FROM 'array'
 THEN RAISE EXCEPTION 'Ungültige Streckenkonfiguration'; END IF;
 v_slots:= (SELECT coalesce(jsonb_agg(jsonb_build_object('kind','checkpoint','ref',value->>'id','token', value->>'token')),'[]')
    FROM jsonb_array_elements(v_config->'checkpoints')) ||
    jsonb_build_array(jsonb_build_object('kind','target','ref','target','token',v_config->>'target'));
 FOR v_slot IN SELECT value FROM jsonb_array_elements(v_slots) LOOP
   v_kind:=v_slot->>'kind'; v_ref:=v_slot->>'ref'; v_token:=v_slot->>'token';
   IF EXISTS (
      SELECT 1 FROM public.bkl_qr_tokens q WHERE q.token=v_token AND
      (NOT q.active OR (q.event_id,q.kind,q.ref_id) IS DISTINCT FROM (NEW.id,v_kind,v_ref))
   ) OR EXISTS (
      SELECT 1 FROM public.bkl_qr_tokens q WHERE q.active AND q.event_id=NEW.id
       AND q.kind=v_kind AND q.ref_id=v_ref AND q.token IS DISTINCT FROM v_token
   ) THEN
     RAISE EXCEPTION 'Strecke enthält nicht mehr aktuelle QR-Codes. Bitte neu laden.';
   END IF;
 END LOOP;
 RETURN NEW;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_route_internal.guard_checkpoint_config() FROM PUBLIC,anon,authenticated;

CREATE UNIQUE INDEX bkl_one_active_route_qr_per_station ON public.bkl_qr_tokens(event_id,kind,ref_id)
WHERE active AND kind IN ('checkpoint','target') AND ref_id IS NOT NULL;

CREATE TRIGGER bkl_guard_issued_route_token BEFORE UPDATE ON public.bkl_qr_tokens
FOR EACH ROW EXECUTE FUNCTION bkl_route_internal.guard_issued_token();

CREATE TRIGGER bkl_guard_route_config BEFORE UPDATE OF app_data ON public.bkl_event_state
FOR EACH ROW EXECUTE FUNCTION bkl_route_internal.guard_checkpoint_config();
CREATE OR REPLACE FUNCTION public.bkl_replace_route_qr(p_event uuid,p_scope text,p_checkpoint text,p_expected jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_actor uuid:=auth.uid();
 v_app jsonb;
 v_before jsonb;
 v_next jsonb;
 v_plan jsonb:='[]';
 v_item jsonb;
 v_id text;
 v_token text;
 v_new text;
 v_idx bigint;
 v_kind text;
 v_row public.bkl_qr_tokens%ROWTYPE;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR public.is_admin() IS NOT TRUE
    OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=v_actor AND account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Keine Berechtigung'; END IF;
 IF p_scope IS NULL OR p_scope NOT IN ('target','checkpoint','all_checkpoints')
    OR (p_scope='checkpoint' AND nullif(btrim(p_checkpoint),'') IS NULL)
    OR (p_scope<>'checkpoint' AND p_checkpoint IS NOT NULL)
 THEN RAISE EXCEPTION 'Ungültige QR-Auswahl'; END IF;
 SELECT app_data INTO v_app FROM public.bkl_event_state WHERE id=p_event FOR UPDATE;
 IF NOT FOUND OR coalesce(v_app->>'type','regular') NOT IN ('regular','test')
    OR coalesce(v_app->>'status','') NOT IN ('draft','published','registration-open','registration-closed')
    OR nullif(v_app->>'actualStart','') IS NOT NULL
 THEN RAISE EXCEPTION 'Diese Veranstaltung erlaubt keinen QR-Ersatz'; END IF;
 v_before:=v_app->'checkpointConfig'; v_next:=v_before;
 IF v_before IS DISTINCT FROM p_expected OR jsonb_typeof(v_before->'checkpoints') IS DISTINCT FROM 'array'
 THEN RAISE EXCEPTION 'Strecke wurde geändert oder ist nicht gespeichert. Bitte neu laden.'; END IF;
 IF p_scope='target' THEN
   v_plan:=jsonb_build_array(jsonb_build_object('id','target','token',v_before->>'target','index',null));
 ELSE
   SELECT coalesce(jsonb_agg(jsonb_build_object('id',cp->>'id','token',cp->>'token','index',ord-1) ORDER BY ord),'[]')
   INTO v_plan FROM jsonb_array_elements(v_before->'checkpoints') WITH ORDINALITY AS c(cp,ord)
   WHERE p_scope='all_checkpoints' OR cp->>'id'=p_checkpoint;
   IF jsonb_array_length(v_plan) NOT BETWEEN 1 AND 30
      OR (p_scope='checkpoint' AND jsonb_array_length(v_plan)<>1)
      OR EXISTS(SELECT 1 FROM jsonb_array_elements(v_plan) j GROUP BY j->>'id' HAVING count(*)>1)
   THEN RAISE EXCEPTION 'Checkpoints sind nicht eindeutig gespeichert'; END IF;
 END IF;
 FOR v_item IN SELECT value FROM jsonb_array_elements(v_plan) LOOP
   v_id:=v_item->>'id'; v_token:=v_item->>'token'; v_idx:=(v_item->>'index')::bigint;
   v_kind:=CASE WHEN p_scope='target' THEN 'target' ELSE 'checkpoint' END;
   IF nullif(v_id,'') IS NULL OR nullif(v_token,'') IS NULL THEN RAISE EXCEPTION 'QR fehlt'; END IF;
   SELECT * INTO v_row FROM public.bkl_qr_tokens
   WHERE token=v_token AND event_id=p_event AND kind=v_kind AND ref_id=v_id AND active
   FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Der bisherige Code ist nicht verlässlich registriert'; END IF;
   v_new:=encode(extensions.gen_random_bytes(18),'hex');
   UPDATE public.bkl_qr_tokens SET active=false
   WHERE event_id=p_event AND kind=v_kind AND ref_id=v_id AND active;
   INSERT INTO public.bkl_qr_tokens(token,event_id,kind,ref_id,label,active,created_by,sequence_no,prerequisite_ref_id,map_x,map_y)
   VALUES(v_new,p_event,v_kind,v_id,v_row.label,true,v_actor,v_row.sequence_no,v_row.prerequisite_ref_id,v_row.map_x,v_row.map_y);
   v_next:=CASE WHEN p_scope='target' THEN jsonb_set(v_next,'{target}',to_jsonb(v_new),false)
      ELSE jsonb_set(v_next,ARRAY['checkpoints',v_idx::text,'token'],to_jsonb(v_new),false) END;
 END LOOP;
 UPDATE public.bkl_event_state
 SET app_data=jsonb_set(app_data,'{checkpointConfig}',v_next,false),updated_at=clock_timestamp()
 WHERE id=p_event;
 RETURN v_next;
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_replace_route_qr(uuid,text,text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_replace_route_qr(uuid,text,text,jsonb) TO authenticated;
-- Save positions, station order and issued QR rows in the same event transaction.
CREATE OR REPLACE FUNCTION public.bkl_save_route_qr(p_event uuid,p_expected jsonb,p_expected_map jsonb,p_route jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_actor uuid:=auth.uid();
 v_app jsonb;
 v_before jsonb;
 v_next jsonb;
 v_progress jsonb;
 v_cps jsonb;
 v_map jsonb;
 v_points jsonb;
 v_target jsonb;
 v_cp jsonb;
 v_point jsonb;
 v_ref text;
 v_token text;
 v_ids text[]:='{}';
 v_order integer:=0;
 v_name text;
 v_hint text;
 v_saved_cps jsonb:='[]';
 v_saved_points jsonb:='[]';
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR public.is_admin() IS NOT TRUE
    OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=v_actor AND account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Keine Berechtigung'; END IF;

 SELECT app_data INTO v_app FROM public.bkl_event_state WHERE id=p_event FOR UPDATE;
 IF NOT FOUND OR coalesce(v_app->>'type','regular') NOT IN ('regular','test')
    OR coalesce(v_app->>'status','') NOT IN ('draft','published','registration-open','registration-closed')
    OR nullif(v_app->>'actualStart','') IS NOT NULL
 THEN RAISE EXCEPTION 'Diese Veranstaltung erlaubt keine Streckenänderung'; END IF;
 v_before:=nullif(v_app->'checkpointConfig','null'::jsonb);
 IF v_before IS DISTINCT FROM nullif(p_expected,'null'::jsonb)
    OR v_app->'routeMap' IS DISTINCT FROM p_expected_map THEN
   RAISE EXCEPTION 'Die Strecke wurde zwischenzeitlich geändert. Bitte neu laden.';
 END IF;
 IF v_app#>'{setupProgress,route}' IS DISTINCT FROM 'true'::jsonb
    OR nullif(v_app#>>'{routeMap,url}','') IS NULL
 THEN RAISE EXCEPTION 'Bitte zuerst die Streckenkarte speichern und abschließen.'; END IF;
 IF jsonb_typeof(p_route) IS DISTINCT FROM 'object' OR pg_column_size(p_route)>65536
 THEN RAISE EXCEPTION 'Ungültige Streckenkonfiguration'; END IF;
 v_cps:=p_route->'checkpoints'; v_map:=p_route->'map';
 v_points:=v_map->'checkpoints'; v_target:=v_map->'target';
 IF jsonb_typeof(v_cps) IS DISTINCT FROM 'array'
    OR jsonb_typeof(v_points) IS DISTINCT FROM 'array'
    OR jsonb_typeof(v_target) IS DISTINCT FROM 'object'
 THEN RAISE EXCEPTION 'Bitte Checkpoints und Ziel vollständig positionieren.'; END IF;
 IF jsonb_array_length(v_cps) NOT BETWEEN 1 AND 30
    OR jsonb_array_length(v_cps)<>jsonb_array_length(v_points)
 THEN RAISE EXCEPTION 'Jeder Checkpoint braucht genau eine Kartenposition.'; END IF;
 IF EXISTS (
   SELECT 1 FROM jsonb_array_elements(v_points||jsonb_build_array(v_target)) p
   WHERE jsonb_typeof(p->'x') IS DISTINCT FROM 'number'
      OR jsonb_typeof(p->'y') IS DISTINCT FROM 'number'
      OR CASE WHEN jsonb_typeof(p->'x')='number' THEN (p->>'x')::numeric NOT BETWEEN 0 AND 100 ELSE true END
      OR CASE WHEN jsonb_typeof(p->'y')='number' THEN (p->>'y')::numeric NOT BETWEEN 0 AND 100 ELSE true END
 ) THEN RAISE EXCEPTION 'Ungültige Kartenposition'; END IF;

 FOR v_cp IN SELECT value FROM jsonb_array_elements(v_cps) WITH ORDINALITY t(value,ord) ORDER BY ord LOOP
   v_ref:=v_cp->>'id';
   v_name:=btrim(v_cp->>'name');
   v_hint:=coalesce(btrim(v_cp->>'location'),'');
   IF v_ref IS NULL OR v_ref !~ '^[A-Za-z0-9_-]{1,80}$' OR v_ref='target' OR v_ref=ANY(v_ids)
      OR jsonb_typeof(v_cp->'name') IS DISTINCT FROM 'string' OR length(v_name) NOT BETWEEN 1 AND 160
      OR length(v_hint)>500
   THEN RAISE EXCEPTION 'Ungültiger oder doppelter Checkpoint'; END IF;
   IF (SELECT count(*) FROM jsonb_array_elements(v_points) p WHERE p->>'routeId'=v_ref)<>1
   THEN RAISE EXCEPTION 'Jeder Checkpoint braucht genau eine Kartenposition.'; END IF;
   SELECT p INTO v_point FROM jsonb_array_elements(v_points) p WHERE p->>'routeId'=v_ref;
   v_ids:=array_append(v_ids,v_ref);
   v_order:=v_order+1;

   -- The editing client never supplies the identity of an issued token.
   UPDATE public.bkl_qr_tokens SET label=v_name,sequence_no=v_order,
     map_x=(v_point->>'x')::numeric,map_y=(v_point->>'y')::numeric
    WHERE event_id=p_event AND kind='checkpoint' AND ref_id=v_ref AND active
    RETURNING token INTO v_token;
   IF NOT FOUND THEN
     v_token:=encode(extensions.gen_random_bytes(18),'hex');
     INSERT INTO public.bkl_qr_tokens(token,event_id,kind,ref_id,label,active,created_by,sequence_no,map_x,map_y)
     VALUES(v_token,p_event,'checkpoint',v_ref,v_name,true,v_actor,v_order,(v_point->>'x')::numeric,(v_point->>'y')::numeric);
   END IF;
   v_saved_cps:=v_saved_cps||jsonb_build_array(jsonb_build_object('id',v_ref,'name',v_name,'location',v_hint,'token',v_token));
   v_saved_points:=v_saved_points||jsonb_build_array(jsonb_build_object('id','map-'||v_ref,'routeId',v_ref,'name',v_name,'x',v_point->'x','y',v_point->'y'));
 END LOOP;

 IF EXISTS (
   SELECT 1 FROM public.bkl_qr_tokens q WHERE q.event_id=p_event AND q.kind='bonus' AND q.active
      AND nullif(q.prerequisite_ref_id,'') IS NOT NULL AND NOT(q.prerequisite_ref_id=ANY(v_ids))
 ) OR EXISTS (
   SELECT 1 FROM jsonb_array_elements(
     CASE WHEN jsonb_typeof(v_app#>'{bonusConfig,stations}')='array' THEN v_app#>'{bonusConfig,stations}' ELSE '[]' END
   ) b WHERE b->'active'='true'::jsonb AND nullif(b->>'prerequisite','') IS NOT NULL
       AND NOT((b->>'prerequisite')=ANY(v_ids))
 ) THEN RAISE EXCEPTION 'Zuerst die verknüpfte Bonusstation anpassen, dann den Checkpoint entfernen.'; END IF;
 UPDATE public.bkl_qr_tokens SET active=false
 WHERE event_id=p_event AND active AND (
   (kind='checkpoint' AND (ref_id IS NULL OR NOT(ref_id=ANY(v_ids))))
   OR (kind='target' AND ref_id IS DISTINCT FROM 'target')
 );
 UPDATE public.bkl_qr_tokens SET label='ZIEL',sequence_no=v_order+1,
     map_x=(v_target->>'x')::numeric,map_y=(v_target->>'y')::numeric
    WHERE event_id=p_event AND kind='target' AND ref_id='target' AND active
    RETURNING token INTO v_token;
 IF NOT FOUND THEN
    v_token:=encode(extensions.gen_random_bytes(18),'hex');
    INSERT INTO public.bkl_qr_tokens(token,event_id,kind,ref_id,label,active,created_by,sequence_no,map_x,map_y)
    VALUES(v_token,p_event,'target','target','ZIEL',true,v_actor,v_order+1,(v_target->>'x')::numeric,(v_target->>'y')::numeric);
 END IF;

 v_map:=jsonb_build_object('selected',NULL,'target',jsonb_build_object('x',v_target->'x','y',v_target->'y'),'checkpoints',v_saved_points);
 v_next:=jsonb_build_object('checkpoints',v_saved_cps,'target',v_token,'map',v_map);
 v_progress:=CASE WHEN jsonb_typeof(v_app->'setupProgress')='object' THEN v_app->'setupProgress' ELSE '{}' END;
 v_progress:=v_progress||jsonb_build_object('checkpoints',true);
 IF v_before IS DISTINCT FROM v_next THEN
   v_progress:=v_progress||jsonb_build_object('bonus',false);
 END IF;
 UPDATE public.bkl_event_state SET app_data=v_app||jsonb_build_object(
   'checkpointConfig',v_next,'mapLayout',v_map,'setupProgress',v_progress
 ),updated_at=clock_timestamp() WHERE id=p_event;
 RETURN jsonb_build_object('checkpointConfig',v_next,'setupProgress',v_progress);
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_save_route_qr(uuid,jsonb,jsonb,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_save_route_qr(uuid,jsonb,jsonb,jsonb) TO authenticated;
-- Read a matched route and its active issued codes under one DB snapshot.
CREATE OR REPLACE FUNCTION public.bkl_route_print_snapshot(p_event uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_app jsonb;
 v_cfg jsonb;
 v_list jsonb;
 v_count integer;
BEGIN
 IF auth.uid() IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR public.is_admin() IS NOT TRUE
    OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=auth.uid() AND account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Keine Berechtigung'; END IF;
 SELECT app_data INTO v_app FROM public.bkl_event_state WHERE id=p_event;
 IF NOT FOUND OR coalesce(v_app->>'type','regular') NOT IN ('regular','test')
    OR coalesce(v_app->>'status','') NOT IN ('draft','published','registration-open','registration-closed','running')
 THEN RAISE EXCEPTION 'Für diesen BKL ist keine Druckansicht verfügbar.'; END IF;
 v_cfg:=v_app->'checkpointConfig';
 IF v_app#>'{setupProgress,checkpoints}' IS DISTINCT FROM 'true'::jsonb
    OR jsonb_typeof(v_cfg->'checkpoints') IS DISTINCT FROM 'array'
    OR nullif(v_cfg->>'target','') IS NULL
 THEN RAISE EXCEPTION 'Schließe zuerst die Checkpoint-Einrichtung ab.'; END IF;
 v_count:=jsonb_array_length(v_cfg->'checkpoints')+1;
 IF v_count NOT BETWEEN 2 AND 31 THEN RAISE EXCEPTION 'Ungültige Anzahl Checkpoints'; END IF;
 SELECT jsonb_agg(jsonb_build_object('id',s.id,'token',q.token,'kind',q.kind,'name',s.label,'location',s.hint) ORDER BY s.seq)
 INTO v_list
 FROM (
   SELECT value->>'id' AS id,value->>'token' AS token,value->>'name' AS label,value->>'location' AS hint,
     'checkpoint'::text AS kind,seq
   FROM jsonb_array_elements(v_cfg->'checkpoints') WITH ORDINALITY AS c(value,seq)
   UNION ALL SELECT 'target',v_cfg->>'target','ZIEL',null,'target',v_count
 ) s
 JOIN public.bkl_qr_tokens q ON q.event_id=p_event AND q.active AND q.token=s.token AND q.kind=s.kind
    AND q.ref_id=s.id AND q.sequence_no=s.seq
    AND (q.map_x IS NOT NULL AND q.map_y IS NOT NULL);
 IF jsonb_array_length(coalesce(v_list,'[]'))<>v_count OR v_count<>(
   SELECT count(*) FROM public.bkl_qr_tokens WHERE event_id=p_event AND active AND kind IN ('checkpoint','target')
 ) THEN RAISE EXCEPTION 'Die aktiven Codes passen nicht zur gespeicherten Strecke. Bitte lade den BKL neu.'; END IF;
 RETURN jsonb_build_object('event_id',p_event,'name',v_app->>'name','date',v_app->>'date',
   'startTime',v_app->>'startTime','type',coalesce(v_app->>'type','regular'),'codes',v_list);
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_route_print_snapshot(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_route_print_snapshot(uuid) TO authenticated;
-- Only server-side workflows may issue, change or remove QR rows.
-- Bonus setup and full-event cleanup already use scoped SECURITY DEFINER functions.
REVOKE INSERT,UPDATE,DELETE,TRUNCATE,TRIGGER,REFERENCES ON public.bkl_qr_tokens FROM PUBLIC,anon,authenticated;
REVOKE TRUNCATE,TRIGGER,REFERENCES ON public.bkl_event_state FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION bkl_route_internal.require_route_workflow()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $f$
DECLARE
 v_old_done jsonb:=OLD.app_data#>'{setupProgress,checkpoints}';
 v_new_done jsonb:=NEW.app_data#>'{setupProgress,checkpoints}';
BEGIN
 -- Built-in server-side BKL workflows execute as the database owner. The
 -- SQL API's logged-in role cannot switch to postgres or supply this identity.
 IF current_user='postgres' THEN RETURN NEW; END IF;
 IF NEW.app_data->'checkpointConfig' IS DISTINCT FROM OLD.app_data->'checkpointConfig'
    OR NEW.app_data->'mapLayout' IS DISTINCT FROM OLD.app_data->'mapLayout' THEN
   RAISE EXCEPTION 'Strecke wurde geändert oder muss im Checkpoint-Editor gespeichert werden. Bitte lade die App neu.';
 END IF;
 IF NEW.app_data->'routeMap' IS DISTINCT FROM OLD.app_data->'routeMap' THEN
   IF coalesce(OLD.app_data->>'status','') NOT IN ('draft','published','registration-open','registration-closed')
      OR nullif(OLD.app_data->>'actualStart','') IS NOT NULL
      OR NEW.app_data#>'{setupProgress,route}' IS DISTINCT FROM 'false'::jsonb
      OR v_new_done IS DISTINCT FROM 'false'::jsonb
      OR NEW.app_data#>'{setupProgress,bonus}' IS DISTINCT FROM 'false'::jsonb
   THEN RAISE EXCEPTION 'Streckenkarte kann so nicht gewechselt werden. Bitte lade die App neu.'; END IF;
 ELSIF (v_old_done IS NOT DISTINCT FROM 'true'::jsonb) IS DISTINCT FROM
       (v_new_done IS NOT DISTINCT FROM 'true'::jsonb) THEN
   RAISE EXCEPTION 'Checkpoint-Fortschritt kann nur im Checkpoint-Editor gespeichert werden. Bitte lade die App neu.';
 END IF;
 RETURN NEW;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_route_internal.require_route_workflow() FROM PUBLIC,anon,authenticated;

CREATE TRIGGER bkl_require_route_workflow BEFORE UPDATE OF app_data ON public.bkl_event_state
FOR EACH ROW EXECUTE FUNCTION bkl_route_internal.require_route_workflow();
