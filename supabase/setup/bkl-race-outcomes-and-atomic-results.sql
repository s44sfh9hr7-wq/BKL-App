
ALTER TABLE public.team_race_times
 ADD COLUMN bkl_outcome text CHECK (bkl_outcome IN ('dnf','dq')),
 ADD COLUMN bkl_outcome_reason text;

CREATE OR REPLACE FUNCTION public.bkl_race_finalize(p_event_id uuid,p_action text,p_team_id uuid DEFAULT NULL,p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
 v_actor uuid:=auth.uid();
 v_event jsonb;
 v_link uuid;
 v_result uuid;
 v_published boolean;
 v_team public.team_race_times%ROWTYPE;
 v_open integer;
 v_writes integer;
 v_now timestamptz;
BEGIN
 IF v_actor IS NULL OR coalesce(auth.jwt()->>'is_anonymous','false')='true' OR NOT public.is_admin()
  OR NOT EXISTS (SELECT 1 FROM public.profiles WHERE id=v_actor AND account_locked IS NOT TRUE)
 THEN RAISE EXCEPTION 'Nur freigeschaltete Orga/Master'; END IF;
 IF p_action='state' THEN
   SELECT app_data INTO v_event FROM public.bkl_event_state WHERE id=p_event_id;
 ELSE
   SELECT app_data INTO v_event FROM public.bkl_event_state WHERE id=p_event_id FOR UPDATE;
 END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'BKL nicht gefunden'; END IF;
 SELECT teams_event_id INTO v_link FROM public.bkl_race_settings WHERE event_id=p_event_id FOR SHARE;
 IF v_link IS NULL OR EXISTS (SELECT 1 FROM public.bkl_race_settings WHERE teams_event_id=v_link AND event_id<>p_event_id)
 THEN RAISE EXCEPTION 'Team-Veranstaltung nicht eindeutig zugeordnet'; END IF;
 IF coalesce(v_event->>'type','regular')='test'
    AND NOT bkl_team_internal.rehearsal_link_ok(p_event_id,v_link)
 THEN RAISE EXCEPTION 'Test-BKL braucht eine eigene Teamzuordnung'; END IF;
 IF p_action='state' THEN
   RETURN coalesce((
     SELECT jsonb_agg(jsonb_build_object('id',t.id,'name',t.name,'outcome',r.bkl_outcome,
         'confirmed',r.finish_confirmed_at IS NOT NULL,'reason',r.bkl_outcome_reason) ORDER BY t.name,t.id)
     FROM public.team_race_times r JOIN public.teams t ON t.id=r.team_id AND t.event_id=v_link
     WHERE r.event_id=v_link AND r.start_at IS NOT NULL
   ),'[]'::jsonb);
 END IF;
 IF p_action='close' AND v_event->>'status'='completed' THEN
   SELECT id INTO v_result FROM public.bkl_result_events WHERE source_event_id=p_event_id;
   IF v_result IS NOT NULL AND EXISTS (SELECT 1 FROM public.bkl_race_audit
       WHERE event_id=p_event_id AND action='race_completed' AND detail->>'result_id'=v_result::text)
   THEN RETURN jsonb_build_object('ok',true,'already_closed',true,'result_id',v_result); END IF;
 END IF;
 IF v_event->>'status' IS DISTINCT FROM 'running' THEN RAISE EXCEPTION 'Dieser BKL läuft nicht'; END IF;
 IF p_action IN ('dnf','dq','restore') THEN
   SELECT r.* INTO v_team FROM public.team_race_times r
      JOIN public.teams t ON t.id=r.team_id AND t.event_id=v_link
      WHERE r.event_id=v_link AND r.team_id=p_team_id AND r.start_at IS NOT NULL FOR UPDATE OF r;
   IF NOT FOUND THEN RAISE EXCEPTION 'Das Team ist bei diesem BKL nicht gestartet'; END IF;
   IF p_action='restore' AND v_team.bkl_outcome IS NULL THEN RETURN jsonb_build_object('ok',true); END IF;
   IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'Bitte einen Grund angeben (max. 300 Zeichen)'; END IF;
   IF v_team.bkl_outcome=p_action AND v_team.bkl_outcome_reason=btrim(p_reason) THEN RETURN jsonb_build_object('ok',true); END IF;
   UPDATE public.team_race_times SET bkl_outcome=nullif(p_action,'restore'),
     bkl_outcome_reason=case when p_action='restore' then null else btrim(p_reason) end, updated_at=clock_timestamp()
     WHERE id=v_team.id;
   INSERT INTO public.bkl_race_audit(event_id,team_id,actor_id,action,detail)
   VALUES(p_event_id,p_team_id,v_actor,'finish_disposition',jsonb_build_object('outcome',p_action,'reason',btrim(p_reason)));
   RETURN jsonb_build_object('ok',true);
 END IF;
 IF p_action IS DISTINCT FROM 'close' THEN RAISE EXCEPTION 'Unbekannte Aktion'; END IF;

 PERFORM 1 FROM public.team_race_times WHERE event_id=v_link AND start_at IS NOT NULL ORDER BY team_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Es ist noch kein Team gestartet'; END IF;
 SELECT count(*) INTO v_open FROM public.team_race_times r LEFT JOIN public.teams t ON t.id=r.team_id AND t.event_id=v_link
  WHERE r.event_id=v_link AND r.start_at IS NOT NULL AND (t.id IS NULL OR (
    r.bkl_outcome IS NULL AND (r.finish_confirmed_at IS NULL OR r.provisional_finish_at IS NULL
      OR r.provisional_finish_at<r.start_at OR coalesce(r.finish_source,'') NOT IN ('manual','qr'))));
 IF v_open>0 THEN RAISE EXCEPTION 'Noch % offene Teams. Zielzeit bestätigen oder Ausfall/Disqualifikation erfassen.',v_open; END IF;
 SELECT id,published INTO v_result,v_published FROM public.bkl_result_events WHERE source_event_id=p_event_id FOR UPDATE;
 IF v_result IS NOT NULL AND (v_published OR EXISTS (SELECT 1 FROM public.bkl_result_rows WHERE result_event_id=v_result))
 THEN RAISE EXCEPTION 'Für diesen BKL existiert bereits eine Ergebnisliste. Keine Ergebnisse wurden überschrieben.'; END IF;

 v_now:=clock_timestamp();
 IF v_result IS NULL THEN
   INSERT INTO public.bkl_result_events(source_event_id,title,event_date,published)
   VALUES(p_event_id,btrim(v_event->>'name'),nullif(v_event->>'date','')::date,false) RETURNING id INTO v_result;
 END IF;
 INSERT INTO public.bkl_result_rows(result_event_id,source_team_id,team_name,raw_seconds,penalty_seconds,bonus_seconds,result_status)
 SELECT v_result,t.id,t.name,CASE WHEN r.bkl_outcome IS NULL THEN floor(extract(epoch FROM r.provisional_finish_at-r.start_at))::integer ELSE 0 END,
   CASE WHEN r.bkl_outcome IS NULL THEN (SELECT coalesce(sum(p.penalty_seconds),0)::integer FROM public.team_penalties p
     WHERE p.event_id=v_link AND p.team_id=r.team_id AND p.removed_at IS NULL) ELSE 0 END,
   CASE WHEN r.bkl_outcome IS NULL THEN greatest(0,coalesce(r.bonus_seconds,0)) ELSE 0 END,
   coalesce(r.bkl_outcome,'finished')
 FROM public.team_race_times r JOIN public.teams t ON t.id=r.team_id AND t.event_id=v_link
 WHERE r.event_id=v_link AND r.start_at IS NOT NULL;
 GET DIAGNOSTICS v_writes=ROW_COUNT;
 UPDATE public.bkl_result_events SET published=true,updated_at=v_now WHERE id=v_result;
 INSERT INTO public.bkl_race_audit(event_id,actor_id,action,detail)
 VALUES(p_event_id,v_actor,'race_completed',jsonb_build_object('result_id',v_result,'teams',v_writes));
 UPDATE public.bkl_event_state SET app_data=app_data||jsonb_build_object('status','completed','actualEnd',v_now)
 WHERE id=p_event_id;
 RETURN jsonb_build_object('ok',true,'result_id',v_result,'teams',v_writes);
END $$;
REVOKE ALL ON FUNCTION public.bkl_race_finalize(uuid,text,uuid,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.bkl_race_finalize(uuid,text,uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.bkl_process_scan(p_token text)
 RETURNS TABLE(accepted boolean, message text, kind text, ref_id text, scanned_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$

DECLARE

    q public.bkl_qr_tokens%ROWTYPE;

    v_team uuid;

    v_link uuid;

    v_now timestamptz := clock_timestamp();

    v_status text;

    v_previous text;

    v_bonus integer;

    v_race public.team_race_times%ROWTYPE;

    v_prerequisite text;

BEGIN

    IF auth.uid() IS NULL THEN

        RAISE EXCEPTION 'Bitte zuerst anmelden';

    END IF;

    SELECT *

    INTO q

    FROM public.bkl_qr_tokens

    WHERE token = p_token

      AND active = true;

    IF NOT FOUND THEN

        RETURN QUERY

        SELECT false,

               'QR-Code ungültig oder deaktiviert',

               NULL::text,

               NULL::text,

               v_now;

        RETURN;

    END IF;

    SELECT teams_event_id

    INTO v_link

    FROM public.bkl_race_settings

    WHERE event_id = q.event_id;

    v_link := coalesce(v_link, q.event_id);

    SELECT coalesce(app_data->>'status', '')

    INTO v_status

    FROM public.bkl_event_state

    WHERE id = q.event_id FOR SHARE;

    IF v_status <> 'running' THEN

        RETURN QUERY

        SELECT false,

               'Dieser BKL läuft nicht',

               q.kind,

               q.ref_id,

               v_now;

        RETURN;

    END IF;

    -- Nur bestätigte Teams und aktive Mitglieder

    SELECT tm.team_id

    INTO v_team

    FROM public.team_members tm

    JOIN public.teams t

      ON t.id = tm.team_id

    WHERE tm.user_id = auth.uid()

      AND tm.removed_at IS NULL

      AND tm.status = 'active'

      AND t.status = 'participation_confirmed'

      AND t.participation_confirmed_at IS NOT NULL

      AND t.event_id = v_link

    LIMIT 1;

    IF v_team IS NULL THEN

        RETURN QUERY

        SELECT false,

               'Keine bestätigte aktive Teamteilnahme für diesen BKL',

               q.kind,

               q.ref_id,

               v_now;

        RETURN;

    END IF;

    -- Rennzeit des Teams sperren

    SELECT *

    INTO v_race

    FROM public.team_race_times

    WHERE event_id = v_link

      AND team_id = v_team

    FOR UPDATE;

    IF NOT FOUND

       OR v_race.bkl_outcome IS NOT NULL
       OR v_race.start_at IS NULL

       OR v_race.start_at > v_now THEN

        RETURN QUERY

        SELECT false,

               'Dein Team ist noch nicht gestartet',

               q.kind,

               q.ref_id,

               v_now;

        RETURN;

    END IF;

    IF v_race.provisional_finish_at IS NOT NULL THEN

        RETURN QUERY

        SELECT false,

               'Dein Team ist bereits im Ziel',

               q.kind,

               q.ref_id,

               v_now;

        RETURN;

    END IF;

    -- Doppelte Teamwertungen verhindern

    IF EXISTS (

        SELECT 1

        FROM public.bkl_qr_scans s

        WHERE s.event_id = q.event_id

          AND s.team_id = v_team

          AND s.kind = q.kind

          AND s.ref_id = q.ref_id

          AND s.accepted

    ) THEN

        RETURN QUERY

        SELECT false,

               'Bereits gültig gescannt',

               q.kind,

               q.ref_id,

               v_now;

        RETURN;

    END IF;

    -- Checkpoints in festgelegter Reihenfolge

    IF q.kind = 'checkpoint' THEN

        IF q.sequence_no IS NULL

           OR q.sequence_no < 1 THEN

            RETURN QUERY

            SELECT false,

                   'Checkpoint ohne gültige Reihenfolge',

                   q.kind,

                   q.ref_id,

                   v_now;

            RETURN;

        END IF;

        IF (

            SELECT count(*)

            FROM public.bkl_qr_tokens c

            WHERE c.event_id = q.event_id

              AND c.kind = 'checkpoint'

              AND c.active

              AND c.sequence_no = q.sequence_no

        ) <> 1 THEN

            RETURN QUERY

            SELECT false,

                   'Checkpoint-Reihenfolge ist nicht eindeutig',

                   q.kind,

                   q.ref_id,

                   v_now;

            RETURN;

        END IF;

        IF q.sequence_no > 1 THEN

            SELECT p.ref_id

            INTO v_previous

            FROM public.bkl_qr_tokens p

            WHERE p.event_id = q.event_id

              AND p.kind = 'checkpoint'

              AND p.sequence_no = q.sequence_no - 1

              AND p.active

            LIMIT 1;

            IF v_previous IS NULL

               OR NOT EXISTS (

                   SELECT 1

                   FROM public.bkl_qr_scans s

                   WHERE s.event_id = q.event_id

                     AND s.team_id = v_team

                     AND s.kind = 'checkpoint'

                     AND s.ref_id = v_previous

                     AND s.accepted

               ) THEN

                RETURN QUERY

                SELECT false,

                       'Vorherigen Checkpoint zuerst scannen',

                       q.kind,

                       q.ref_id,

                       v_now;

                RETURN;

            END IF;

        END IF;

    END IF;

    -- Bonusstationen und Voraussetzungen

    IF q.kind = 'bonus' THEN

        -- Bestehende Quizlogik beibehalten

        IF EXISTS (

            SELECT 1

            FROM public.bonus_quizzes z

            WHERE z.bonus_station_id::text = q.ref_id

        ) THEN

            RETURN QUERY

            SELECT false,

                   'QUIZ_START',

                   q.kind,

                   q.ref_id,

                   v_now;

            RETURN;

        END IF;

        v_prerequisite := nullif(q.prerequisite_ref_id, '');

        IF EXISTS (

            SELECT 1

            FROM public.bonus_stations bs

            WHERE bs.id::text = q.ref_id

              AND bs.event_id = q.event_id

              AND bs.prerequisite_checkpoint_id IS NOT NULL

        ) THEN

            SELECT c.ref_id

            INTO v_prerequisite

            FROM public.bonus_stations bs

            JOIN public.bkl_qr_tokens c

              ON c.event_id = bs.event_id

             AND c.kind = 'checkpoint'

             AND c.active

             AND c.ref_id = bs.prerequisite_checkpoint_id::text

            WHERE bs.id::text = q.ref_id

              AND bs.event_id = q.event_id

            LIMIT 1;

            IF v_prerequisite IS NULL THEN

                RETURN QUERY

                SELECT false,

                       'Bonus-Voraussetzung nicht korrekt zugeordnet',

                       q.kind,

                       q.ref_id,

                       v_now;

                RETURN;

            END IF;

        END IF;

        IF v_prerequisite IS NOT NULL

           AND NOT EXISTS (

               SELECT 1

               FROM public.bkl_qr_scans s

               WHERE s.event_id = q.event_id

                 AND s.team_id = v_team

                 AND s.kind = 'checkpoint'

                 AND s.ref_id = v_prerequisite

                 AND s.accepted

           ) THEN

            RETURN QUERY

            SELECT false,

                   'Voraussetzung der Bonusstation nicht erfüllt',

                   q.kind,

                   q.ref_id,

                   v_now;

            RETURN;

        END IF;

    END IF;

    -- Ziel erst nach allen Checkpoints

    IF q.kind IN ('target', 'finish', 'ziel')

       AND EXISTS (

           SELECT 1

           FROM public.bkl_qr_tokens c

           WHERE c.event_id = q.event_id

             AND c.kind = 'checkpoint'

             AND c.active

             AND NOT EXISTS (

                 SELECT 1

                 FROM public.bkl_qr_scans s

                 WHERE s.event_id = q.event_id

                   AND s.team_id = v_team

                   AND s.kind = 'checkpoint'

                   AND s.ref_id = c.ref_id

                   AND s.accepted

             )

       ) THEN

        RETURN QUERY

        SELECT false,

               'Noch nicht alle Checkpoints absolviert',

               q.kind,

               q.ref_id,

               v_now;

        RETURN;

    END IF;

    IF q.kind NOT IN (

        'checkpoint',

        'bonus',

        'target',

        'finish',

        'ziel'

    ) THEN

        RETURN QUERY

        SELECT false,

               'Unbekannter QR-Code-Typ',

               q.kind,

               q.ref_id,

               v_now;

        RETURN;

    END IF;

    -- Gültigen Scan speichern

    INSERT INTO public.bkl_qr_scans (

        event_id,

        token,

        user_id,

        team_id,

        kind,

        ref_id,

        scanned_at,

        accepted,

        message

    )

    VALUES (

        q.event_id,

        p_token,

        auth.uid(),

        v_team,

        q.kind,

        q.ref_id,

        v_now,

        true,

        'gültig'

    );

    -- Bonussekunden gutschreiben

    IF q.kind = 'bonus' THEN

        SELECT greatest(

            0,

            coalesce(bs.bonus_seconds, 0)

        )

        INTO v_bonus

        FROM public.bonus_stations bs

        WHERE bs.event_id = q.event_id

          AND bs.id::text = q.ref_id

          AND bs.is_active

        LIMIT 1;

        v_bonus := coalesce(v_bonus, 0);

        IF v_bonus > 0 THEN

            UPDATE public.team_race_times

            SET bonus_seconds =

                    coalesce(bonus_seconds, 0) + v_bonus,

                updated_at = v_now

            WHERE event_id = v_link

              AND team_id = v_team;

        END IF;

    END IF;

    -- Zieleinlauf speichern

    IF q.kind IN ('target', 'finish', 'ziel') THEN

        UPDATE public.team_race_times

        SET provisional_finish_at = v_now,

            finish_source = 'qr',

            updated_at = v_now

        WHERE event_id = v_link

          AND team_id = v_team

          AND provisional_finish_at IS NULL;

    END IF;

    RETURN QUERY

    SELECT true,

           CASE

               WHEN q.kind = 'bonus'

                   THEN 'Bonusstation erfasst: '

                        || v_bonus

                        || ' Bonussekunden'

               WHEN q.kind = 'checkpoint'

                   THEN 'Checkpoint gültig erfasst'

               ELSE 'Ziel gültig erfasst'

           END,

           q.kind,

           q.ref_id,

           v_now;

END;

$function$;

CREATE OR REPLACE FUNCTION public.bkl_race_confirm_finish(p_event_id uuid, p_team_id uuid, p_recorded_finish timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_actor uuid := auth.uid();
 v_status text;
 v_link uuid;
 v_race public.team_race_times%rowtype;
 v_confirmed timestamptz;
begin
 if v_actor is null or not public.is_admin()
   or exists(select 1 from public.profiles where id=v_actor and account_locked is true) then
   raise exception 'Nur freigeschaltete Orga/Master';
 end if;
 select app_data->>'status' into v_status
 from public.bkl_event_state where id=p_event_id for share;
 if v_status is distinct from 'running' then raise exception 'Dieser BKL läuft nicht'; end if;

 select teams_event_id into v_link from public.bkl_race_settings
 where event_id=p_event_id for share;
 if v_link is null then raise exception 'Team-Veranstaltung nicht zugeordnet'; end if;
 if exists(select 1 from public.bkl_race_settings where teams_event_id=v_link and event_id<>p_event_id) then
   raise exception 'Team-Veranstaltung nicht eindeutig zugeordnet';
 end if;
 perform 1 from public.teams where id=p_team_id and event_id=v_link
   and status='participation_confirmed' and participation_confirmed_at is not null for share;
 if not found then raise exception 'Team ist diesem BKL nicht als bestätigt zugeordnet'; end if;

 select * into v_race from public.team_race_times where event_id=v_link and team_id=p_team_id for update;
 if found and v_race.bkl_outcome is not null then raise exception 'Team ist als Ausfall oder disqualifiziert erfasst'; end if;
 if not found or v_race.start_at is null or v_race.provisional_finish_at is null
   or v_race.provisional_finish_at<v_race.start_at
   or v_race.finish_source is null or v_race.finish_source not in ('qr','manual') then
   raise exception 'Keine gültige Zielzeit vorhanden';
 end if;
 if p_recorded_finish is distinct from v_race.provisional_finish_at then
   raise exception 'Zielzeit hat sich geändert. Bitte neu laden und erneut prüfen';
 end if;
 if v_race.finish_confirmed_at is not null then
   return jsonb_build_object('ok',true,'already_confirmed',true,
     'finish_at',v_race.provisional_finish_at,'confirmed_at',v_race.finish_confirmed_at);
 end if;
 v_confirmed:=clock_timestamp();
 update public.team_race_times set finish_confirmed_at=v_confirmed,finish_confirmed_by=v_actor
 where event_id=v_link and team_id=p_team_id;
 insert into public.bkl_race_audit(event_id,team_id,actor_id,action,detail)
 values(p_event_id,p_team_id,v_actor,'finish_confirmed',
        jsonb_build_object('finish_at',v_race.provisional_finish_at,'source',v_race.finish_source));
 return jsonb_build_object('ok',true,'already_confirmed',false,
   'finish_at',v_race.provisional_finish_at,'confirmed_at',v_confirmed);
end
$function$;

CREATE OR REPLACE FUNCTION public.bkl_quiz_start(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$

DECLARE

    q public.bkl_qr_tokens%ROWTYPE;

    bs public.bonus_stations%ROWTYPE;

    z public.bonus_quizzes%ROWTYPE;

    v_link uuid;

    v_team uuid;

    v_race public.team_race_times%ROWTYPE;

    v_attempt uuid;

    v_now timestamptz := clock_timestamp();

BEGIN

    IF auth.uid() IS NULL THEN

        RAISE EXCEPTION 'Bitte anmelden';

    END IF;

    SELECT *

    INTO q

    FROM public.bkl_qr_tokens

    WHERE token = p_token

      AND active

      AND kind = 'bonus';

    IF NOT FOUND THEN

        RAISE EXCEPTION 'Ungültiger Bonus-QR';

    END IF;

    SELECT *

    INTO bs

    FROM public.bonus_stations

    WHERE id::text = q.ref_id

      AND event_id = q.event_id

      AND is_active;

    IF NOT FOUND THEN

        RAISE EXCEPTION 'Bonusstation nicht aktiv';

    END IF;

    SELECT *

    INTO z

    FROM public.bonus_quizzes

    WHERE bonus_station_id = bs.id;

    IF NOT FOUND THEN

        RAISE EXCEPTION 'Quiz fehlt';

    END IF;

    IF NOT EXISTS (

        SELECT 1

        FROM public.bkl_event_state

        WHERE id = q.event_id

          AND app_data->>'status' = 'running'
        FOR SHARE

    ) THEN

        RAISE EXCEPTION 'BKL läuft nicht';

    END IF;

    SELECT coalesce(teams_event_id, q.event_id)

    INTO v_link

    FROM public.bkl_race_settings

    WHERE event_id = q.event_id;

    v_link := coalesce(v_link, q.event_id);

    SELECT t.id

    INTO v_team

    FROM public.team_members m

    JOIN public.teams t

      ON t.id = m.team_id

    WHERE m.user_id = auth.uid()

      AND m.removed_at IS NULL

      AND m.status = 'active'

      AND t.status = 'participation_confirmed'

      AND t.participation_confirmed_at IS NOT NULL

      AND t.event_id = v_link

    LIMIT 1;

    IF v_team IS NULL THEN

        RAISE EXCEPTION 'Team nicht freigegeben';

    END IF;

    SELECT *

    INTO v_race

    FROM public.team_race_times

    WHERE event_id = v_link

      AND team_id = v_team

    FOR UPDATE;

    IF NOT FOUND

       OR v_race.bkl_outcome IS NOT NULL
       OR v_race.start_at IS NULL

       OR v_race.start_at > v_now

       OR v_race.provisional_finish_at IS NOT NULL THEN

        RAISE EXCEPTION 'Team nicht im Rennen';

    END IF;

    IF nullif(q.prerequisite_ref_id, '') IS NOT NULL

       AND NOT EXISTS (

           SELECT 1

           FROM public.bkl_qr_scans

           WHERE event_id = q.event_id

             AND team_id = v_team

             AND kind = 'checkpoint'

             AND ref_id = q.prerequisite_ref_id

             AND accepted

       ) THEN

        RAISE EXCEPTION 'Vorheriger Checkpoint fehlt';

    END IF;

    IF EXISTS (

        SELECT 1

        FROM public.bkl_qr_scans

        WHERE event_id = q.event_id

          AND team_id = v_team

          AND kind = 'bonus'

          AND ref_id = q.ref_id

          AND accepted

    ) THEN

        RAISE EXCEPTION 'Bonus bereits erhalten';

    END IF;

    PERFORM 1

    FROM public.bonus_stations

    WHERE id = bs.id

    FOR UPDATE;

    IF EXISTS (

        SELECT 1

        FROM public.bonus_attempts

        WHERE event_id = q.event_id

          AND team_id = v_team

          AND bonus_station_id = bs.id

    ) THEN

        RAISE EXCEPTION 'Quizversuch bereits verwendet';

    END IF;

    v_attempt := gen_random_uuid();

    INSERT INTO public.bonus_attempts (

        id,

        event_id,

        team_id,

        bonus_station_id,

        scanned_by,

        started_at,

        time_limit_snapshot_seconds

    )

    VALUES (

        v_attempt,

        q.event_id,

        v_team,

        bs.id,

        auth.uid(),

        clock_timestamp(),

        coalesce(z.time_limit_seconds, 30)

    );

    RETURN jsonb_build_object(

        'attempt_id', v_attempt,

        'question', z.question,

        'answers', jsonb_build_array(

            z.answer_1,

            z.answer_2,

            z.answer_3

        ),

        'seconds_remaining', coalesce(z.time_limit_seconds, 30)

    );

END;

$function$;

CREATE OR REPLACE FUNCTION public.bkl_quiz_answer(p_attempt_id uuid, p_answer integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$

DECLARE

    a public.bonus_attempts%ROWTYPE;

    z public.bonus_quizzes%ROWTYPE;

    bs public.bonus_stations%ROWTYPE;

    v_link uuid;

    v_team uuid;

    v_token text;

    v_now timestamptz := clock_timestamp();

    v_correct boolean;

    v_award int;

BEGIN

    IF auth.uid() IS NULL THEN

        RAISE EXCEPTION 'Bitte anmelden';

    END IF;

    SELECT * INTO a FROM public.bonus_attempts WHERE id = p_attempt_id;

    IF NOT FOUND THEN

        RAISE EXCEPTION 'Versuch nicht gefunden';

    END IF;

    SELECT coalesce(teams_event_id, a.event_id)

    INTO v_link

    FROM public.bkl_race_settings

    WHERE event_id = a.event_id;

    v_link := coalesce(v_link, a.event_id);

    SELECT t.id

    INTO v_team

    FROM public.team_members m

    JOIN public.teams t

      ON t.id = m.team_id

    WHERE m.user_id = auth.uid()

      AND m.removed_at IS NULL

      AND m.status = 'active'

      AND t.status = 'participation_confirmed'

      AND t.participation_confirmed_at IS NOT NULL

      AND t.event_id = v_link

    LIMIT 1;

    IF v_team IS DISTINCT FROM a.team_id THEN

        RAISE EXCEPTION 'Fremder Quizversuch';

    END IF;


    SELECT *

    INTO bs

    FROM public.bonus_stations

    WHERE id = a.bonus_station_id

      AND event_id = a.event_id

      AND is_active;

    SELECT *

    INTO z

    FROM public.bonus_quizzes

    WHERE bonus_station_id = a.bonus_station_id;

    IF bs.id IS NULL OR z.id IS NULL THEN

        RAISE EXCEPTION 'Quizstation nicht verfügbar';

    END IF;

    IF NOT EXISTS (

        SELECT 1

        FROM public.bkl_event_state

        WHERE id = a.event_id

          AND app_data->>'status' = 'running'
        FOR SHARE

    ) THEN

        RAISE EXCEPTION 'BKL nicht aktiv';

    END IF;

    IF NOT EXISTS (

        SELECT 1

        FROM public.team_race_times

        WHERE event_id = v_link

          AND team_id = v_team

          AND start_at <= v_now

          AND provisional_finish_at IS NULL
          AND bkl_outcome IS NULL
        FOR UPDATE
    ) THEN

        RAISE EXCEPTION 'Team nicht im Rennen';

    END IF;

    SELECT * INTO a FROM public.bonus_attempts WHERE id=p_attempt_id AND team_id=v_team FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Versuch nicht gefunden'; END IF;
    IF a.answered_at IS NOT NULL OR a.timed_out THEN
      RETURN jsonb_build_object('ok',false,'message','Versuch bereits abgeschlossen');
    END IF;

    IF p_answer IS NULL

       OR p_answer NOT BETWEEN 1 AND 3

       OR v_now > a.started_at + make_interval(

           secs => coalesce(

               a.time_limit_snapshot_seconds,

               z.time_limit_seconds,

               30

           )

       ) THEN

        UPDATE public.bonus_attempts

        SET answered_at = v_now,

            timed_out = true,

            is_correct = false,

            bonus_awarded_seconds = 0

        WHERE id = a.id;

        RETURN jsonb_build_object(

            'ok', false,

            'message', 'Zeit abgelaufen – keine Bonuszeit'

        );

    END IF;

    v_correct := p_answer = z.correct_answer;

    v_award := CASE

        WHEN v_correct THEN greatest(

            0,

            coalesce(bs.bonus_seconds, 0)

        )

        ELSE 0

    END;

    UPDATE public.bonus_attempts

    SET answered_at = v_now,

        selected_answer = p_answer,

        is_correct = v_correct,

        bonus_awarded_seconds = v_award,

        timed_out = false

    WHERE id = a.id;

    IF v_correct THEN

        SELECT token

        INTO v_token

        FROM public.bkl_qr_tokens

        WHERE event_id = a.event_id

          AND kind = 'bonus'

          AND ref_id = a.bonus_station_id::text

          AND active

        LIMIT 1;

        IF v_token IS NULL THEN

            RAISE EXCEPTION 'Bonus-QR nicht mehr aktiv';

        END IF;

        INSERT INTO public.bkl_qr_scans (

            event_id,

            token,

            user_id,

            team_id,

            kind,

            ref_id,

            scanned_at,

            accepted,

            message

        )

        VALUES (

            a.event_id,

            v_token,

            auth.uid(),

            v_team,

            'bonus',

            a.bonus_station_id::text,

            v_now,

            true,

            'Quiz richtig'

        );

        UPDATE public.team_race_times

        SET bonus_seconds = coalesce(bonus_seconds, 0) + v_award,

            updated_at = v_now

        WHERE event_id = v_link

          AND team_id = v_team;

    END IF;

    RETURN jsonb_build_object(

        'ok', v_correct,

        'message',

        CASE

            WHEN v_correct THEN

                'Herzlichen Glückwunsch! ' ||

                v_award ||

                ' Bonussekunden für euer Team!'

            ELSE

                'Leider falsch – keine Bonuszeit'

        END

    );

END;

$function$;

CREATE OR REPLACE FUNCTION public.bkl_race_manual_finish(p_event_id uuid, p_team_id uuid, p_reason text, p_local_finish timestamp without time zone DEFAULT NULL::timestamp without time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := auth.uid();
  v_link uuid;
  v_status text;
  v_now timestamptz;
  v_finish timestamptz;
  v_reason text := regexp_replace(coalesce(p_reason,''), '^[[:space:]]+|[[:space:]]+$', '', 'g');
begin
  if v_actor is null or not public.is_admin()
    or exists (select 1 from public.profiles where id=v_actor and account_locked is true) then
    raise exception 'Nur freigeschaltete Orga/Master';
  end if;
  if char_length(v_reason) not between 1 and 500 then
    raise exception 'Bitte eine Begründung mit 1 bis 500 Zeichen angeben';
  end if;

  select app_data->>'status' into v_status
    from public.bkl_event_state where id=p_event_id for share;
  if v_status is distinct from 'running' then raise exception 'Dieser BKL läuft nicht'; end if;

  select teams_event_id into v_link
    from public.bkl_race_settings where event_id=p_event_id for share;
  if v_link is null then raise exception 'Team-Veranstaltung nicht zugeordnet'; end if;
  perform 1 from public.teams
    where event_id=v_link and id=p_team_id and status='participation_confirmed' for share;
  if not found then raise exception 'Team ist diesem BKL nicht als bestätigt zugeordnet'; end if;

  v_now := clock_timestamp();
  v_finish := v_now;
  if p_local_finish is not null then
    if not isfinite(p_local_finish) then raise exception 'Ungültige Zielzeit'; end if;
    v_finish := p_local_finish at time zone 'Europe/Berlin';
    if (v_finish at time zone 'Europe/Berlin') <> p_local_finish
       or ((v_finish - interval '1 hour') at time zone 'Europe/Berlin') = p_local_finish
       or ((v_finish + interval '1 hour') at time zone 'Europe/Berlin') = p_local_finish then
      raise exception 'Zielzeit ist wegen der Zeitumstellung ungültig oder mehrdeutig';
    end if;
  end if;
  if v_finish > v_now then raise exception 'Die Zielzeit liegt in der Zukunft'; end if;

  update public.team_race_times
    set provisional_finish_at=v_finish, finish_source='manual',
        manual_finish_reason=v_reason, manual_finish_by=v_actor, updated_at=v_now
    where event_id=v_link and team_id=p_team_id and start_at <= v_finish
      and provisional_finish_at is null and finish_confirmed_at is null and bkl_outcome is null;
  if not found then
    raise exception 'Zielzeit liegt vor dem Start, Team nicht gestartet oder Zielzeit bereits vorhanden';
  end if;
  insert into public.bkl_race_audit(event_id,team_id,actor_id,action,detail)
    values(p_event_id,p_team_id,v_actor,'manual_finish',
           jsonb_build_object('finish_at',v_finish,'recorded_at',v_now,'reason',v_reason));
  return jsonb_build_object('ok',true,'finish_at',v_finish);
end;
$function$;
