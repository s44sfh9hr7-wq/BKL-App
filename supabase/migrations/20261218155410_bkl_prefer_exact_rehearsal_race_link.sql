begin;
CREATE OR REPLACE FUNCTION public.bkl_race_auto_link(p_event_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$

DECLARE

    v_app jsonb;

    v_name text;

    v_date date;

    v_matches integer;

    v_target uuid;

    v_link uuid;

BEGIN

    IF auth.uid() IS NULL OR NOT public.is_admin() THEN

        RAISE EXCEPTION 'Nur Orga/Master';

    END IF;

    SELECT app_data

    INTO v_app

    FROM public.bkl_event_state

    WHERE id = p_event_id;

    IF NOT FOUND THEN

        RAISE EXCEPTION 'Veranstaltung nicht gefunden';

    END IF;

    INSERT INTO public.bkl_race_settings(event_id)

    VALUES (p_event_id)

    ON CONFLICT DO NOTHING;

    SELECT teams_event_id

    INTO v_link

    FROM public.bkl_race_settings

    WHERE event_id = p_event_id

    FOR UPDATE;

    IF v_link IS NOT NULL THEN

        RETURN 'linked';

    END IF;

    -- New BKLs use the same UUID in both tables. Names and dates can
    -- legitimately coincide between a private rehearsal and a regular BKL.
    IF EXISTS (SELECT 1 FROM public.events x WHERE x.id=p_event_id
        AND x.event_type::text=coalesce(v_app->>'type','regular')) THEN
        IF EXISTS (SELECT 1 FROM public.bkl_race_settings s
          WHERE s.teams_event_id=p_event_id AND s.event_id<>p_event_id) THEN RETURN 'ambiguous'; END IF;
        UPDATE public.bkl_race_settings SET teams_event_id=p_event_id,updated_at=now()
          WHERE event_id=p_event_id AND teams_event_id IS NULL;
        RETURN 'linked';
    END IF;
    -- Private rehearsals must never use the legacy name matching fallback.
    IF v_app->>'type'='test' THEN RETURN 'missing'; END IF;

    v_name := NULLIF(BTRIM(v_app->>'name'), '');

    BEGIN

        v_date := NULLIF(v_app->>'date', '')::date;

    EXCEPTION

        WHEN invalid_datetime_format

          OR datetime_field_overflow

        THEN

            v_date := NULL;

    END;

    IF v_name IS NULL OR v_date IS NULL THEN

        RETURN 'missing';

    END IF;

    -- UUID-kompatible Ermittlung des eindeutigen Treffers

    SELECT COUNT(*), (ARRAY_AGG(e.id))[1]

    INTO v_matches, v_target

    FROM public.events e

    WHERE LOWER(BTRIM(e.name)) = LOWER(v_name)

      AND e.event_date = v_date AND e.event_type::text='regular';

    IF v_matches = 0 THEN

        RETURN 'missing';

    END IF;

    IF v_matches > 1 THEN

        RETURN 'ambiguous';

    END IF;

    IF EXISTS (

        SELECT 1

        FROM public.bkl_race_settings s

        WHERE s.teams_event_id = v_target

          AND s.event_id <> p_event_id

    ) THEN

        RETURN 'ambiguous';

    END IF;

    UPDATE public.bkl_race_settings

    SET teams_event_id = v_target,

        updated_at = NOW()

    WHERE event_id = p_event_id

      AND teams_event_id IS NULL;

    RETURN 'linked';

END;

$function$;
commit;
