BEGIN;

-- Keep earlier patches and skip deployment if the installed contracts changed.
DO $precondition$
BEGIN
  IF md5(pg_get_functiondef('public.bkl_process_scan(text)'::regprocedure)) IS DISTINCT FROM '8cda06c78b072b669449c328efbbc644' THEN
    RAISE EXCEPTION 'Scoring function has changed: bkl_process_scan';
  END IF;
  IF md5(pg_get_functiondef('public.bkl_quiz_answer(uuid,integer)'::regprocedure)) IS DISTINCT FROM '322c703e541dcf281b68e0388a3081dc' THEN
    RAISE EXCEPTION 'Scoring function has changed: bkl_quiz_answer';
  END IF;
  IF md5(pg_get_functiondef('public.bkl_quiz_preview(text)'::regprocedure)) IS DISTINCT FROM 'fe14b7e45a4fdcd8bae1540bbf18d070' THEN
    RAISE EXCEPTION 'Scoring function has changed: bkl_quiz_preview';
  END IF;
  IF md5(pg_get_functiondef('public.bkl_quiz_start(text)'::regprocedure)) IS DISTINCT FROM 'c9f677d1104b01a35d4fcfb45abad435' THEN
    RAISE EXCEPTION 'Scoring function has changed: bkl_quiz_start';
  END IF;
END;
$precondition$;

CREATE FUNCTION bkl_team_internal.scoring_event_allowed(p_event uuid,p_link uuid)
RETURNS boolean
LANGUAGE sql STABLE SET search_path=''
AS $guard$
 SELECT auth.uid() IS NOT NULL
   AND coalesce(auth.jwt()->>'is_anonymous','false')<>'true'
   AND EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.account_locked IS NOT TRUE)
   AND EXISTS (
     SELECT 1
     FROM public.bkl_event_state e
     LEFT JOIN public.bkl_race_settings s ON s.event_id=e.id
     JOIN public.events x ON x.id=p_link AND x.id=coalesce(s.teams_event_id,e.id)
     WHERE e.id=p_event AND e.app_data->>'status'='running'
       AND (
         (e.app_data->>'type'='test' AND public.is_admin()
             AND bkl_team_internal.rehearsal_link_ok(e.id,p_link))
         OR (coalesce(e.app_data->>'type','regular')='regular' AND x.event_type::text='regular'
           AND NOT EXISTS (
             SELECT 1 FROM public.bkl_event_state other
             LEFT JOIN public.bkl_race_settings mapping ON mapping.event_id=other.id
             WHERE other.id<>e.id AND coalesce(mapping.teams_event_id,other.id)=p_link
           ))
       )
   )
$guard$;
REVOKE ALL ON FUNCTION bkl_team_internal.scoring_event_allowed(uuid,uuid) FROM PUBLIC,anon,authenticated;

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
      AND tm.event_id = v_link
      AND bkl_team_internal.scoring_event_allowed(q.event_id,v_link)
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
               NULL::text,
               NULL::text,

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

$function$
;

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
      AND m.event_id = v_link
      AND bkl_team_internal.scoring_event_allowed(a.event_id,v_link)
      AND m.removed_at IS NULL

      AND m.status = 'active'

      AND t.status = 'participation_confirmed'

      AND t.participation_confirmed_at IS NOT NULL

      AND t.event_id = v_link

    LIMIT 1;

    IF v_team IS NULL OR v_team IS DISTINCT FROM a.team_id THEN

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

$function$
;

CREATE OR REPLACE FUNCTION public.bkl_quiz_preview(p_token text)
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

        RETURN jsonb_build_object(

            'ok', false,

            'message', 'QR-Code ungültig'

        );

    END IF;

    SELECT *

    INTO bs

    FROM public.bonus_stations

    WHERE id::text = q.ref_id

      AND event_id = q.event_id

      AND is_active;

    SELECT *

    INTO z

    FROM public.bonus_quizzes

    WHERE bonus_station_id = bs.id;

    IF bs.id IS NULL OR z.id IS NULL THEN

        RETURN jsonb_build_object(

            'ok', false,

            'message', 'Quizstation nicht verfügbar'

        );

    END IF;

    IF NOT EXISTS (

        SELECT 1

        FROM public.bkl_event_state

        WHERE id = q.event_id

          AND app_data->>'status' = 'running'

    ) THEN

        RETURN jsonb_build_object(

            'ok', false,

            'message', 'BKL läuft nicht'

        );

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
      AND m.event_id = v_link
      AND bkl_team_internal.scoring_event_allowed(q.event_id,v_link)
      AND m.removed_at IS NULL

      AND m.status = 'active'

      AND t.status = 'participation_confirmed'

      AND t.participation_confirmed_at IS NOT NULL

      AND t.event_id = v_link

    LIMIT 1;

    IF v_team IS NULL THEN

        RETURN jsonb_build_object(

            'ok', false,

            'message', 'Team nicht freigegeben'

        );

    END IF;

    IF NOT EXISTS (

        SELECT 1

        FROM public.team_race_times

        WHERE event_id = v_link

          AND team_id = v_team

          AND start_at <= clock_timestamp()

          AND provisional_finish_at IS NULL
          AND bkl_outcome IS NULL

    ) THEN

        RETURN jsonb_build_object(

            'ok', false,

            'message', 'Team nicht im Rennen'

        );

    END IF;

    IF EXISTS (

        SELECT 1

        FROM public.bonus_attempts

        WHERE team_id = v_team

          AND bonus_station_id = bs.id

    ) THEN

        RETURN jsonb_build_object(

            'ok', false,

            'message', 'Quizversuch bereits verwendet'

        );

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

        RETURN jsonb_build_object(

            'ok', false,

            'message', 'Vorheriger Checkpoint fehlt'

        );

    END IF;

    RETURN jsonb_build_object(

        'ok', true,

        'time_limit_seconds', coalesce(z.time_limit_seconds, 30),

        'bonus_seconds', coalesce(bs.bonus_seconds, 0)

    );

END;

$function$
;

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
      AND m.event_id = v_link
      AND bkl_team_internal.scoring_event_allowed(q.event_id,v_link)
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

$function$
;

REVOKE ALL ON FUNCTION public.bkl_process_scan(text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_process_scan(text) TO authenticated;
REVOKE ALL ON FUNCTION public.bkl_quiz_answer(uuid,integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_quiz_answer(uuid,integer) TO authenticated;
REVOKE ALL ON FUNCTION public.bkl_quiz_preview(text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_quiz_preview(text) TO authenticated;
REVOKE ALL ON FUNCTION public.bkl_quiz_start(text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.bkl_quiz_start(text) TO authenticated;

COMMIT;
