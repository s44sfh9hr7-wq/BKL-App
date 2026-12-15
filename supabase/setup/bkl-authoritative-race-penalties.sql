
CREATE OR REPLACE FUNCTION public.bkl_penalty_catalog_save(p_event_id uuid,p_catalog jsonb)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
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
 IF v_status='running' OR v_status IN ('completed','archived') THEN RAISE EXCEPTION 'Katalog nach Rennbeginn nicht mehr ändern'; END IF;
 UPDATE public.bkl_event_state SET app_data=jsonb_set(app_data,'{rulesDocument,penalties}',p_catalog,true),
   updated_at=clock_timestamp() WHERE id=p_event_id;
 RETURN true;
END $$;
REVOKE ALL ON FUNCTION public.bkl_penalty_catalog_save(uuid,jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.bkl_penalty_catalog_save(uuid,jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.bkl_race_penalties(p_event_id uuid,p_action text,p_team_id uuid DEFAULT NULL,
 p_penalty_id uuid DEFAULT NULL,p_catalog text DEFAULT NULL,p_seconds integer DEFAULT NULL,p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
 v_actor uuid:=auth.uid(); v_event jsonb; v_link uuid; v_label text;
 v_reason text:=btrim(coalesce(p_reason,'')); v_seconds integer; v_existing public.team_penalties%ROWTYPE;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR NOT public.is_admin()
  OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=v_actor AND account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Nur freigeschaltete Orga/Master'; END IF;
 SELECT app_data INTO v_event FROM public.bkl_event_state WHERE id=p_event_id FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'BKL nicht gefunden'; END IF;
 SELECT teams_event_id INTO v_link FROM public.bkl_race_settings WHERE event_id=p_event_id FOR SHARE;
 IF v_link IS NULL OR EXISTS (SELECT 1 FROM public.bkl_race_settings WHERE event_id<>p_event_id AND teams_event_id=v_link)
 THEN RAISE EXCEPTION 'Team-Veranstaltung nicht eindeutig zugeordnet'; END IF;
 IF coalesce(v_event->>'type','regular')='test' AND NOT bkl_team_internal.rehearsal_link_ok(p_event_id,v_link)
 THEN RAISE EXCEPTION 'Test-BKL braucht eine eigene Teamzuordnung'; END IF;
 IF p_action='list' THEN RETURN jsonb_build_object(
   'running',v_event->>'status'='running',
   'catalog',coalesce(v_event#>'{rulesDocument,penalties}','[]'::jsonb),
   'teams',coalesce((SELECT jsonb_agg(jsonb_build_object('id',t.id,'name',t.name) ORDER BY t.name)
      FROM public.teams t JOIN public.team_race_times r ON r.team_id=t.id AND r.event_id=v_link AND r.start_at IS NOT NULL
      WHERE t.event_id=v_link),'[]'::jsonb),
   'penalties',coalesce((SELECT jsonb_agg(jsonb_build_object('id',p.id,'team',t.name,'title',p.title,'reason',p.reason,
      'seconds',p.penalty_seconds,'at',p.applied_at,'removed',p.removed_at IS NOT NULL) ORDER BY p.applied_at DESC,p.id)
      FROM public.team_penalties p JOIN public.teams t ON t.id=p.team_id AND t.event_id=v_link WHERE p.event_id=v_link),'[]'::jsonb)
 ); END IF;
 IF v_event->>'status' IS DISTINCT FROM 'running' THEN RAISE EXCEPTION 'Strafzeiten nur während des Rennens buchbar'; END IF;
 IF p_penalty_id IS NULL OR length(v_reason)>500 THEN RAISE EXCEPTION 'Ungültiger Strafzeiteintrag'; END IF;
 IF p_action='apply' THEN
   PERFORM 1 FROM public.team_race_times r JOIN public.teams t ON t.id=r.team_id AND t.event_id=v_link
     WHERE r.team_id=p_team_id AND r.event_id=v_link AND r.start_at IS NOT NULL FOR SHARE OF r;
   IF NOT FOUND THEN RAISE EXCEPTION 'Team ist nicht bei diesem BKL gestartet'; END IF;
   IF p_catalog IS NOT NULL THEN
     SELECT btrim(x->>'name'),round((x->>'minutes')::numeric*60)::integer INTO v_label,v_seconds
     FROM jsonb_array_elements(coalesce(v_event#>'{rulesDocument,penalties}','[]'::jsonb)) x
     WHERE x->>'id'=p_catalog AND coalesce(x->>'minutes','') ~ '^[0-9]{1,3}(\.[0-9]{1,2})?$';
     IF NOT FOUND THEN RAISE EXCEPTION 'Strafe fehlt im gespeicherten Katalog'; END IF;
   ELSE
     v_label:='Individuelle Strafe'; v_seconds:=p_seconds;
     IF v_reason='' THEN RAISE EXCEPTION 'Für eine individuelle Strafe ist eine Begründung erforderlich'; END IF;
   END IF;
   IF coalesce(v_seconds,0) NOT BETWEEN 1 AND 59999 OR length(coalesce(v_label,'')) NOT BETWEEN 1 AND 150
   THEN RAISE EXCEPTION 'Strafzeit muss größer als null sein'; END IF;
   INSERT INTO public.team_penalties(id,event_id,team_id,title,reason,penalty_seconds,applied_by)
   VALUES(p_penalty_id,v_link,p_team_id,v_label,coalesce(nullif(v_reason,''),'Katalogstrafe'),v_seconds,v_actor)
   ON CONFLICT(id) DO NOTHING;
   IF NOT FOUND THEN
     SELECT * INTO v_existing FROM public.team_penalties WHERE id=p_penalty_id;
     IF v_existing.event_id IS DISTINCT FROM v_link OR v_existing.team_id IS DISTINCT FROM p_team_id
       OR v_existing.applied_by IS DISTINCT FROM v_actor OR v_existing.penalty_seconds IS DISTINCT FROM v_seconds
       OR v_existing.title IS DISTINCT FROM v_label OR v_existing.reason IS DISTINCT FROM coalesce(nullif(v_reason,''),'Katalogstrafe')
     THEN RAISE EXCEPTION 'Eintragsschlüssel wurde schon für eine andere Strafe verwendet'; END IF;
     RETURN jsonb_build_object('ok',true,'already_saved',true);
   END IF;
   INSERT INTO public.bkl_race_audit(event_id,team_id,actor_id,action,detail)
   VALUES(p_event_id,p_team_id,v_actor,'time_penalty_applied',jsonb_build_object('id',p_penalty_id,'seconds',v_seconds));
 ELSIF p_action='remove' THEN
   IF v_reason='' THEN RAISE EXCEPTION 'Bitte einen Grund für die Korrektur angeben'; END IF;
   UPDATE public.team_penalties SET removed_at=clock_timestamp(),removed_by=v_actor,removal_reason=v_reason
   WHERE id=p_penalty_id AND event_id=v_link AND removed_at IS NULL
   RETURNING * INTO v_existing;
   IF NOT FOUND THEN RAISE EXCEPTION 'Aktive Strafe nicht gefunden'; END IF;
   INSERT INTO public.bkl_race_audit(event_id,team_id,actor_id,action,detail)
   VALUES(p_event_id,v_existing.team_id,v_actor,'time_penalty_removed',jsonb_build_object('id',p_penalty_id,'reason',v_reason));
 ELSE RAISE EXCEPTION 'Unbekannte Aktion';
 END IF;
 RETURN jsonb_build_object('ok',true);
END $$;
REVOKE ALL ON FUNCTION public.bkl_race_penalties(uuid,text,uuid,uuid,text,integer,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.bkl_race_penalties(uuid,text,uuid,uuid,text,integer,text) TO authenticated;
CREATE OR REPLACE FUNCTION public.bkl_rules_get(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select s.app_data->'rulesDocument'
  from public.bkl_event_state as s
  where s.id=p_event_id
    and (
      public.is_master()
      or (coalesce(s.app_data->>'type','regular')='test' AND public.is_admin()
        AND auth.uid() IS NOT NULL AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true'
        AND EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS NOT TRUE))
      or (
        coalesce(s.app_data->>'type','regular')='regular'
        and s.app_data->>'status' in
          ('published','registration-open','registration-closed','running','completed','finished')
      )
    );
$function$;
