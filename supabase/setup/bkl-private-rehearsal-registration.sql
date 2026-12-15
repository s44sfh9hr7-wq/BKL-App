CREATE OR REPLACE FUNCTION bkl_team_internal.rehearsal_link_ok(p_event_id uuid,p_link uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path TO '' AS $$
 SELECT p_link = p_event_id AND EXISTS (SELECT 1 FROM public.events x WHERE x.id=p_link AND x.event_type::text='test')
    AND NOT EXISTS (SELECT 1 FROM public.bkl_race_settings s WHERE s.event_id<>p_event_id AND s.teams_event_id=p_link)
    AND NOT EXISTS (SELECT 1 FROM public.bkl_event_state e WHERE e.id=p_link AND e.id<>p_event_id)
$$;
REVOKE ALL ON FUNCTION bkl_team_internal.rehearsal_link_ok(uuid,uuid) FROM PUBLIC, anon, authenticated;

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

   IF v_team.captain_id<>v_user

      OR v_team.status<>'forming' THEN

     RAISE EXCEPTION

     'Nur Kapitän eines offenen Teams darf einreichen';

   END IF;

   SELECT count(*), count(*) FILTER (WHERE
     c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed
     AND p.id IS NOT NULL AND p.account_locked IS NOT TRUE
     AND u.email_confirmed_at IS NOT NULL
     AND extract(year FROM age(v_date,p.date_of_birth))>=v_min_age
     AND ((coalesce(v_event->>'type','regular')='test') = EXISTS (SELECT 1 FROM public.admin_memberships a
         WHERE a.user_id=m.user_id AND a.status='active' AND a.admin_role IN ('orga','master')))
   )
   INTO v_count,v_ready
   FROM public.team_members m
   LEFT JOIN public.bkl_participant_consents c ON c.event_id=p_event_id AND c.user_id=m.user_id
   LEFT JOIN public.profiles p ON p.id=m.user_id
   LEFT JOIN auth.users u ON u.id=m.user_id
   WHERE m.team_id=v_team.id AND m.event_id=v_link AND m.status='active' AND m.removed_at IS NULL;
   IF v_count NOT BETWEEN 2 AND 4 THEN RAISE EXCEPTION 'Ein Team benötigt zwei bis vier aktive Mitglieder'; END IF;
   IF v_count<>v_ready THEN RAISE EXCEPTION 'Nicht alle Mitglieder erfüllen Altersprüfung, E-Mail-Bestätigung und Pflichtbestätigungen'; END IF;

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

CREATE OR REPLACE FUNCTION public.bkl_check_participant_eligibility(p_user_id uuid, p_event_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$

DECLARE

    v_birth date;

    v_locked boolean;

    v_event jsonb;

    v_event_date date;

    v_min_age integer;

    v_age integer;

BEGIN

    -- Benutzer muss existieren.

    SELECT

        date_of_birth,

        COALESCE(account_locked, false)

    INTO

        v_birth,

        v_locked

    FROM public.profiles

    WHERE id = p_user_id;

    IF NOT FOUND THEN

        RAISE EXCEPTION

            'Benutzerprofil nicht vorhanden';

    END IF;

    -- Gesperrte Benutzer ausschließen.

    IF v_locked THEN

        RAISE EXCEPTION

            'Dieses Benutzerkonto ist gesperrt';

    END IF;

    -- Veranstaltung ermitteln.

    -- p_event_id ist die öffentliche BKL-Veranstaltungs-ID.

    SELECT app_data

    INTO v_event

    FROM public.bkl_event_state

    WHERE id = p_event_id;

    IF v_event IS NULL THEN

        RAISE EXCEPTION

            'Veranstaltung nicht gefunden';

    END IF;

    -- Existing roles are eligible only in their respective event type.
    IF (coalesce(v_event->>'type','regular')='test') IS DISTINCT FROM EXISTS (
        SELECT 1 FROM public.admin_memberships WHERE user_id=p_user_id AND status='active'
          AND admin_role IN ('orga','master')
    ) THEN
        RAISE EXCEPTION 'Teilnahme für dieses Konto nicht zulässig';
    END IF;
    IF coalesce(v_event->>'type','regular')='test' AND NOT bkl_team_internal.rehearsal_link_ok(
        p_event_id,coalesce((SELECT s.teams_event_id FROM public.bkl_race_settings s WHERE s.event_id=p_event_id),p_event_id)
    ) THEN
        RAISE EXCEPTION 'Test-BKL braucht eine eigene Teamzuordnung';
    END IF;

    -- Veranstaltungsdatum.

    v_event_date :=

        NULLIF(v_event->>'date', '')::date;

    -- Mindestalter aus Veranstaltungseinstellungen.

    v_min_age := COALESCE(

        NULLIF(v_event->>'minAge', '')::integer,

        18

    );

    -- Plausibilitätsprüfung.

    IF v_min_age < 1 OR v_min_age > 100 THEN

        RAISE EXCEPTION

            'Ungültiges Mindestalter in Veranstaltungseinstellungen';

    END IF;

    IF v_event_date IS NULL THEN

        RAISE EXCEPTION

            'Veranstaltungsdatum fehlt';

    END IF;

    IF v_birth IS NULL THEN

        RAISE EXCEPTION

            'Geburtsdatum des Teilnehmers fehlt';

    END IF;

    -- Alter am Veranstaltungstag.

    v_age := EXTRACT(

        YEAR FROM AGE(v_event_date, v_birth)

    )::integer;

    IF v_age < v_min_age THEN

        RAISE EXCEPTION

            'Mindestalter von % Jahren am Veranstaltungstag nicht erreicht',

            v_min_age;

    END IF;

    RETURN true;

END;

$function$;

CREATE OR REPLACE FUNCTION public.bkl_participant_register(p_event_id uuid, p_terms boolean, p_rules boolean, p_risks boolean, p_accuracy boolean, p_photo boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$

DECLARE

 v_user uuid:=auth.uid();

 v_data jsonb;

 v_date date;

 v_min int;

 v_birth date;

BEGIN

 IF v_user IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' THEN

   RAISE EXCEPTION 'Teilnahme nicht zulässig';

 END IF;

 IF NOT (

   coalesce(p_terms,false)

   AND coalesce(p_rules,false)

   AND coalesce(p_risks,false)

   AND coalesce(p_accuracy,false)

 ) THEN

   RAISE EXCEPTION

   'Alle Pflichtbestätigungen erforderlich';

 END IF;

 SELECT app_data

 INTO v_data

 FROM public.bkl_event_state
 WHERE id=p_event_id FOR SHARE;

 IF v_data IS NULL OR ((coalesce(v_data->>'type','regular')='test') IS DISTINCT FROM public.is_admin())
    OR bkl_registration_internal.effective_status(v_data,coalesce(
      (SELECT r.teams_event_id FROM public.bkl_race_settings r WHERE r.event_id=p_event_id),p_event_id),
      clock_timestamp())<>'registration-open' THEN

   RAISE EXCEPTION

   'Anmeldung nicht geöffnet';

 END IF;

 PERFORM public.bkl_check_participant_eligibility(v_user,p_event_id);

 v_date:=nullif(v_data->>'date','')::date;

 v_min:=coalesce(

   nullif(v_data->>'minAge','')::int,

   18

 );

 SELECT date_of_birth

 INTO v_birth

 FROM public.profiles

 WHERE id=v_user

   AND coalesce(account_locked,false)=false;

 IF v_birth IS NULL

    OR v_date IS NULL

    OR extract(year from age(v_date,v_birth))<v_min THEN

   RAISE EXCEPTION

   'Teilnahmeberechtigung fehlt';

 END IF;

 INSERT INTO public.bkl_participant_consents(

   event_id,

   user_id,

   terms_accepted,

   rules_accepted,

   risks_accepted,

   accuracy_confirmed,

   photo_consent

 )

 VALUES(

   p_event_id,

   v_user,

   true,

   true,

   true,

   true,

   coalesce(p_photo,false)

 )

 ON CONFLICT(event_id,user_id)

 DO UPDATE SET

   terms_accepted=true,

   rules_accepted=true,

   risks_accepted=true,

   accuracy_confirmed=true,

   photo_consent=excluded.photo_consent,

   accepted_at=now();

 RETURN jsonb_build_object(

   'ok',true,

   'message','Persönliche Bestätigungen gespeichert'

 );

END $function$;

CREATE OR REPLACE FUNCTION bkl_team_internal.own_overview(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  with viewer as (
    select p.id from public.profiles p
    where p.id = (select auth.uid()) and p.account_locked is not true
  ), event_scope as (
    select coalesce(s.teams_event_id,e.id) as team_event_id
    from public.bkl_event_state e
    left join public.bkl_race_settings s on s.event_id=e.id
    where e.id=p_event_id
      and e.app_data->>'status' in ('published','registration-open','registration-closed','running','completed','archived')
      and (coalesce(e.app_data->>'type','regular') <> 'test' OR (
        (SELECT public.is_admin()) AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true'
        AND bkl_team_internal.rehearsal_link_ok(p_event_id,coalesce(s.teams_event_id,e.id))
      ))
  ), chosen as (
    select t.id,t.event_id,t.name,t.status,t.captain_id,m.status as membership_status,v.id as viewer_id
    from viewer v
    cross join event_scope e
    join public.team_members m on m.event_id=e.team_event_id and m.user_id=v.id
    join public.teams t on t.id=m.team_id and t.event_id=e.team_event_id
    where m.removed_at is null and m.status in ('active','invited','requested')
    order by (m.status='active') desc, m.created_at desc, m.id
    limit 1
  )
  select jsonb_build_object('ok',true,'team',(
    select jsonb_build_object(
      'id',c.id,'name',c.name,'status',c.status,'captain_id',
      case when c.captain_id=c.viewer_id then c.viewer_id else null end,
      'membership_status',c.membership_status,'members',coalesce((
        select jsonb_agg(jsonb_build_object(
          'alias',p.alias,'status',m.status,'captain',c.captain_id=m.user_id,'self',m.user_id=c.viewer_id,
          'ready',case when c.captain_id=c.viewer_id and m.status='active' then exists(
            select 1 from public.bkl_participant_consents a
            where a.event_id=p_event_id and a.user_id=m.user_id
              and a.terms_accepted and a.rules_accepted and a.risks_accepted and a.accuracy_confirmed
          ) else null end
        ) order by (c.captain_id=m.user_id) desc, lower(p.alias), m.id)
        from public.team_members m
        join public.profiles p on p.id=m.user_id
        where c.membership_status='active'
          and m.team_id=c.id and m.event_id=c.event_id and m.removed_at is null
          and (m.status='active' or (c.captain_id=c.viewer_id and m.status in ('invited','requested')))
      ),'[]'::jsonb)
    ) from chosen c
  ));
$function$;


CREATE OR REPLACE FUNCTION bkl_team_internal.protect_rehearsal_event_type()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
 IF ((OLD.app_data->>'type' = 'test') IS TRUE) IS DISTINCT FROM ((NEW.app_data->>'type' = 'test') IS TRUE)
   AND (
     EXISTS (SELECT 1 FROM public.teams t WHERE t.event_id=OLD.id)
     OR EXISTS (SELECT 1 FROM public.bkl_race_settings s WHERE (s.event_id<>OLD.id AND s.teams_event_id=OLD.id) OR (s.event_id=OLD.id AND s.teams_event_id<>OLD.id))
     OR EXISTS (SELECT 1 FROM public.bkl_result_events r WHERE r.source_event_id=OLD.id)
   ) THEN
   RAISE EXCEPTION 'Veranstaltungsart nach Teamanmeldung oder Ergebnis nicht änderbar';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER bkl_protect_rehearsal_event_type BEFORE UPDATE OF app_data ON public.bkl_event_state
FOR EACH ROW EXECUTE FUNCTION bkl_team_internal.protect_rehearsal_event_type();

CREATE OR REPLACE FUNCTION bkl_team_internal.protect_rehearsal_team_link()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
 IF NEW.teams_event_id IS NOT NULL AND NEW.teams_event_id<>NEW.event_id AND
   (EXISTS (SELECT 1 FROM public.bkl_event_state e WHERE e.id=NEW.event_id AND e.app_data->>'type'='test')
    OR EXISTS (SELECT 1 FROM public.events e WHERE e.id=NEW.teams_event_id AND e.event_type::text='test')) THEN
   RAISE EXCEPTION 'Test-BKL dürfen ihre Teams nicht mit anderen BKL teilen';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER bkl_protect_rehearsal_team_link BEFORE INSERT OR UPDATE OF teams_event_id,event_id ON public.bkl_race_settings
FOR EACH ROW EXECUTE FUNCTION bkl_team_internal.protect_rehearsal_team_link();

CREATE OR REPLACE FUNCTION public.bkl_rehearsal_manage(p_event_id uuid,p_action text,p_team_id uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
 v_actor uuid:=auth.uid();
 v_event jsonb;
 v_team public.teams%ROWTYPE;
 v_count integer; v_ready integer;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR NOT public.is_admin()
  OR NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=v_actor AND p.account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Nur aktive Orga/Master'; END IF;
 SELECT app_data INTO v_event FROM public.bkl_event_state WHERE id=p_event_id FOR SHARE;
 IF v_event->>'type' IS DISTINCT FROM 'test' OR NOT bkl_team_internal.rehearsal_link_ok(
  p_event_id,coalesce((SELECT s.teams_event_id FROM public.bkl_race_settings s WHERE s.event_id=p_event_id),p_event_id))
 THEN RAISE EXCEPTION 'Nur ein privater Test-BKL mit eigener Teamzuordnung'; END IF;
 IF p_action='list' THEN
   RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('id',t.id,'name',t.name,'status',t.status) ORDER BY t.name,t.id)
   FROM public.teams t WHERE t.event_id=p_event_id),'[]'::jsonb);
 END IF;
 IF coalesce(v_event->>'status','draft') NOT IN ('published','registration-open','registration-closed')
 THEN RAISE EXCEPTION 'Nur vor dem Start des Probelaufs möglich'; END IF;
 SELECT * INTO v_team FROM public.teams WHERE id=p_team_id AND event_id=p_event_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Testteam nicht gefunden'; END IF;
 IF p_action='confirm' THEN
   IF v_team.status='participation_confirmed' AND v_team.participation_confirmed_at IS NOT NULL
   THEN RETURN jsonb_build_object('ok',true,'already_confirmed',true); END IF;
   IF v_team.status<>'submitted' THEN RAISE EXCEPTION 'Team muss zuerst eingereicht werden'; END IF;
   SELECT count(*),count(*) FILTER (WHERE c.terms_accepted AND c.rules_accepted AND c.risks_accepted AND c.accuracy_confirmed
      AND u.email_confirmed_at IS NOT NULL AND p.account_locked IS NOT TRUE AND p.id IS NOT NULL
      AND extract(year FROM age(nullif(v_event->>'date','')::date,p.date_of_birth))>=coalesce(nullif(v_event->>'minAge','')::int,18)
      AND EXISTS (SELECT 1 FROM public.admin_memberships a WHERE a.user_id=m.user_id AND a.status='active' AND a.admin_role IN ('orga','master')))
   INTO v_count,v_ready
   FROM public.team_members m LEFT JOIN auth.users u ON u.id=m.user_id LEFT JOIN public.profiles p ON p.id=m.user_id
   LEFT JOIN public.bkl_participant_consents c ON c.event_id=p_event_id AND c.user_id=m.user_id
   WHERE m.team_id=p_team_id AND m.event_id=p_event_id AND m.status='active' AND m.removed_at IS NULL;
   IF v_count NOT BETWEEN 2 AND 4 OR v_count<>v_ready THEN RAISE EXCEPTION 'Nicht alle Testteilnehmenden erfüllen die Voraussetzungen'; END IF;
   UPDATE public.teams SET status='participation_confirmed',participation_confirmed_at=now(),updated_at=now() WHERE id=p_team_id;
   INSERT INTO public.bkl_security_audit(actor_id,action,details) VALUES(v_actor,'rehearsal_team_confirmed',jsonb_build_object('event_id',p_event_id,'team_id',p_team_id));

 ELSE RAISE EXCEPTION 'Unbekannte Aktion';
 END IF;
 RETURN jsonb_build_object('ok',true);
END $$;
REVOKE ALL ON FUNCTION public.bkl_rehearsal_manage(uuid,text,uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.bkl_rehearsal_manage(uuid,text,uuid) TO authenticated;
