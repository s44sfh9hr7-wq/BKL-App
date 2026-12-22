SET LOCAL lock_timeout='3s';
CREATE SCHEMA IF NOT EXISTS bkl_event_editor_internal;
REVOKE ALL ON SCHEMA bkl_event_editor_internal FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION bkl_event_editor_internal.edit_keys()
RETURNS text[] LANGUAGE sql IMMUTABLE SECURITY INVOKER SET search_path=''
AS $$ SELECT ARRAY['name','shortName','date','startTime','location','navTarget','distance','regOpen','regClose','teamLimit','minAge','fee','feeMode','paypal','payCash','payPaypal','description']::text[] $$;
REVOKE ALL ON FUNCTION bkl_event_editor_internal.edit_keys() FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION bkl_event_editor_internal.editor_snapshot(p_data jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE SECURITY INVOKER SET search_path=''
AS $f$
 SELECT jsonb_object_agg(k,coalesce(p_data->k,defaults->k,'null'::jsonb))
 FROM unnest(bkl_event_editor_internal.edit_keys()||ARRAY['type','status','historicalEntry','actualStart','actualEnd']) k
 CROSS JOIN (SELECT '{"type":"regular","status":"draft","name":"","shortName":"","date":"","startTime":"14:00","location":"","navTarget":"","distance":"5.0","regOpen":"","regClose":"","teamLimit":50,"minAge":18,"fee":10,"feeMode":"person","paypal":"","payCash":true,"payPaypal":true,"description":""}'::jsonb AS defaults) d
$f$;
REVOKE ALL ON FUNCTION bkl_event_editor_internal.editor_snapshot(jsonb) FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.bkl_edit_existing_event(p_event_id uuid,p_expected jsonb,p_fields jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_actor uuid:=auth.uid();
 v_master boolean;
 v_current jsonb; v_next jsonb; v_before jsonb; v_after jsonb;
 v_key text; v_delta jsonb; v_day date; v_time time;
 v_open timestamp; v_close timestamp;
 v_now timestamptz;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR public.is_admin() IS NOT TRUE
 OR bkl_account_internal.active_session() IS NOT TRUE
 OR NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=v_actor AND p.account_locked IS FALSE)
 THEN RAISE EXCEPTION 'Keine Berechtigung'; END IF;
 v_master:=public.is_master() IS TRUE;
 IF p_event_id IS NULL OR jsonb_typeof(p_expected) IS DISTINCT FROM 'object' OR jsonb_typeof(p_fields) IS DISTINCT FROM 'object' THEN
  RAISE EXCEPTION 'Veranstaltungsdaten unvollständig';
 END IF;
 IF EXISTS(SELECT 1 FROM jsonb_object_keys(p_fields) k WHERE NOT (k=ANY(bkl_event_editor_internal.edit_keys()))) OR
   EXISTS(SELECT 1 FROM unnest(bkl_event_editor_internal.edit_keys()) k WHERE NOT p_fields ? k)
 THEN RAISE EXCEPTION 'Nicht erlaubte oder unvollständige Veranstaltungsfelder'; END IF;
 SELECT app_data INTO v_current FROM public.bkl_event_state WHERE id=p_event_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'BKL nicht gefunden'; END IF;
 IF NOT v_master AND (coalesce(v_current->>'status','') NOT IN ('draft','published','registration-open','registration-closed')
    OR coalesce(v_current->>'type','') NOT IN ('regular','test') OR coalesce(v_current->>'historicalEntry','false')='true'
    OR nullif(v_current->>'actualStart','') IS NOT NULL OR nullif(v_current->>'actualEnd','') IS NOT NULL)
 THEN RAISE EXCEPTION 'Veranstaltungsdaten nach dem Rennstart nur durch Master-Berechtigte ändern'; END IF;
 v_before:=bkl_event_editor_internal.editor_snapshot(v_current);
 IF p_expected IS DISTINCT FROM v_before THEN RAISE EXCEPTION 'Veranstaltungsdaten wurden inzwischen geändert. Bitte neu laden und erneut prüfen'; END IF;
 -- Accept only the exact existing editor fields and never replace the whole event document.
 FOREACH v_key IN ARRAY ARRAY['name','shortName','date','startTime','location','navTarget','distance','regOpen','regClose','feeMode','paypal','description']::text[]
 LOOP
  IF jsonb_typeof(p_fields->v_key) IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'Ungültiges Veranstaltungsfeld: %',v_key; END IF;
 END LOOP;
 FOREACH v_key IN ARRAY ARRAY['teamLimit','minAge','fee']::text[] LOOP
  IF jsonb_typeof(p_fields->v_key) IS DISTINCT FROM 'number' THEN RAISE EXCEPTION 'Ungültiges Zahlenfeld: %',v_key; END IF;
 END LOOP;
 IF jsonb_typeof(p_fields->'payCash') IS DISTINCT FROM 'boolean' OR jsonb_typeof(p_fields->'payPaypal') IS DISTINCT FROM 'boolean'
 THEN RAISE EXCEPTION 'Ungültige Zahlungsarten'; END IF;
 IF btrim(p_fields->>'name')='' OR length(p_fields->>'name')>200 OR btrim(p_fields->>'location')='' OR length(p_fields->>'location')>500
 OR length(p_fields->>'shortName')>100 OR length(p_fields->>'navTarget')>500 OR length(p_fields->>'description')>20000
 OR p_fields->>'date' !~ '^\d{4}-\d{2}-\d{2}$' OR p_fields->>'startTime' !~ '^([01]\d|2[0-3]):[0-5]\d$'
 OR p_fields->>'distance' !~ '^[0-9]{1,6}(\.[0-9]{1,3})?$' OR (p_fields->>'distance')::numeric<=0
 OR p_fields->>'teamLimit' !~ '^[1-9][0-9]{0,8}$' OR p_fields->>'minAge' !~ '^[0-9]{1,2}$'
 OR p_fields->>'fee' !~ '^[0-9]{1,6}(\.[0-9]{1,2})?$'
 OR p_fields->>'feeMode' NOT IN ('person','team') THEN RAISE EXCEPTION 'Ungültige Veranstaltungsdaten'; END IF;
 v_day:=(p_fields->>'date')::date; v_time:=(p_fields->>'startTime')::time;
 IF NOT isfinite(v_day) THEN RAISE EXCEPTION 'Ungültiges Veranstaltungsdatum'; END IF;
 IF nullif(p_fields->>'regOpen','') IS NOT NULL THEN
  IF p_fields->>'regOpen' !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2})?$' THEN RAISE EXCEPTION 'Ungültiger Anmeldebeginn'; END IF;
  v_open:=(p_fields->>'regOpen')::timestamp;
 END IF;
 IF nullif(p_fields->>'regClose','') IS NOT NULL THEN
  IF p_fields->>'regClose' !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2})?$' THEN RAISE EXCEPTION 'Ungültiger Anmeldeschluss'; END IF;
  v_close:=(p_fields->>'regClose')::timestamp;
 END IF;
 IF v_open IS NOT NULL AND v_close IS NOT NULL AND v_open>=v_close THEN RAISE EXCEPTION 'Anmeldeschluss muss nach Anmeldeöffnung liegen'; END IF;
 IF NOT (p_fields->>'payCash')::boolean AND NOT (p_fields->>'payPaypal')::boolean THEN RAISE EXCEPTION 'Mindestens eine Zahlungsart erforderlich'; END IF;
 IF (p_fields->>'payPaypal')::boolean AND (length(btrim(p_fields->>'paypal'))=0 OR length(p_fields->>'paypal')>254)
 THEN RAISE EXCEPTION 'PayPal-Adresse fehlt oder ist ungültig'; END IF;

 SELECT coalesce(jsonb_object_agg(k,p_fields->k),'{}'::jsonb) INTO v_delta
 FROM unnest(bkl_event_editor_internal.edit_keys()) k WHERE p_fields->k IS DISTINCT FROM v_before->k;
 v_next:=v_current||v_delta;
 IF jsonb_typeof(v_next->'setupProgress') IS DISTINCT FROM 'object' THEN v_next:=v_next||jsonb_build_object('setupProgress','{}'::jsonb); END IF;
 v_next:=jsonb_set(v_next,'{setupProgress,event}','true'::jsonb,true);
 v_after:=bkl_event_editor_internal.editor_snapshot(v_next);
 IF v_next IS DISTINCT FROM v_current THEN
  v_now:=clock_timestamp();
  UPDATE public.bkl_event_state SET app_data=v_next,updated_at=v_now WHERE id=p_event_id
   RETURNING app_data,updated_at INTO v_next,v_now;
  v_after:=bkl_event_editor_internal.editor_snapshot(v_next);
  INSERT INTO public.bkl_race_audit(event_id,actor_id,action,detail)
   VALUES(p_event_id,v_actor,'event_details_edited',jsonb_build_object('before',v_before,'after',v_after));
 ELSE
  SELECT updated_at INTO v_now FROM public.bkl_event_state WHERE id=p_event_id;
 END IF;
 RETURN jsonb_build_object('id',p_event_id,'app_data',v_next,'updated_at',v_now);
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_edit_existing_event(uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.bkl_edit_existing_event(uuid,jsonb,jsonb) TO authenticated;

-- Existing route/bonus/setup saves remain usable; an App-role update cannot
-- replace core metadata from an old full JSON snapshot. Creating a row and
-- other specialized status/route RPCs are unchanged.
CREATE OR REPLACE FUNCTION bkl_event_editor_internal.guard_direct_core_edit()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $f$
DECLARE
 v_key text;
 v_defaults jsonb:='{"name":"","shortName":"","date":"","startTime":"14:00","location":"","navTarget":"","distance":"5.0","regOpen":"","regClose":"","teamLimit":50,"minAge":18,"fee":10,"feeMode":"person","paypal":"","payCash":true,"payPaypal":true,"description":""}'::jsonb;
BEGIN
 IF current_user='authenticated' THEN
  FOREACH v_key IN ARRAY ARRAY['name','shortName','date','startTime','location','navTarget','distance','regOpen','regClose','teamLimit','minAge','fee','feeMode','paypal','payCash','payPaypal','description']::text[] LOOP
   IF coalesce(old.app_data->v_key,v_defaults->v_key,'null'::jsonb)
        IS DISTINCT FROM coalesce(new.app_data->v_key,v_defaults->v_key,'null'::jsonb) THEN
    RAISE EXCEPTION 'Veranstaltungsdaten geschützt. Bitte über den Veranstaltungseditor neu laden und speichern';
   END IF;
  END LOOP;
 END IF;
 RETURN NEW;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_event_editor_internal.guard_direct_core_edit() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER bkl_guard_direct_core_edit
 BEFORE UPDATE OF app_data ON public.bkl_event_state
 FOR EACH ROW EXECUTE FUNCTION bkl_event_editor_internal.guard_direct_core_edit();

