SET LOCAL lock_timeout='3s';
-- Local candidate for shared readiness semantics. Callers must get the current
-- server-owned snapshot for the exact event in their own transaction.
-- This does not grant API access, change eligibility, finalize participation,
-- update historical status, or choose legal wording/publishing workflow.
CREATE OR REPLACE FUNCTION bkl_registration_internal.consent_revision_verdict(
 p_event_id uuid, p_rehearsal boolean, p_required_flags boolean,
 p_current jsonb, p_accepted jsonb
) RETURNS text
LANGUAGE plpgsql IMMUTABLE SECURITY INVOKER SET search_path=''
AS $f$
DECLARE
 v_key text;
 v_data jsonb;
BEGIN
 IF p_event_id IS NULL OR p_rehearsal IS NULL THEN RETURN 'documents_unavailable'; END IF;
 IF p_rehearsal THEN
   RETURN CASE WHEN p_required_flags IS TRUE THEN 'complete' ELSE 'missing' END;
 END IF;
 IF jsonb_typeof(p_current) IS DISTINCT FROM 'object'
    OR (p_current->>'event_id') IS DISTINCT FROM p_event_id::text THEN
   RETURN 'documents_unavailable';
 END IF;
 FOREACH v_key IN ARRAY ARRAY['terms','privacy','rules','risks','alcohol'] LOOP
   v_data:=p_current->v_key;
   IF jsonb_typeof(v_data) IS DISTINCT FROM 'object'
      OR coalesce(jsonb_typeof(v_data->'version'),'') NOT IN ('string','number')
      OR nullif(btrim(v_data->>'version'),'') IS NULL THEN RETURN 'documents_unavailable'; END IF;
   IF v_key IN ('terms','privacy') THEN
     IF jsonb_typeof(v_data->'path') IS DISTINCT FROM 'string'
        OR (v_data->>'path') !~ ('^'||v_key||'/[a-zA-Z0-9/_-]+[.]pdf$')
        OR jsonb_typeof(v_data->'version') IS DISTINCT FROM 'number'
        OR (v_data->>'version') !~ '^[1-9][0-9]*$'
     THEN RETURN 'documents_unavailable'; END IF;
   ELSIF v_key='rules' THEN
     IF jsonb_typeof(v_data->'entries') IS DISTINCT FROM 'array' THEN RETURN 'documents_unavailable'; END IF;
     IF jsonb_array_length(v_data->'entries')=0 OR EXISTS (
       SELECT 1 FROM jsonb_array_elements(v_data->'entries') AS a(entry)
       WHERE jsonb_typeof(a.entry) IS DISTINCT FROM 'string' OR nullif(btrim(a.entry#>>'{}'),'') IS NULL
     ) THEN RETURN 'documents_unavailable'; END IF;
   ELSE
     IF jsonb_typeof(v_data->'text') IS DISTINCT FROM 'string'
        OR nullif(btrim(v_data->>'text'),'') IS NULL THEN RETURN 'documents_unavailable'; END IF;
   END IF;
 END LOOP;
 IF p_required_flags IS NOT TRUE THEN RETURN 'missing'; END IF;
 IF jsonb_typeof(p_accepted) IS DISTINCT FROM 'object'
    OR (p_accepted->>'event_id') IS DISTINCT FROM p_event_id::text THEN RETURN 'outdated'; END IF;
 FOREACH v_key IN ARRAY ARRAY['terms','privacy','rules','risks','alcohol'] LOOP
   IF (p_accepted->v_key) IS DISTINCT FROM (p_current->v_key) THEN RETURN 'outdated'; END IF;
 END LOOP;
 -- Display-only metadata such as current event name does not age a saved
 -- document acknowledgement. An event notice is a separate workflow.
 RETURN 'complete';
END;
$f$;
REVOKE ALL ON FUNCTION bkl_registration_internal.consent_revision_verdict(uuid,boolean,boolean,jsonb,jsonb)
 FROM PUBLIC,anon,authenticated;

-- Local candidate only; no approval rows or genuine declarations are provided.
-- Declaration excerpts must be deliberately sourced and approved for the exact
-- published terms object. This need not be a separate risk PDF.
CREATE TABLE bkl_registration_internal.event_consent_declarations (
 event_id uuid PRIMARY KEY REFERENCES public.bkl_event_state(id) ON DELETE CASCADE,
 terms_path text NOT NULL CHECK(terms_path ~ '^terms/[a-zA-Z0-9/_-]+[.]pdf$'),
 terms_version integer NOT NULL CHECK(terms_version>=1),
 revision integer NOT NULL CHECK(revision>=1),
 risks_text text NOT NULL CHECK(char_length(btrim(risks_text)) BETWEEN 1 AND 12000),
 alcohol_text text NOT NULL CHECK(char_length(btrim(alcohol_text)) BETWEEN 1 AND 12000)
);
ALTER TABLE bkl_registration_internal.event_consent_declarations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON bkl_registration_internal.event_consent_declarations FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION bkl_registration_internal.approved_consent_snapshot(p_event_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY INVOKER SET search_path=''
AS $f$
 SELECT jsonb_build_object(
   'event_id',e.id,'event_name',e.app_data->>'name',
   'terms',case when t.document_type is not null then jsonb_build_object('path',t.storage_path,'version',t.version) end,
   'privacy',case when p.document_type is not null then jsonb_build_object('path',p.storage_path,'version',p.version) end,
   'rules',case when jsonb_typeof(e.app_data#>'{rulesDocument,rules}')='array'
               then jsonb_build_object('version',e.app_data#>'{rulesDocument,version}','entries',e.app_data#>'{rulesDocument,rules}') end,
   'risks',case when a.event_id is not null then jsonb_build_object('version',a.revision,'text',a.risks_text) end,
   'alcohol',case when a.event_id is not null then jsonb_build_object('version',a.revision,'text',a.alcohol_text) end
 )
 FROM public.bkl_event_state e
 LEFT JOIN public.bkl_legal_documents t ON t.document_type='terms'
   AND EXISTS(SELECT 1 FROM storage.objects o WHERE o.bucket_id='bkl-legal-documents' AND o.name=t.storage_path)
 LEFT JOIN public.bkl_legal_documents p ON p.document_type='privacy'
   AND EXISTS(SELECT 1 FROM storage.objects o WHERE o.bucket_id='bkl-legal-documents' AND o.name=p.storage_path)
 LEFT JOIN bkl_registration_internal.event_consent_declarations a
   ON a.event_id=e.id AND a.terms_path=t.storage_path AND a.terms_version=t.version
 WHERE e.id=p_event_id
   AND coalesce(e.app_data->>'type','regular')='regular'
   AND e.app_data->>'status' IN ('published','registration-open','registration-closed','running')
$f$;
REVOKE ALL ON FUNCTION bkl_registration_internal.approved_consent_snapshot(uuid) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.bkl_participant_documents(p_event_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $f$
 SELECT bkl_registration_internal.approved_consent_snapshot(p_event_id)
 WHERE auth.uid() IS NOT NULL AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true'
 AND EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS NOT TRUE)
 AND public.is_admin() IS NOT TRUE
$f$;
REVOKE ALL ON FUNCTION public.bkl_participant_documents(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_participant_documents(uuid) TO authenticated;

-- Apply AFTER approved-snapshot.sql, BEFORE versioned participant release.
ALTER TABLE bkl_registration_internal.event_consent_declarations
 ADD COLUMN privacy_path text CHECK(privacy_path ~ '^privacy/[a-zA-Z0-9/_-]+[.]pdf$'),
 ADD COLUMN privacy_version integer CHECK(privacy_version>=1),
 ADD COLUMN approved_at timestamptz,
 ADD COLUMN approved_by uuid;

-- Supabase Storage API RLS only: terms/privacy are append-only for app roles.
-- UPLOAD uses random new path (upsert:false); remove from menu only deletes metadata.
-- No service-role/DB-owner claim of immutability; no direct storage row mutation.
CREATE POLICY bkl_consent_pdf_no_overwrite ON storage.objects AS RESTRICTIVE
 FOR UPDATE TO anon,authenticated
 USING (NOT(bucket_id='bkl-legal-documents' AND name ~ '^(terms|privacy)/'))
 WITH CHECK (NOT(bucket_id='bkl-legal-documents' AND name ~ '^(terms|privacy)/'));
CREATE POLICY bkl_consent_pdf_no_delete ON storage.objects AS RESTRICTIVE
 FOR DELETE TO anon,authenticated
 USING (NOT(bucket_id='bkl-legal-documents' AND name ~ '^(terms|privacy)/'));

-- Current identity reads only exact matching object metadata. Reuse approval snapshot
-- semantics but allow draft for the Master setup workflow, never for public participant.
CREATE OR REPLACE FUNCTION bkl_registration_internal.current_legal_consent_pdfs()
RETURNS jsonb LANGUAGE sql STABLE SECURITY INVOKER SET search_path=''
AS $f$
 SELECT jsonb_build_object(
   'terms',(SELECT jsonb_build_object('path',d.storage_path,'version',d.version)
        FROM public.bkl_legal_documents d JOIN storage.objects o
          ON o.bucket_id='bkl-legal-documents' AND o.name=d.storage_path
        WHERE d.document_type='terms' AND d.storage_path ~ '^terms/[a-zA-Z0-9/_-]+[.]pdf$' AND d.version>=1),
   'privacy',(SELECT jsonb_build_object('path',d.storage_path,'version',d.version)
        FROM public.bkl_legal_documents d JOIN storage.objects o
          ON o.bucket_id='bkl-legal-documents' AND o.name=d.storage_path
        WHERE d.document_type='privacy' AND d.storage_path ~ '^privacy/[a-zA-Z0-9/_-]+[.]pdf$' AND d.version>=1))
$f$;
REVOKE ALL ON FUNCTION bkl_registration_internal.current_legal_consent_pdfs() FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.bkl_master_consent_declarations(
 p_event uuid,p_expected jsonb DEFAULT NULL,p_risks text DEFAULT NULL,p_alcohol text DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_actor uuid:=auth.uid();
 v_event jsonb;
 v_docs jsonb;
 v_current bkl_registration_internal.event_consent_declarations%ROWTYPE;
 v_match boolean;
 v_write boolean:=p_expected IS NOT NULL OR p_risks IS NOT NULL OR p_alcohol IS NOT NULL;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR public.is_master() IS NOT TRUE
    OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=v_actor AND account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Keine Berechtigung.' USING ERRCODE='42501'; END IF;
 SELECT app_data INTO v_event FROM public.bkl_event_state
 WHERE id=p_event AND coalesce(app_data->>'type','regular')='regular'
   AND coalesce(app_data->>'historicalEntry','false')<>'true'
   AND app_data->>'status' IN ('draft','published','registration-open','registration-closed','running')
 FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Keine reguläre Veranstaltung ausgewählt.'; END IF;
 IF v_write AND v_event->>'status'='running' THEN RAISE EXCEPTION 'Während des BKL nicht bearbeitbar.'; END IF;
 PERFORM 1 FROM public.bkl_legal_documents WHERE document_type IN ('terms','privacy') ORDER BY document_type FOR SHARE;
 SELECT * INTO v_current FROM bkl_registration_internal.event_consent_declarations WHERE event_id=p_event FOR UPDATE;
 PERFORM 1 FROM storage.objects o JOIN public.bkl_legal_documents d ON o.name=d.storage_path
   WHERE o.bucket_id='bkl-legal-documents' AND d.document_type IN ('privacy','terms') ORDER BY o.name FOR SHARE OF o;
 v_docs:=bkl_registration_internal.current_legal_consent_pdfs();
 v_match:=coalesce(v_current.terms_path=v_docs#>>'{terms,path}'
  AND v_current.terms_version=(v_docs#>>'{terms,version}')::int
  AND v_current.privacy_path=v_docs#>>'{privacy,path}'
  AND v_current.privacy_version=(v_docs#>>'{privacy,version}')::int,false);
 IF v_write THEN
  IF v_docs->'terms'='null'::jsonb OR v_docs->'privacy'='null'::jsonb THEN
   RAISE EXCEPTION USING ERRCODE='PT409',MESSAGE='Teilnahmebedingungen und Datenschutz-PDF müssen zuerst hinterlegt werden.';
  END IF;
  IF p_expected IS DISTINCT FROM v_docs THEN
   RAISE EXCEPTION USING ERRCODE='PT409',MESSAGE='PDF-Fassungen wurden geändert. Bitte erneut prüfen.';
  END IF;
  IF p_risks IS NULL OR p_alcohol IS NULL OR char_length(btrim(p_risks)) NOT BETWEEN 1 AND 12000
      OR char_length(btrim(p_alcohol)) NOT BETWEEN 1 AND 12000
  THEN RAISE EXCEPTION 'Beide bestätigten Erklärungstexte sind erforderlich.'; END IF;
  IF NOT(v_match AND v_current.risks_text=btrim(p_risks) AND v_current.alcohol_text=btrim(p_alcohol)) THEN
   INSERT INTO bkl_registration_internal.event_consent_declarations(event_id,terms_path,terms_version,privacy_path,privacy_version,revision,risks_text,alcohol_text,approved_by,approved_at)
   VALUES(p_event,v_docs#>>'{terms,path}',(v_docs#>>'{terms,version}')::int,v_docs#>>'{privacy,path}',(v_docs#>>'{privacy,version}')::int,
      coalesce(v_current.revision,0)+1,btrim(p_risks),btrim(p_alcohol),v_actor,clock_timestamp())
   ON CONFLICT(event_id) DO UPDATE SET terms_path=excluded.terms_path,terms_version=excluded.terms_version,
    privacy_path=excluded.privacy_path,privacy_version=excluded.privacy_version,revision=excluded.revision,
    risks_text=excluded.risks_text,alcohol_text=excluded.alcohol_text,approved_by=excluded.approved_by,approved_at=excluded.approved_at
   RETURNING * INTO v_current;
  END IF;
  v_match:=true;
 END IF;
 RETURN jsonb_build_object('event_id',p_event,'event_name',v_event->>'name','documents',v_docs,
   'editable',v_event->>'status'<>'running','revision',CASE WHEN v_match THEN v_current.revision END,
   'risks',CASE WHEN v_match THEN v_current.risks_text END,'alcohol',CASE WHEN v_match THEN v_current.alcohol_text END);
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_master_consent_declarations(uuid,jsonb,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_master_consent_declarations(uuid,jsonb,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION bkl_registration_internal.approved_consent_snapshot(p_event_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY INVOKER SET search_path=''
AS $f$
 SELECT jsonb_build_object(
   'event_id',e.id,'event_name',e.app_data->>'name',
   'terms',case when t.document_type is not null then jsonb_build_object('path',t.storage_path,'version',t.version) end,
   'privacy',case when p.document_type is not null then jsonb_build_object('path',p.storage_path,'version',p.version) end,
   'rules',case when jsonb_typeof(e.app_data#>'{rulesDocument,rules}')='array'
               then jsonb_build_object('version',e.app_data#>'{rulesDocument,version}','entries',e.app_data#>'{rulesDocument,rules}') end,
   'risks',case when a.event_id is not null then jsonb_build_object('version',a.revision,'text',a.risks_text) end,
   'alcohol',case when a.event_id is not null then jsonb_build_object('version',a.revision,'text',a.alcohol_text) end
 )
 FROM public.bkl_event_state e
 LEFT JOIN public.bkl_legal_documents t ON t.document_type='terms'
   AND EXISTS(SELECT 1 FROM storage.objects o WHERE o.bucket_id='bkl-legal-documents' AND o.name=t.storage_path)
 LEFT JOIN public.bkl_legal_documents p ON p.document_type='privacy'
   AND EXISTS(SELECT 1 FROM storage.objects o WHERE o.bucket_id='bkl-legal-documents' AND o.name=p.storage_path)
 LEFT JOIN bkl_registration_internal.event_consent_declarations a
   ON a.event_id=e.id AND a.terms_path=t.storage_path AND a.terms_version=t.version
     AND a.privacy_path=p.storage_path AND a.privacy_version=p.version AND a.approved_at IS NOT NULL
 WHERE e.id=p_event_id
   AND coalesce(e.app_data->>'type','regular')='regular'
   AND e.app_data->>'status' IN ('published','registration-open','registration-closed','running')
$f$;
REVOKE ALL ON FUNCTION bkl_registration_internal.approved_consent_snapshot(uuid) FROM PUBLIC,anon,authenticated;

-- Local candidate for coordinated release; not the older risks-PDF prototype.
ALTER TABLE public.bkl_participant_consents ADD COLUMN IF NOT EXISTS accepted_documents jsonb;
ALTER FUNCTION public.bkl_participant_register(uuid,boolean,boolean,boolean,boolean,boolean)
 SET SCHEMA bkl_registration_internal;
REVOKE ALL ON FUNCTION bkl_registration_internal.bkl_participant_register(uuid,boolean,boolean,boolean,boolean,boolean)
 FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.bkl_participant_register(
 p_event_id uuid,p_terms boolean,p_rules boolean,p_risks boolean,p_accuracy boolean,p_photo boolean DEFAULT false
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
BEGIN
 IF auth.uid() IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR public.is_admin() IS NOT TRUE
 THEN RAISE EXCEPTION 'Bitte öffne die aktuelle Teilnehmeranmeldung.'; END IF;
 PERFORM 1 FROM public.bkl_event_state WHERE id=p_event_id AND app_data->>'type'='test' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Bitte öffne die aktuelle Teilnehmeranmeldung.'; END IF;
 RETURN bkl_registration_internal.bkl_participant_register(p_event_id,p_terms,p_rules,p_risks,p_accuracy,p_photo);
END;
$f$;

-- Parent event, current document entries ordered by type, declarations, then
-- exact storage-object metadata. Read current revision only after all locks.
CREATE OR REPLACE FUNCTION bkl_registration_internal.lock_regular_consent_snapshot(p_event_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $f$
BEGIN
 PERFORM 1 FROM public.bkl_event_state WHERE id=p_event_id
   AND coalesce(app_data->>'type','regular')='regular' FOR SHARE;
 IF NOT FOUND THEN RETURN NULL; END IF;
 PERFORM 1 FROM public.bkl_legal_documents d
   WHERE d.document_type IN ('privacy','terms') ORDER BY d.document_type FOR SHARE;
 PERFORM 1 FROM bkl_registration_internal.event_consent_declarations a WHERE a.event_id=p_event_id FOR SHARE;
 PERFORM 1 FROM storage.objects o JOIN public.bkl_legal_documents d ON o.name=d.storage_path
   WHERE o.bucket_id='bkl-legal-documents' AND d.document_type IN ('privacy','terms')
   ORDER BY o.name FOR SHARE OF o;
 RETURN bkl_registration_internal.approved_consent_snapshot(p_event_id);
END;
$f$;
REVOKE ALL ON FUNCTION bkl_registration_internal.lock_regular_consent_snapshot(uuid) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.bkl_participant_register_versioned(
 p_event_id uuid,p_documents jsonb,p_terms boolean,p_rules boolean,p_privacy boolean,
 p_risks boolean,p_alcohol boolean,p_accuracy boolean,p_photo boolean DEFAULT false
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_documents jsonb;
 v_result jsonb;
 v_user uuid:=auth.uid();
 v_verdict text;
BEGIN
 IF v_user IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR public.is_admin() IS TRUE
    OR NOT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=v_user AND p.account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Teilnahme nicht zulässig'; END IF;
 IF NOT (p_terms IS TRUE AND p_rules IS TRUE AND p_privacy IS TRUE AND p_risks IS TRUE
     AND p_alcohol IS TRUE AND p_accuracy IS TRUE)
 THEN RAISE EXCEPTION 'Alle Pflichtbestätigungen erforderlich'; END IF;
 v_documents:=bkl_registration_internal.lock_regular_consent_snapshot(p_event_id);
 v_verdict:=bkl_registration_internal.consent_revision_verdict(p_event_id,false,true,v_documents,p_documents);
 IF v_verdict='documents_unavailable' THEN
   RAISE EXCEPTION USING ERRCODE='PT409',MESSAGE='Teilnahmeunterlagen sind noch nicht vollständig.';
 ELSIF v_verdict<>'complete' THEN
   RAISE EXCEPTION USING ERRCODE='PT409',MESSAGE='Die Teilnahmeunterlagen haben sich geändert.';
 END IF;
 v_result:=bkl_registration_internal.bkl_participant_register(p_event_id,p_terms,p_rules,p_risks,p_accuracy,p_photo);
 UPDATE public.bkl_participant_consents c SET accepted_documents=v_documents
 WHERE c.event_id=p_event_id AND c.user_id=v_user;
 IF NOT FOUND THEN RAISE EXCEPTION 'Bestätigung konnte nicht gespeichert werden'; END IF;
 RETURN v_result;
END;
$f$;
REVOKE ALL ON FUNCTION public.bkl_participant_register(uuid,boolean,boolean,boolean,boolean,boolean),
 public.bkl_participant_register_versioned(uuid,jsonb,boolean,boolean,boolean,boolean,boolean,boolean,boolean)
 FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_participant_register(uuid,boolean,boolean,boolean,boolean,boolean),
 public.bkl_participant_register_versioned(uuid,jsonb,boolean,boolean,boolean,boolean,boolean,boolean,boolean)
 TO authenticated;

CREATE OR REPLACE FUNCTION public.bkl_participant_register_versioned(
 p_event_id uuid,p_documents jsonb,p_terms boolean,p_rules boolean,p_privacy boolean,
 p_risks boolean,p_alcohol boolean,p_accuracy boolean,p_photo boolean DEFAULT false
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_documents jsonb;
 v_result jsonb;
 v_user uuid:=auth.uid();
 v_verdict text;
 v_event jsonb;
 v_link uuid;
 v_team uuid;
 v_team_status text;
 v_renew boolean;
 v_old_documents jsonb;
 v_old_flags boolean;
BEGIN
 IF v_user IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR public.is_admin() IS TRUE
    OR NOT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=v_user AND p.account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Teilnahme nicht zulässig'; END IF;
 IF NOT (p_terms IS TRUE AND p_rules IS TRUE AND p_privacy IS TRUE AND p_risks IS TRUE
     AND p_alcohol IS TRUE AND p_accuracy IS TRUE)
 THEN RAISE EXCEPTION 'Alle Pflichtbestätigungen erforderlich'; END IF;
 -- Take the same parent -> team -> document locks as regular payment.
 SELECT e.app_data,coalesce(r.teams_event_id,e.id) INTO v_event,v_link
 FROM public.bkl_event_state e LEFT JOIN public.bkl_race_settings r ON r.event_id=e.id
 WHERE e.id=p_event_id FOR SHARE OF e;
 IF NOT FOUND OR coalesce(v_event->>'type','regular')<>'regular'
    OR coalesce(v_event->>'historicalEntry','false')='true' THEN
   RAISE EXCEPTION 'Anmeldung nicht geöffnet';
 END IF;
 v_renew:=bkl_registration_internal.effective_status(v_event,v_link,clock_timestamp())='registration-closed'
          AND v_event->>'status' IN ('published','registration-open','registration-closed');
 IF v_renew THEN
   IF EXISTS (
     SELECT 1 FROM public.bkl_event_state e
     LEFT JOIN public.bkl_race_settings r ON r.event_id=e.id
     WHERE e.id<>p_event_id AND coalesce(r.teams_event_id,e.id)=v_link
   ) THEN RAISE EXCEPTION 'Keine eindeutige Team-Zuordnung für diesen BKL'; END IF;
   SELECT t.id,t.status::text INTO v_team,v_team_status
   FROM public.teams t JOIN public.team_members m ON m.team_id=t.id AND m.event_id=t.event_id
   WHERE t.event_id=v_link AND m.user_id=v_user AND m.status='active' AND m.removed_at IS NULL
   FOR UPDATE OF t;
   IF NOT FOUND OR v_team_status NOT IN ('submitted','payment_open')
      OR (SELECT count(*) FROM public.team_members m
          WHERE m.event_id=v_link AND m.user_id=v_user AND m.status='active' AND m.removed_at IS NULL)<>1
      OR NOT EXISTS (SELECT 1 FROM public.team_members m WHERE m.team_id=v_team AND m.event_id=v_link
          AND m.user_id=v_user AND m.status='active' AND m.removed_at IS NULL)
   THEN RAISE EXCEPTION 'Anmeldung nicht geöffnet'; END IF;
   PERFORM public.bkl_check_participant_eligibility(v_user,p_event_id);
   IF NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id=v_user AND u.email_confirmed_at IS NOT NULL
       AND NOT coalesce(u.is_anonymous,false)) THEN
     RAISE EXCEPTION 'Bestätigte E-Mail-Adresse erforderlich';
   END IF;
 END IF;
 v_documents:=bkl_registration_internal.lock_regular_consent_snapshot(p_event_id);
 v_verdict:=bkl_registration_internal.consent_revision_verdict(p_event_id,false,true,v_documents,p_documents);
 IF v_verdict='documents_unavailable' THEN
   RAISE EXCEPTION USING ERRCODE='PT409',MESSAGE='Teilnahmeunterlagen sind noch nicht vollständig.';
 ELSIF v_verdict<>'complete' THEN
   RAISE EXCEPTION USING ERRCODE='PT409',MESSAGE='Die Teilnahmeunterlagen haben sich geändert.';
 END IF;
 IF v_renew THEN
   SELECT accepted_documents,terms_accepted AND rules_accepted AND risks_accepted AND accuracy_confirmed
   INTO v_old_documents,v_old_flags
   FROM public.bkl_participant_consents
   WHERE event_id=p_event_id AND user_id=v_user FOR UPDATE;
   -- No late first submission. Legacy evidence may be renewed if all four
   -- prior confirmations were already present. No changes to photo consent.
   IF NOT FOUND OR v_old_flags IS NOT TRUE THEN RAISE EXCEPTION 'Anmeldung nicht geöffnet'; END IF;
   IF bkl_registration_internal.consent_revision_verdict(p_event_id,false,true,v_documents,v_old_documents)='complete' THEN
     RETURN jsonb_build_object('ok',true,'message','Persönliche Bestätigungen sind bereits aktuell');
   END IF;
   UPDATE public.bkl_participant_consents SET accepted_at=now() WHERE event_id=p_event_id AND user_id=v_user;
   v_result:=jsonb_build_object('ok',true,'message','Persönliche Bestätigungen aktualisiert');
 ELSE
   v_result:=bkl_registration_internal.bkl_participant_register(p_event_id,p_terms,p_rules,p_risks,p_accuracy,p_photo);
 END IF;
 UPDATE public.bkl_participant_consents c SET accepted_documents=v_documents
 WHERE c.event_id=p_event_id AND c.user_id=v_user;
 IF NOT FOUND THEN RAISE EXCEPTION 'Bestätigung konnte nicht gespeichert werden'; END IF;
 RETURN v_result;
END;
$f$;

CREATE OR REPLACE FUNCTION bkl_team_internal.own_registration_status(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  viewer uuid := auth.uid();
  is_orga boolean;
  profile_locked boolean;
  birth date;
  event_data jsonb;
  linked uuid;
  is_test boolean;
  meeting_date date;
  min_age int;
  roster_status text;
  registration_state text;
  team_name text;
  personal_complete boolean := false;
  effective text;
  documents_state text;
  renewal_allowed boolean := false;
  had_personal_confirmation boolean := false;
  accepted_documents jsonb;
begin
  if viewer is null or coalesce(auth.jwt()->>'is_anonymous','false')='true' then
    return jsonb_build_object('access','not_available');
  end if;
  select p.account_locked,p.date_of_birth into profile_locked,birth
  from public.profiles p where p.id=viewer;
  if not found then return jsonb_build_object('access','profile_missing'); end if;
  if profile_locked is true then return jsonb_build_object('access','disabled'); end if;

  select e.app_data,coalesce(s.teams_event_id,e.id) into event_data,linked
  from public.bkl_event_state e left join public.bkl_race_settings s on s.event_id=e.id
  where e.id=p_event_id
    and e.app_data->>'status' in ('published','registration-open','registration-closed','running','completed','archived');
  if not found then return jsonb_build_object('access','not_available'); end if;
  is_test := coalesce(event_data->>'type','regular')='test';
  is_orga := coalesce(public.is_admin(),false);
  -- Never confirm the existence of a private event to a regular account.
  if is_test and (not is_orga or not bkl_team_internal.rehearsal_link_ok(p_event_id,linked)) then
    return jsonb_build_object('access','not_available');
  end if;
  if not is_test and is_orga then return jsonb_build_object('access','role_ineligible'); end if;
  meeting_date := nullif(event_data->>'date','')::date;
  min_age := coalesce(nullif(event_data->>'minAge','')::int,18);
  if meeting_date is null or min_age not between 1 and 100 then
    return jsonb_build_object('access','not_available');
  end if;
  if birth is null then return jsonb_build_object('access','profile_missing'); end if;
  if extract(year from age(meeting_date,birth))<min_age then return jsonb_build_object('access','underage','min_age',min_age); end if;

  select case when m.removed_at is not null then 'removed' else m.status::text end,t.status::text,t.name
    into roster_status,registration_state,team_name
  from public.team_members m
  join public.teams t on t.id=m.team_id and t.event_id=m.event_id
  where m.user_id=viewer and m.event_id=linked
  order by case when m.removed_at is not null then 0 when m.status='active' then 2 when m.status in ('requested','invited') then 1 else 0 end desc,
    m.created_at desc,m.id
  limit 1;

  select coalesce(c.terms_accepted and c.rules_accepted and c.risks_accepted and c.accuracy_confirmed,false),
         c.accepted_documents into personal_complete,accepted_documents
  from public.bkl_participant_consents c
  where c.user_id=viewer and c.event_id=p_event_id;

  personal_complete := coalesce(personal_complete,false);
  had_personal_confirmation := personal_complete;
  if not is_test and roster_status='active'
     and event_data->>'status' in ('published','registration-open','registration-closed')
     and registration_state is distinct from 'participation_confirmed' then
    documents_state := bkl_registration_internal.consent_revision_verdict(
      p_event_id,false,personal_complete,
      bkl_registration_internal.approved_consent_snapshot(p_event_id),accepted_documents);
    personal_complete := documents_state='complete';
  end if;

  effective := bkl_registration_internal.effective_status(event_data,linked,statement_timestamp());
  -- This describes only the signed-in viewer. Server save repeats all checks
  -- under locks; this status call does not authorize or mutate anything.
  renewal_allowed := coalesce(NOT is_test AND effective='registration-closed'
    AND event_data->>'status' IN ('published','registration-open','registration-closed')
    AND coalesce(event_data->>'historicalEntry','false')<>'true'
    AND roster_status='active' AND registration_state IN ('submitted','payment_open')
    AND had_personal_confirmation AND documents_state='outdated'
    AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id=viewer AND u.email_confirmed_at IS NOT NULL
      AND NOT coalesce(u.is_anonymous,false))
    AND (SELECT count(*) FROM public.team_members m WHERE m.user_id=viewer AND m.event_id=linked
      AND m.status='active' AND m.removed_at IS NULL)=1
    AND NOT EXISTS (SELECT 1 FROM public.bkl_event_state e
      LEFT JOIN public.bkl_race_settings r ON r.event_id=e.id
      WHERE e.id<>p_event_id AND coalesce(r.teams_event_id,e.id)=linked),false);
  return jsonb_build_object(
    'access','ok','renewal_allowed',renewal_allowed,'membership',roster_status,'team_status',registration_state,
    'team_name',case when roster_status in ('active','requested','invited') then team_name else null end,
    'consents_complete',personal_complete,'documents_state',documents_state,'registration_open',effective='registration-open'
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.bkl_team_action(p_event_id uuid, p_action text, p_team_id uuid DEFAULT NULL::uuid, p_team_name text DEFAULT NULL::text, p_consents jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$

DECLARE

 v_user uuid:=auth.uid();

 v_link uuid;

 v_team public.teams%ROWTYPE;

 v_member public.team_members%ROWTYPE;

 v_profile public.profiles%ROWTYPE;

 v_event jsonb;

 v_age int;

 v_date date;

 v_min_age int;

 v_count int;
 v_ready int;
 v_consent_ready int;
 v_test_consent boolean;
 v_consent_documents jsonb;

BEGIN

 IF v_user IS NULL THEN

   RAISE EXCEPTION 'Bitte anmelden';

 END IF;


 SELECT *

 INTO v_profile

 FROM public.profiles

 WHERE id=v_user

   AND coalesce(account_locked,false)=false;

 IF NOT FOUND THEN

   RAISE EXCEPTION 'Profil fehlt oder Konto gesperrt';

 END IF;

 SELECT app_data

 INTO v_event

 FROM public.bkl_event_state
 WHERE id=p_event_id FOR SHARE;

 IF v_event IS NULL THEN

   RAISE EXCEPTION 'Veranstaltung nicht vorhanden';

 END IF;

 IF (coalesce(v_event->>'type','regular')='test') IS DISTINCT FROM public.is_admin()
    OR coalesce(auth.jwt()->>'is_anonymous','false')='true' THEN
   RAISE EXCEPTION 'Teilnahme für dieses Konto nicht zulässig';
 END IF;

 v_date:=nullif(v_event->>'date','')::date;

 v_min_age:=coalesce(nullif(v_event->>'minAge','')::int,18);

 IF v_date IS NULL OR v_profile.date_of_birth IS NULL THEN

   RAISE EXCEPTION 'Veranstaltungsdatum/Geburtsdatum fehlt';

 END IF;

 v_age:=extract(year from age(v_date,v_profile.date_of_birth));

 IF v_age<v_min_age THEN

   RAISE EXCEPTION 'Mindestalter am Veranstaltungstag nicht erreicht';

 END IF;

 SELECT coalesce(teams_event_id,p_event_id)

 INTO v_link

 FROM public.bkl_race_settings

 WHERE event_id=p_event_id;

 v_link:=coalesce(v_link,p_event_id);
 IF coalesce(v_event->>'type','regular')='test' AND
    NOT bkl_team_internal.rehearsal_link_ok(p_event_id,v_link) THEN
   RAISE EXCEPTION 'Test-BKL braucht eine eigene Teamzuordnung';
 END IF;

 -- Serialise reservation of the last place; retain the event lock until commit.
 IF p_action='submit' THEN
   PERFORM pg_advisory_xact_lock(hashtextextended('bkl-registration-capacity:'||v_link::text,0));
 END IF;
 IF p_action IS DISTINCT FROM 'my_team'
    AND bkl_registration_internal.effective_status(v_event,v_link,clock_timestamp()) <> 'registration-open' THEN
   RAISE EXCEPTION 'Anmeldung für diese Veranstaltung nicht geöffnet';
 END IF;
 IF p_action='my_team' AND v_event->>'status' NOT IN
   ('published','registration-open','registration-closed','running','completed','archived') THEN
   RETURN jsonb_build_object('ok',true,'team',null);
 END IF;

 IF NOT EXISTS(

   SELECT 1

   FROM public.events

   WHERE id=v_link

 ) THEN

   RAISE EXCEPTION

   'Team-Veranstaltungszuordnung fehlt: events(id) für diesen BKL nicht vorhanden. Bitte zuerst Zuordnung einrichten.';

 END IF;

 IF p_action='my_team' THEN

   SELECT t.*

   INTO v_team

   FROM public.team_members m

   JOIN public.teams t

     ON t.id=m.team_id

   WHERE m.user_id=v_user

     AND m.event_id=v_link

     AND m.status IN ('active','invited','requested')

     AND m.removed_at IS NULL

   ORDER BY m.created_at DESC

   LIMIT 1;

   IF v_team.id IS NULL THEN

     RETURN jsonb_build_object(

       'ok',true,

       'team',null

     );

   END IF;

   RETURN jsonb_build_object(

     'ok',true,

     'team',jsonb_build_object(

       'id',v_team.id,

       'name',v_team.name,

       'status',v_team.status,

       'captain_id',v_team.captain_id,

       'membership_status',(

         SELECT status

         FROM public.team_members

         WHERE team_id=v_team.id

           AND user_id=v_user

         LIMIT 1

       )

     )

   );

 ELSIF p_action='search' THEN

   RETURN jsonb_build_object(

     'ok',true,

     'teams',coalesce((

       SELECT jsonb_agg(

         jsonb_build_object(

           'id',t.id,

           'name',t.name,

           'status',t.status

         )

       )

       FROM public.teams t

       WHERE t.event_id=v_link

         AND t.status='forming'

         AND (

           nullif(trim(p_team_name),'') IS NULL

           OR t.name ILIKE '%'||trim(p_team_name)||'%'

         )

     ),'[]'::jsonb)

   );

 ELSIF p_action NOT IN (

   'create',

   'request',

   'accept_invitation',

   'submit',

   'invite',

   'approve_request'

 ) THEN

   RAISE EXCEPTION 'Unbekannte Aktion';

 END IF;

 -- Sperre für gleichzeitige Anträge desselben Nutzers

 -- pro Veranstaltung.

 PERFORM pg_advisory_xact_lock(

   hashtextextended(

     v_link::text||':'||v_user::text,

     0

   )

 );

 IF p_action='create' THEN

   IF length(trim(coalesce(p_team_name,'')))

      NOT BETWEEN 3 AND 80 THEN

     RAISE EXCEPTION

     'Teamname muss 3–80 Zeichen enthalten';

   END IF;

   IF EXISTS(

     SELECT 1

     FROM public.team_members

     WHERE event_id=v_link

       AND user_id=v_user

       AND status IN (

         'active',

         'invited',

         'requested'

       )

       AND removed_at IS NULL

   ) THEN

     RAISE EXCEPTION

     'Bereits einem Team zugeordnet oder Anfrage offen';

   END IF;

   INSERT INTO public.teams(

     event_id,

     name,

     captain_id,

     status

   )

   VALUES(

     v_link,

     trim(p_team_name),

     v_user,

     'forming'

   )

   RETURNING * INTO v_team;

   INSERT INTO public.team_members(

     team_id,

     event_id,

     user_id,

     status,

     is_captain,

     joined_at

   )

   VALUES(

     v_team.id,

     v_link,

     v_user,

     'active',

     true,

     now()

   );

   RETURN jsonb_build_object(

     'ok',true,

     'team_id',v_team.id,

     'message','Team gegründet'

   );

 END IF;

 IF p_team_id IS NULL THEN

   RAISE EXCEPTION 'Team fehlt';

 END IF;

 SELECT *

 INTO v_team

 FROM public.teams

 WHERE id=p_team_id

   AND event_id=v_link

 FOR UPDATE;

 IF NOT FOUND THEN

   RAISE EXCEPTION 'Team nicht gefunden';

 END IF;

 IF p_action IN ('invite','approve_request','accept_invitation','request') THEN
   SELECT count(*) INTO v_count FROM public.team_members
   WHERE team_id=v_team.id AND event_id=v_link AND status='active' AND removed_at IS NULL;
   IF v_count>=4 THEN RAISE EXCEPTION 'Das Team hat bereits vier Mitglieder'; END IF;
 END IF;
 IF p_action IN ('invite','approve_request') THEN

   IF v_team.captain_id<>v_user

      OR v_team.status<>'forming' THEN

     RAISE EXCEPTION

     'Nur Kapitän eines offenen Teams';

   END IF;

   IF p_action='invite' THEN

     IF p_team_name IS NULL

        OR NOT EXISTS(

          SELECT 1

          FROM public.profiles

          WHERE alias=trim(p_team_name)

        ) THEN

       RAISE EXCEPTION

       'Registrierter Alias nicht gefunden';

     END IF;

     IF EXISTS(

       SELECT 1

       FROM public.team_members

       WHERE event_id=v_link

         AND user_id=(

           SELECT id

           FROM public.profiles

           WHERE alias=trim(p_team_name)

         )

         AND status IN (

           'active',

           'invited',

           'requested'

         )

         AND removed_at IS NULL

     ) THEN

       RAISE EXCEPTION

       'Nutzer ist bereits zugeordnet';

     END IF;

     INSERT INTO public.team_members(

       team_id,

       event_id,

       user_id,

       status,

       is_captain

     )

     VALUES(

       v_team.id,

       v_link,

       (

         SELECT id

         FROM public.profiles

         WHERE alias=trim(p_team_name)

       ),

       'invited',

       false

     )

     ON CONFLICT(team_id,user_id)

     DO UPDATE SET

       status='invited',

       removed_at=NULL;

     RETURN jsonb_build_object(

       'ok',true,

       'message','Einladung hinterlegt'

     );

   END IF;

   IF p_team_name IS NULL THEN

     RAISE EXCEPTION 'Alias fehlt';

   END IF;

   UPDATE public.team_members

   SET

     status='active',

     joined_at=now()

   WHERE team_id=v_team.id

     AND status='requested'

     AND user_id=(

       SELECT id

       FROM public.profiles

       WHERE alias=trim(p_team_name)

     );

   IF NOT FOUND THEN

     RAISE EXCEPTION

     'Keine passende Beitrittsanfrage';

   END IF;

   RETURN jsonb_build_object(

     'ok',true,

     'message','Beitrittsanfrage angenommen'

   );

 END IF;

 IF p_action='request' THEN

   IF v_team.status<>'forming' THEN

     RAISE EXCEPTION

     'Team nimmt keine Anfragen an';

   END IF;

   IF EXISTS(

     SELECT 1

     FROM public.team_members

     WHERE event_id=v_link

       AND user_id=v_user

       AND status IN (

         'active',

         'invited',

         'requested'

       )

       AND removed_at IS NULL

   ) THEN

     RAISE EXCEPTION

     'Bereits Mitglied oder Anfrage offen';

   END IF;

   INSERT INTO public.team_members(

     team_id,

     event_id,

     user_id,

     status,

     is_captain

   )

   VALUES(

     v_team.id,

     v_link,

     v_user,

     'requested',

     false

   )

   ON CONFLICT(team_id,user_id)

   DO UPDATE SET

     status='requested',

     removed_at=NULL,

     is_captain=false;

   RETURN jsonb_build_object(

     'ok',true,

     'message','Beitrittsanfrage gesendet'

   );

 ELSIF p_action='accept_invitation' THEN
   IF v_team.status<>'forming' THEN RAISE EXCEPTION 'Team ist nicht mehr offen'; END IF;

   UPDATE public.team_members

   SET

     status='active',

     joined_at=now(),

     removed_at=NULL

   WHERE team_id=v_team.id

     AND user_id=v_user

     AND status='invited'

     AND removed_at IS NULL;

   IF NOT FOUND THEN

     RAISE EXCEPTION

     'Keine Einladung vorhanden';

   END IF;

   RETURN jsonb_build_object(

     'ok',true,

     'message','Einladung angenommen'

   );

 ELSIF p_action='submit' THEN
   IF v_team.captain_id<>v_user OR v_team.status<>'forming' THEN
     RAISE EXCEPTION 'Nur Kapitän eines offenen Teams darf einreichen';
   END IF;
   v_test_consent:=coalesce(v_event->>'type','regular')='test';
   IF NOT v_test_consent THEN
     v_consent_documents:=bkl_registration_internal.lock_regular_consent_snapshot(p_event_id);
     IF bkl_registration_internal.consent_revision_verdict(p_event_id,false,true,v_consent_documents,v_consent_documents)
          IS DISTINCT FROM 'complete' THEN
       RAISE EXCEPTION 'Die Teilnahmeunterlagen für diesen BKL sind noch nicht vollständig.';
     END IF;
   END IF;
   SELECT count(*),
          count(*) FILTER (WHERE v.verdict='complete'),
          count(*) FILTER (WHERE v.verdict='complete'
            AND p.id IS NOT NULL AND p.account_locked IS NOT TRUE
            AND u.email_confirmed_at IS NOT NULL
            AND extract(year FROM age(v_date,p.date_of_birth))>=v_min_age
            AND (v_test_consent = EXISTS (
                 SELECT 1 FROM public.admin_memberships a
                 WHERE a.user_id=m.user_id AND a.status='active' AND a.admin_role IN ('orga','master'))))
   INTO v_count,v_consent_ready,v_ready
   FROM public.team_members m
   LEFT JOIN public.bkl_participant_consents c ON c.event_id=p_event_id AND c.user_id=m.user_id
   LEFT JOIN public.profiles p ON p.id=m.user_id
   LEFT JOIN auth.users u ON u.id=m.user_id
   CROSS JOIN LATERAL (
     SELECT bkl_registration_internal.consent_revision_verdict(p_event_id,v_test_consent,
       c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed,
       v_consent_documents,c.accepted_documents) AS verdict
   ) v
   WHERE m.team_id=v_team.id AND m.event_id=v_link AND m.status='active' AND m.removed_at IS NULL;
   IF v_count NOT BETWEEN 2 AND 4 THEN RAISE EXCEPTION 'Ein Team benötigt zwei bis vier aktive Mitglieder'; END IF;
   IF v_count<>v_consent_ready THEN
     IF v_test_consent THEN
       RAISE EXCEPTION 'Persönliche Anmeldung fehlt: Jedes aktive Mitglied muss unter „Mein Team → Persönliche Anmeldung“ die vier Pflichtbestätigungen selbst speichern.';
     END IF;
     RAISE EXCEPTION 'Persönliche Bestätigungen fehlen oder sind nicht mehr aktuell. Jedes aktive Mitglied prüft und speichert sie selbst unter „Mein Team → Persönliche Anmeldung“.';
   END IF;
   IF v_count<>v_ready THEN
     RAISE EXCEPTION 'Mindestens ein aktives Konto erfüllt eine Teilnahmevoraussetzung nicht. Bitte E-Mail-Bestätigung, Geburtsdatum und Kontostatus prüfen.';
   END IF;
   UPDATE public.teams

   SET

     status='submitted',

     submitted_at=now(),

     updated_at=now()

   WHERE id=v_team.id;

   RETURN jsonb_build_object(

     'ok',true,

     'message','Team zur Prüfung eingereicht'

   );

 END IF;

 RETURN jsonb_build_object('ok',false);

END $function$;

CREATE OR REPLACE FUNCTION bkl_mail_internal.regular_payment_admin(p_event_id uuid, p_team_id uuid, p_method text, p_amount numeric, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := auth.uid();
  v_event jsonb; v_link uuid; v_fee numeric; v_mode text;
  v_team public.teams%rowtype;
  v_documents jsonb; v_consented int;
  v_count int; v_ready int; v_due numeric; v_paid numeric;
  v_total numeric; v_payment uuid; v_prior public.payments%rowtype;
begin
  if v_actor is null or not public.is_admin() or exists (
    select 1 from public.profiles where id=v_actor and account_locked is true
  ) then raise exception 'Orga-Berechtigung erforderlich' using errcode='42501'; end if;

  select s.app_data, coalesce(r.teams_event_id,s.id) into v_event,v_link
    from public.bkl_event_state s left join public.bkl_race_settings r on r.event_id=s.id
    where s.id=p_event_id for share of s;
  if not found or not exists(select 1 from public.events where id=v_link) then
    raise exception 'Veranstaltung oder Team-Zuordnung fehlt';
  end if;
  if v_event->>'type' is distinct from 'regular'
     or coalesce(v_event->>'historicalEntry','false') = 'true'
     or not exists(select 1 from bkl_mail_internal.regular_booking_release b
                   where b.event_id=p_event_id and now()>=b.enabled_from and now()<b.expires_at for share)
  then raise exception 'Reguläre Zahlungsbuchung ist für diesen BKL nicht freigegeben' using errcode='42501'; end if;
  if exists (
    select 1 from public.bkl_event_state other
    left join public.bkl_race_settings r on r.event_id=other.id
    where other.id<>p_event_id and coalesce(r.teams_event_id,other.id)=v_link
  ) then raise exception 'Keine eindeutige Team-Zuordnung für diesen BKL'; end if;
  if coalesce(v_event->>'fee','') !~ '^[0-9]{1,6}(\.[0-9]{1,2})?$'
     or coalesce(v_event->>'feeMode','') not in ('person','team') then
    raise exception 'Startgeld oder Abrechnungsart fehlt in den BKL-Einstellungen';
  end if;
  v_fee := (v_event->>'fee')::numeric; v_mode := v_event->>'feeMode';

  if p_team_id is not null then
    if coalesce(v_event->>'type','regular') <> 'regular'
       or coalesce(v_event->>'status','') not in ('published','registration-open','registration-closed','running') then
      raise exception 'Für diese Veranstaltung kann keine Zahlung verbucht werden';
    end if;
    if p_request_id is null or coalesce(p_method,'') not in ('cash','paypal')
       or p_amount is null or p_amount < 0 or p_amount > 999999 or p_amount <> round(p_amount,2) then
      raise exception 'Bitte eine Zahlungsart und einen gültigen Eurobetrag angeben';
    end if;
    select * into v_team from public.teams where id=p_team_id and event_id=v_link for update;
    if not found then raise exception 'Team nicht in dieser Veranstaltung'; end if;
    select p.* into v_prior from bkl_mail_internal.payment_requests k
      join public.payments p on p.id=k.payment_id where k.request_id=p_request_id;
    if found then
      if v_prior.team_id<>p_team_id or v_prior.event_id<>v_link
        or v_prior.payment_method::text<>p_method or v_prior.paid_amount<>p_amount then
        raise exception 'Buchungsschlüssel wurde bereits verwendet';
      end if;
    elsif v_team.status in ('submitted','payment_open') then
      -- Same parent -> team -> document lock order as registration submission.
      -- Committed retries are handled above and do not revalidate or book twice.
      v_documents := bkl_registration_internal.lock_regular_consent_snapshot(p_event_id);
      if bkl_registration_internal.consent_revision_verdict(p_event_id,false,true,v_documents,v_documents)
          is distinct from 'complete' then
        raise exception 'Die Teilnahmeunterlagen für diesen BKL sind noch nicht vollständig.';
      end if;
      select count(*), count(*) filter (where v.verdict='complete'),
        count(*) filter (where v.verdict='complete'
          and not coalesce(u.is_anonymous,false) and u.email_confirmed_at is not null and nullif(u.email,'') is not null
          and p.id is not null and coalesce(p.account_locked,false)=false)
      into v_count,v_consented,v_ready
      from public.team_members m
      left join public.bkl_participant_consents c on c.event_id=p_event_id and c.user_id=m.user_id
      left join auth.users u on u.id=m.user_id
      left join public.profiles p on p.id=m.user_id
      cross join lateral (
        select bkl_registration_internal.consent_revision_verdict(p_event_id,false,
          c.terms_accepted and c.rules_accepted and c.risks_accepted and c.accuracy_confirmed,
          v_documents,c.accepted_documents) as verdict
      ) v
      where m.team_id=p_team_id and m.event_id=v_link and m.status='active' and m.removed_at is null;
      if v_count not between 2 and 4 then
        raise exception 'Ein Team benötigt zwei bis vier aktive Mitglieder';
      elsif v_count<>v_consented then
        raise exception 'Persönliche Pflichtbestätigungen fehlen oder sind nicht mehr aktuell.';
      elsif v_count<>v_ready then
        raise exception 'Es fehlen gültige Teammitglieder oder bestätigte E-Mail-Adressen';
      end if;
      v_due := v_fee * case when v_mode='person' then v_count else 1 end;
      if p_amount=0 and v_due>0 then raise exception 'Bitte den eingegangenen Betrag eintragen'; end if;
      select coalesce(sum(paid_amount),0) into v_paid from public.payments
        where team_id=p_team_id and event_id=v_link and confirmed_at is not null;
      if v_paid>=v_due and v_due>0 then
        raise exception 'Vorhandene Zahlungen bitte prüfen: Das Startgeld ist bereits gedeckt';
      end if;
      v_total := v_paid+p_amount;

      insert into public.payments(event_id,team_id,payment_method,expected_amount,paid_amount,confirmed_by,confirmed_at)
      values(v_link,p_team_id,p_method::public.payment_method,v_due,p_amount,v_actor,now()) returning id into v_payment;
      insert into bkl_mail_internal.payment_requests values(p_request_id,v_payment);
      if v_total >= v_due then
        update public.teams set status='participation_confirmed',payment_confirmed_at=now(),
          participation_confirmed_at=now(),updated_at=now() where id=p_team_id;
        insert into public.participation_approvals(event_id,team_id,approved_by,approved_at)
          values(v_link,p_team_id,v_actor,now());
        insert into bkl_mail_internal.outbox(event_id,team_id,user_id,recipient,event_name,team_name,paid_amount,rehearsal,regular_source_event_id)
          select v_link,p_team_id,m.user_id,u.email,
            coalesce(nullif(v_event->>'name',''),'Bierkistenlauf Polch'),v_team.name,v_total,false,p_event_id
          from public.team_members m join auth.users u on u.id=m.user_id
          where m.team_id=p_team_id and m.event_id=v_link and m.status='active' and m.removed_at is null;
        if not found then raise exception 'Keine Empfänger gefunden'; end if;
      else
        update public.teams set status='payment_open',updated_at=now() where id=p_team_id;
      end if;
    elsif v_team.status <> 'participation_confirmed' then
      raise exception 'Dieses Team ist nicht zur Zahlung freigegeben';
    end if;
  end if;

  return coalesce((
    select jsonb_agg(to_jsonb(d) order by d.name)
    from (
      select t.id,t.name,t.status,t.participation_confirmed_at,
        (select count(*) from public.team_members m where m.team_id=t.id and m.event_id=v_link
          and m.status='active' and m.removed_at is null) as members,
        coalesce((select p.expected_amount from public.payments p where p.team_id=t.id
          and p.event_id=v_link and t.status='participation_confirmed' order by p.created_at desc limit 1),
          v_fee * case when v_mode='team' then 1 else
            (select count(*) from public.team_members m where m.team_id=t.id and m.event_id=v_link
             and m.status='active' and m.removed_at is null) end) as expected,
        (select coalesce(sum(paid_amount),0) from public.payments p where p.team_id=t.id
          and p.event_id=v_link and p.confirmed_at is not null) as paid,
        (select count(*) from bkl_mail_internal.outbox o where o.team_id=t.id and o.sent_at is not null) as sent,
        (select count(*) from bkl_mail_internal.outbox o where o.team_id=t.id and o.sent_at is null) as pending,
        (select count(*) from bkl_mail_internal.outbox o where o.team_id=t.id
          and o.sent_at is null and o.last_error is not null) as mail_errors
      from public.teams t where t.event_id=v_link and t.status in
        ('submitted','payment_open','payment_confirmed','participation_confirmed','review_required')
        and (p_team_id is null or t.id=p_team_id)
    ) d
  ),'[]'::jsonb);
end
$function$;

-- Local candidate; run only after approved snapshot/verdict and accepted_documents.
-- A personal receipt follows the existing consent row's event/account cleanup.
-- This preserves revision metadata and inline text, not the referenced PDF bytes.
CREATE TABLE bkl_registration_internal.consent_revision_receipts (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 event_id uuid NOT NULL,
 user_id uuid NOT NULL,
 accepted_at timestamptz NOT NULL,
 documents jsonb NOT NULL,
 FOREIGN KEY (event_id,user_id) REFERENCES public.bkl_participant_consents(event_id,user_id) ON DELETE CASCADE
);
CREATE INDEX consent_revision_receipts_for_member
  ON bkl_registration_internal.consent_revision_receipts(event_id,user_id,id);
ALTER TABLE bkl_registration_internal.consent_revision_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON bkl_registration_internal.consent_revision_receipts FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION bkl_registration_internal.record_consent_revision_receipt()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $f$
DECLARE
 v_documents jsonb;
BEGIN
 IF NEW.accepted_documents IS NULL THEN
   IF TG_OP='UPDATE' AND OLD.accepted_documents IS NOT NULL THEN
     RAISE EXCEPTION 'Teilnahmefassungen können nicht ohne Löschung des Nachweises entfernt werden';
   END IF;
   RETURN NEW;
 END IF;
 IF bkl_registration_internal.consent_revision_verdict(NEW.event_id,false,
     NEW.terms_accepted AND NEW.rules_accepted AND NEW.risks_accepted AND NEW.accuracy_confirmed,
     NEW.accepted_documents,NEW.accepted_documents) IS DISTINCT FROM 'complete'
 THEN RAISE EXCEPTION 'Ungültiger Nachweis für Teilnahmefassungen'; END IF;
 v_documents:=NEW.accepted_documents - 'event_name';
 IF TG_OP='UPDATE' AND (OLD.accepted_documents - 'event_name') IS NOT DISTINCT FROM v_documents THEN
   RETURN NEW;
 END IF;
 INSERT INTO bkl_registration_internal.consent_revision_receipts(event_id,user_id,accepted_at,documents)
 VALUES(NEW.event_id,NEW.user_id,NEW.accepted_at,v_documents);
 RETURN NEW;
END;
$f$;
REVOKE ALL ON FUNCTION bkl_registration_internal.record_consent_revision_receipt() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER bkl_consent_revision_receipt
AFTER INSERT OR UPDATE OF accepted_documents ON public.bkl_participant_consents
FOR EACH ROW EXECUTE FUNCTION bkl_registration_internal.record_consent_revision_receipt();
