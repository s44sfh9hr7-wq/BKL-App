-- Only the actual running phase locks the rulebook and penalty catalogue.
CREATE OR REPLACE FUNCTION public.bkl_penalty_catalog_save(p_event_id uuid, p_catalog jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_rules jsonb; v_status text; v_line jsonb;
BEGIN
 IF auth.uid() IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR NOT public.is_master()
 OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=auth.uid() AND account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Nur freigeschaltete Master-Admins'; END IF;
 IF jsonb_typeof(p_catalog) IS DISTINCT FROM 'array' OR jsonb_array_length(p_catalog) NOT BETWEEN 1 AND 100
 THEN RAISE EXCEPTION 'Mindestens eine und höchstens 100 Katalogstrafen'; END IF;
 FOR v_line IN SELECT value FROM jsonb_array_elements(p_catalog) LOOP
   IF coalesce(v_line->>'id','') !~ '^[A-Za-z0-9_-]{1,80}$'
      OR length(btrim(coalesce(v_line->>'name',''))) NOT BETWEEN 1 AND 150
      OR coalesce(v_line->>'minutes','') !~ '^[0-9]{1,3}(\.[0-9]{1,2})?$'
   THEN RAISE EXCEPTION 'Ungültiger Strafkatalogeintrag'; END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_catalog) p GROUP BY p->>'id' HAVING count(*)>1)
 THEN RAISE EXCEPTION 'Doppelte Strafnummer'; END IF;
 SELECT app_data->'rulesDocument',app_data->>'status' INTO v_rules,v_status
 FROM public.bkl_event_state WHERE id=p_event_id FOR UPDATE;
 IF NOT FOUND OR jsonb_typeof(v_rules->'rules') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Bitte zuerst das Regelwerk dieses BKL speichern'; END IF;
 IF v_status='running' THEN RAISE EXCEPTION 'Der Strafenkatalog ist während des Rennens gesperrt.'; END IF;
 UPDATE public.bkl_event_state SET app_data=jsonb_set(app_data,'{rulesDocument,penalties}',p_catalog,true),
   updated_at=clock_timestamp() WHERE id=p_event_id;
 RETURN true;
END $function$;

CREATE OR REPLACE FUNCTION public.bkl_rules_save(p_event_id uuid, p_rules jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_rules jsonb; v_status text;
BEGIN
 IF auth.uid() IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR NOT public.is_master()
 OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=auth.uid() AND account_locked IS NOT TRUE) THEN
   RAISE EXCEPTION 'Nur Master-Admins dürfen Regelwerke speichern';
 END IF;
 IF p_rules IS NULL OR jsonb_typeof(p_rules->'rules') IS DISTINCT FROM 'array'
    OR jsonb_array_length(p_rules->'rules') = 0 THEN
   RAISE EXCEPTION 'Regelwerk muss mindestens eine Regel enthalten';
 END IF;
 SELECT app_data->'rulesDocument', app_data->>'status' INTO v_rules,v_status
 FROM public.bkl_event_state WHERE id=p_event_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Veranstaltung nicht gefunden'; END IF;
 IF v_status='running' THEN RAISE EXCEPTION 'Das Regelwerk ist während des Rennens gesperrt.'; END IF;
 p_rules := (p_rules - 'penalties' - 'actions') || jsonb_build_object('penalties',coalesce(v_rules->'penalties','[]'::jsonb));
 UPDATE public.bkl_event_state
 SET app_data = jsonb_set(
       COALESCE(app_data,'{}'::jsonb),
       '{rulesDocument}',
       p_rules,
       true
     ),
     updated_at = now()
 WHERE id = p_event_id;
 IF NOT FOUND THEN
   RAISE EXCEPTION 'Veranstaltung nicht gefunden';
 END IF;
 RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION bkl_registration_internal.protect_running_rulebook()
RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $guard$
BEGIN
 IF (old.app_data->>'status'='running' OR new.app_data->>'status'='running')
   AND old.app_data->'rulesDocument' IS DISTINCT FROM new.app_data->'rulesDocument'
 THEN RAISE EXCEPTION 'Regelwerk und Strafenkatalog sind während des Rennens gesperrt.'; END IF;
 RETURN new;
END $guard$;
CREATE TRIGGER bkl_protect_running_rulebook BEFORE UPDATE OF app_data ON public.bkl_event_state
FOR EACH ROW EXECUTE FUNCTION bkl_registration_internal.protect_running_rulebook();
