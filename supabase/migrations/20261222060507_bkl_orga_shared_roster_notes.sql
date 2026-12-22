-- Scope: selected BKL team overview, minimal real participant identity.
CREATE OR REPLACE FUNCTION public.bkl_orga_team_roster(p_event uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_user uuid:=auth.uid();
 v_link uuid;
BEGIN
 IF v_user IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true'
    OR NOT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=v_user AND p.account_locked IS NOT TRUE)
    OR NOT EXISTS(SELECT 1 FROM public.admin_memberships a WHERE a.user_id=v_user
                 AND a.status='active' AND a.admin_role IN ('orga','master'))
 THEN RAISE EXCEPTION 'Keine Berechtigung für Teamverwaltung.' USING ERRCODE='42501'; END IF;
 SELECT coalesce(s.teams_event_id,e.id) INTO v_link
 FROM public.bkl_event_state e LEFT JOIN public.bkl_race_settings s ON s.event_id=e.id
 WHERE e.id=p_event AND coalesce(e.app_data->>'status','') NOT IN ('deletion-pending')
   AND coalesce(e.app_data->>'type','regular') IN ('test','regular');
 IF v_link IS NULL OR EXISTS(
   SELECT 1 FROM public.bkl_event_state e LEFT JOIN public.bkl_race_settings s ON s.event_id=e.id
   WHERE e.id<>p_event AND coalesce(s.teams_event_id,e.id)=v_link
 ) THEN RAISE EXCEPTION 'Die Veranstaltungszuordnung ist nicht eindeutig.'; END IF;
 RETURN coalesce((
 SELECT jsonb_agg(jsonb_build_object('id',t.id,'name',t.name,'status',t.status,
  'paid',t.payment_confirmed_at IS NOT NULL,'submitted_at',t.submitted_at,
  'members',coalesce((
   SELECT jsonb_agg(jsonb_build_object('id',m.user_id,'alias',p.alias,'first_name',p.first_name,
      'last_name',p.last_name,'captain',m.user_id=t.captain_id,'membership',m.status,
      'consents',coalesce(c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed,false))
      ORDER BY (m.user_id=t.captain_id) DESC, m.created_at,m.user_id)
   FROM public.team_members m LEFT JOIN public.profiles p ON p.id=m.user_id
   LEFT JOIN public.bkl_participant_consents c ON c.event_id=p_event AND c.user_id=m.user_id
   WHERE m.team_id=t.id AND m.event_id=v_link AND m.removed_at IS NULL
      AND m.status IN ('active','requested','invited')
  ),'[]'::jsonb)) ORDER BY lower(t.name),t.id)
 FROM public.teams t WHERE t.event_id=v_link
 ),'[]'::jsonb);
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_orga_team_roster(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_orga_team_roster(uuid) TO authenticated;
-- Local candidate: shared, append-only team notes, exact event/team scope.
CREATE OR REPLACE FUNCTION public.bkl_orga_team_notes(
 p_event uuid,p_team uuid,p_action text DEFAULT 'list',
 p_request uuid DEFAULT NULL,p_note text DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_user uuid:=auth.uid();
 v_link uuid;
 v_row public.admin_notes%ROWTYPE;
 v_note text:=btrim(p_note);
BEGIN
 IF v_user IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true'
    OR NOT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=v_user AND p.account_locked IS NOT TRUE)
    OR NOT EXISTS(SELECT 1 FROM public.admin_memberships a WHERE a.user_id=v_user
                  AND a.status='active' AND a.admin_role IN ('orga','master'))
 THEN RAISE EXCEPTION 'Keine Berechtigung für Orga-Notizen.' USING ERRCODE='42501'; END IF;
 IF p_action NOT IN ('list','add') OR p_action IS NULL THEN RAISE EXCEPTION 'Ungültige Notiz-Aktion.'; END IF;
 SELECT coalesce(s.teams_event_id,e.id) INTO v_link
 FROM public.bkl_event_state e LEFT JOIN public.bkl_race_settings s ON s.event_id=e.id
 WHERE e.id=p_event AND coalesce(e.app_data->>'status','') NOT IN ('deletion-pending')
 FOR SHARE OF e;
 IF v_link IS NULL OR EXISTS(
   SELECT 1 FROM public.bkl_event_state e LEFT JOIN public.bkl_race_settings s ON s.event_id=e.id
   WHERE e.id<>p_event AND coalesce(s.teams_event_id,e.id)=v_link
 ) THEN RAISE EXCEPTION 'Die Veranstaltungszuordnung ist nicht eindeutig.'; END IF;
 PERFORM 1 FROM public.teams t WHERE t.id=p_team AND t.event_id=v_link FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Team gehört nicht zu diesem BKL.'; END IF;
 IF p_action='add' THEN
   IF p_request IS NULL OR v_note IS NULL OR char_length(v_note) NOT BETWEEN 1 AND 1000 THEN
     RAISE EXCEPTION 'Eine Notiz mit höchstens 1.000 Zeichen ist erforderlich.';
   END IF;
   INSERT INTO public.admin_notes(id,event_id,team_id,note,created_by)
     VALUES(p_request,v_link,p_team,v_note,v_user)
     ON CONFLICT(id) DO NOTHING;
   SELECT * INTO v_row FROM public.admin_notes n WHERE n.id=p_request AND n.event_id=v_link
      AND n.team_id=p_team AND n.note=v_note AND n.created_by=v_user AND n.user_id IS NULL;
   IF NOT FOUND THEN RAISE EXCEPTION 'Notiz konnte nicht eindeutig gespeichert werden.'; END IF;
   RETURN jsonb_build_object('ok',true,'id',v_row.id);
 END IF;
 RETURN jsonb_build_object('ok',true,'notes',coalesce((
   SELECT jsonb_agg(jsonb_build_object('id',n.id,'note',n.note,'created_at',n.created_at) ORDER BY n.created_at DESC,n.id DESC)
   FROM (SELECT x.id,x.note,x.created_at FROM public.admin_notes x
         WHERE x.event_id=v_link AND x.team_id=p_team AND x.user_id IS NULL
         ORDER BY x.created_at DESC,x.id DESC LIMIT 100) n
 ),'[]'::jsonb));
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_orga_team_notes(uuid,uuid,text,uuid,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_orga_team_notes(uuid,uuid,text,uuid,text) TO authenticated;
