-- Fix pg-safeupdate error 21000 ("UPDATE requires a WHERE clause") when invoked via PostgREST RPC.
-- Removes the redundant norm_weight column and unguarded UPDATE on tmp_cascade_drivers.

CREATE OR REPLACE FUNCTION public.cascade_company_kpi_targets(
    p_year integer,
    p_team_pool_ratio numeric,
    p_driver_weights jsonb,
    p_include_exceptions boolean DEFAULT true,
    p_preserve_manual boolean DEFAULT true,
    p_collections_ratio numeric DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_year_start DATE;
    v_year_end DATE;
    v_pool_ratio NUMERIC;
    v_col_ratio NUMERIC;
    v_weight_sum NUMERIC := 0;
    v_driver_count INT := 0;
    v_applied_rev INT := 0;
    v_skipped_rev INT := 0;
    v_applied_col INT := 0;
    v_skipped_col INT := 0;
    v_deleted_zero INT := 0;
    v_distributed_total NUMERIC(15,2) := 0.00;
    v_period RECORD;
    v_rec RECORD;
    v_existing_val NUMERIC;
    v_col_target NUMERIC(15,2);
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles p WHERE p.id = v_caller AND p.role = 'admin'
        ) INTO v_is_admin;

        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Seul un administrateur peut distribuer les objectifs.';
        END IF;
    END IF;

    v_pool_ratio := COALESCE(p_team_pool_ratio, 1.0);
    IF v_pool_ratio <= 0 OR v_pool_ratio > 2.0 THEN
        RAISE EXCEPTION 'Le ratio équipe livreurs doit être compris entre 0%% et 200%%.';
    END IF;

    IF p_collections_ratio IS NOT NULL THEN
        v_col_ratio := p_collections_ratio;
        IF v_col_ratio <= 0 OR v_col_ratio > 2.0 THEN
            RAISE EXCEPTION 'Le ratio d''encaissement doit être compris entre 0%% et 200%%.';
        END IF;
    ELSE
        v_col_ratio := NULL;
    END IF;

    IF p_driver_weights IS NULL OR jsonb_typeof(p_driver_weights) <> 'array' THEN
        RAISE EXCEPTION 'Liste des livreurs invalide.';
    END IF;

    CREATE TEMP TABLE tmp_cascade_drivers (
        driver_id UUID PRIMARY KEY,
        raw_weight NUMERIC NOT NULL
    ) ON COMMIT DROP;

    INSERT INTO tmp_cascade_drivers (driver_id, raw_weight)
    SELECT
        p.id,
        GREATEST((elem->>'weight')::NUMERIC, 0)
    FROM jsonb_array_elements(p_driver_weights) AS elem
    JOIN public.profiles p ON p.id = (elem->>'driver_id')::UUID
    WHERE p.role = 'driver'
      AND COALESCE((elem->>'weight')::NUMERIC, 0) > 0
    ON CONFLICT (driver_id) DO UPDATE
        SET raw_weight = tmp_cascade_drivers.raw_weight + EXCLUDED.raw_weight;

    SELECT COUNT(*), COALESCE(SUM(raw_weight), 0)
    INTO v_driver_count, v_weight_sum
    FROM tmp_cascade_drivers;

    IF v_driver_count = 0 OR v_weight_sum <= 0 THEN
        RAISE EXCEPTION 'Sélectionnez au moins un livreur avec une part supérieure à 0%%.';
    END IF;

    v_year_start := make_date(p_year, 1, 1);
    v_year_end := make_date(p_year, 12, 31);

    CREATE TEMP TABLE tmp_company_periods (
        start_date DATE NOT NULL,
        end_date DATE NOT NULL,
        is_exact_month BOOLEAN NOT NULL,
        pool_amount NUMERIC(15,2) NOT NULL,
        PRIMARY KEY (start_date, end_date)
    ) ON COMMIT DROP;

    INSERT INTO tmp_company_periods (start_date, end_date, is_exact_month, pool_amount)
    SELECT
        kt.start_date,
        kt.end_date,
        (
            EXTRACT(YEAR FROM kt.start_date)::INT = p_year
            AND EXTRACT(DAY FROM kt.start_date)::INT = 1
            AND kt.end_date = (date_trunc('month', kt.start_date) + INTERVAL '1 month - 1 day')::DATE
        ) AS is_exact_month,
        ROUND(kt.target_value * v_pool_ratio, 2) AS pool_amount
    FROM public.kpi_targets kt
    WHERE kt.driver_id IS NULL
      AND kt.metric_type = 'Revenue'
      AND kt.target_value > 0
      AND kt.start_date <= v_year_end
      AND kt.end_date >= v_year_start;

    DELETE FROM tmp_company_periods
    WHERE NOT is_exact_month AND NOT COALESCE(p_include_exceptions, true);

    IF NOT EXISTS (SELECT 1 FROM tmp_company_periods) THEN
        RAISE EXCEPTION 'Aucun objectif Entreprise (Chiffre d''Affaires Net) > 0 défini pour %. Enregistrez d''abord un objectif Entreprise.', p_year;
    END IF;

    IF NOT COALESCE(p_preserve_manual, true) THEN
        DELETE FROM public.kpi_targets kt
        USING tmp_cascade_drivers cd
        WHERE kt.driver_id = cd.driver_id
          AND (
              kt.metric_type = 'Revenue'
              OR (v_col_ratio IS NOT NULL AND kt.metric_type = 'Collections')
          )
          AND EXTRACT(YEAR FROM kt.start_date)::INT = p_year
          AND EXTRACT(DAY FROM kt.start_date)::INT = 1
          AND kt.end_date = (date_trunc('month', kt.start_date) + INTERVAL '1 month - 1 day')::DATE
          AND NOT EXISTS (
              SELECT 1 FROM tmp_company_periods cp
              WHERE cp.start_date = kt.start_date
                AND cp.end_date = kt.end_date
          );

        GET DIAGNOSTICS v_deleted_zero = ROW_COUNT;
    END IF;

    FOR v_period IN
        SELECT start_date, end_date, pool_amount
        FROM tmp_company_periods
        ORDER BY start_date ASC, end_date ASC
    LOOP
        v_distributed_total := v_distributed_total + v_period.pool_amount;

        FOR v_rec IN
            WITH base AS (
                SELECT
                    cd.driver_id,
                    ((v_period.pool_amount * cd.raw_weight * 100.0) / v_weight_sum) AS exact_cents,
                    FLOOR((v_period.pool_amount * cd.raw_weight * 100.0) / v_weight_sum)::BIGINT AS floor_cents
                FROM tmp_cascade_drivers cd
            ),
            remainder AS (
                SELECT LEAST(
                    v_driver_count,
                    GREATEST(0, ROUND(v_period.pool_amount * 100.0)::BIGINT - COALESCE(SUM(floor_cents), 0))
                )::INT AS extra_cents
                FROM base
            ),
            ranked AS (
                SELECT
                    b.driver_id,
                    b.floor_cents,
                    ROW_NUMBER() OVER (
                        ORDER BY (b.exact_cents - b.floor_cents) DESC, b.driver_id ASC
                    ) AS rn
                FROM base b
            )
            SELECT
                r.driver_id,
                ROUND((r.floor_cents + CASE WHEN r.rn <= rem.extra_cents THEN 1 ELSE 0 END) / 100.0, 2) AS allocated_amount
            FROM ranked r
            CROSS JOIN remainder rem
        LOOP
            IF v_rec.allocated_amount <= 0 THEN
                CONTINUE;
            END IF;

            SELECT kt.target_value
            INTO v_existing_val
            FROM public.kpi_targets kt
            WHERE kt.metric_type = 'Revenue'
              AND kt.driver_id = v_rec.driver_id
              AND kt.start_date = v_period.start_date
              AND kt.end_date = v_period.end_date;

            IF COALESCE(p_preserve_manual, true) AND COALESCE(v_existing_val, 0) > 0 THEN
                v_skipped_rev := v_skipped_rev + 1;
            ELSE
                INSERT INTO public.kpi_targets (metric_type, driver_id, target_value, start_date, end_date)
                VALUES ('Revenue', v_rec.driver_id, v_rec.allocated_amount, v_period.start_date, v_period.end_date)
                ON CONFLICT (metric_type, COALESCE(driver_id, '00000000-0000-0000-0000-000000000000'::uuid), start_date, end_date)
                DO UPDATE SET
                    target_value = EXCLUDED.target_value,
                    updated_at = now();

                v_applied_rev := v_applied_rev + 1;
            END IF;

            IF v_col_ratio IS NOT NULL THEN
                v_col_target := ROUND(v_rec.allocated_amount * v_col_ratio, 2);
                IF v_col_target > 0 THEN
                    SELECT kt.target_value
                    INTO v_existing_val
                    FROM public.kpi_targets kt
                    WHERE kt.metric_type = 'Collections'
                      AND kt.driver_id = v_rec.driver_id
                      AND kt.start_date = v_period.start_date
                      AND kt.end_date = v_period.end_date;

                    IF COALESCE(p_preserve_manual, true) AND COALESCE(v_existing_val, 0) > 0 THEN
                        v_skipped_col := v_skipped_col + 1;
                    ELSE
                        INSERT INTO public.kpi_targets (metric_type, driver_id, target_value, start_date, end_date)
                        VALUES ('Collections', v_rec.driver_id, v_col_target, v_period.start_date, v_period.end_date)
                        ON CONFLICT (metric_type, COALESCE(driver_id, '00000000-0000-0000-0000-000000000000'::uuid), start_date, end_date)
                        DO UPDATE SET
                            target_value = EXCLUDED.target_value,
                            updated_at = now();

                        v_applied_col := v_applied_col + 1;
                    END IF;
                END IF;
            END IF;
        END LOOP;
    END LOOP;

    RETURN jsonb_build_object(
        'year', p_year,
        'driver_count', v_driver_count,
        'team_pool_ratio', v_pool_ratio,
        'collections_ratio', v_col_ratio,
        'distributed_total', ROUND(v_distributed_total, 2),
        'applied_revenue_rows', v_applied_rev,
        'skipped_manual_revenue_rows', v_skipped_rev,
        'applied_collections_rows', v_applied_col,
        'skipped_manual_collections_rows', v_skipped_col,
        'deleted_zero_rows', v_deleted_zero
    );
END;
$function$;
