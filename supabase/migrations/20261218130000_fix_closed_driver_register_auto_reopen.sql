-- ============================================================================
-- Prevent driver cash registers from silently re-opening after closure
-- (handles multi-day registers closed today on Mobile & Desktop)
-- ============================================================================

-- 1. Track explicit closure timestamp on cash_registers
ALTER TABLE public.cash_registers
    ADD COLUMN IF NOT EXISTS closed_at TIMESTAMPTZ;

UPDATE public.cash_registers cr
SET closed_at = COALESCE(
    (SELECT MAX(ct.timestamp) FROM public.cash_transactions ct WHERE ct.register_id = cr.id),
    cr.created_at,
    NOW()
)
WHERE cr.is_closed = true
  AND cr.closed_at IS NULL;

-- 2. Remove accidental empty 2026-12-18 register created right after closing 2026-12-09 register
DELETE FROM public.cash_registers cr
WHERE cr.id = 'b5d3e5bf-a408-49af-88b8-60ca3be15f1f'
  AND cr.is_closed = false
  AND COALESCE(cr.opening_balance, 0) = 0
  AND COALESCE(cr.current_balance, 0) = 0
  AND NOT EXISTS (SELECT 1 FROM public.cash_transactions ct WHERE ct.register_id = cr.id)
  AND NOT EXISTS (SELECT 1 FROM public.transactions tx WHERE tx.cash_register_id = cr.id);

-- 3. Update close_driver_register_strict to stamp closed_at = NOW()
CREATE OR REPLACE FUNCTION public.close_driver_register_strict(
    arg_register_id uuid,
    arg_counted_amount numeric
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller_id UUID := auth.uid();
    v_is_admin BOOLEAN := false;
    v_counted NUMERIC(15,2);
    v_admin_reg_id UUID;
    v_driver_reg RECORD;
    v_admin_reg RECORD;
    v_expected_balance NUMERIC(15,2);
    v_out_id UUID;
    v_in_id UUID;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    v_counted := ROUND(COALESCE(arg_counted_amount, 0), 2);
    IF v_counted < 0 THEN
        RAISE EXCEPTION 'Le montant compté ne peut pas être négatif.';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = v_caller_id AND p.role = 'admin'
    ) INTO v_is_admin;

    SELECT id INTO v_admin_reg_id
    FROM public.cash_registers
    WHERE type = 'admin'
      AND is_closed = false
      AND COALESCE(status, 'open') = 'open'
    ORDER BY created_at ASC
    LIMIT 1;

    IF v_admin_reg_id IS NULL THEN
        RAISE EXCEPTION 'Aucune caisse Admin ouverte trouvée.';
    END IF;

    IF arg_register_id = v_admin_reg_id THEN
        RAISE EXCEPTION 'La caisse Admin permanente ne peut pas être clôturée.';
    END IF;

    PERFORM 1
    FROM public.cash_registers
    WHERE id IN (arg_register_id, v_admin_reg_id)
    ORDER BY id ASC
    FOR UPDATE;

    SELECT * INTO v_driver_reg FROM public.cash_registers WHERE id = arg_register_id;
    SELECT * INTO v_admin_reg  FROM public.cash_registers WHERE id = v_admin_reg_id;

    IF v_driver_reg.id IS NULL THEN
        RAISE EXCEPTION 'Caisse introuvable.';
    END IF;

    IF v_driver_reg.type = 'admin' THEN
        RAISE EXCEPTION 'La caisse Admin permanente ne peut pas être clôturée.';
    END IF;

    IF v_driver_reg.driver_id IS DISTINCT FROM v_caller_id AND NOT v_is_admin THEN
        RAISE EXCEPTION 'Accès refusé : vous ne pouvez clôturer que votre propre caisse.';
    END IF;

    IF v_driver_reg.is_closed OR COALESCE(v_driver_reg.status, 'open') = 'closed' THEN
        RAISE EXCEPTION 'Cette caisse est déjà clôturée.';
    END IF;

    IF v_admin_reg.id IS NULL OR v_admin_reg.is_closed OR COALESCE(v_admin_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'Aucune caisse Admin ouverte trouvée.';
    END IF;

    v_expected_balance := ROUND(
        COALESCE(v_driver_reg.opening_balance, 0) +
        COALESCE((
            SELECT SUM(CASE WHEN is_inflow THEN amount ELSE -amount END)
            FROM public.cash_transactions
            WHERE register_id = arg_register_id
        ), 0),
        2
    );

    IF v_counted IS DISTINCT FROM v_expected_balance THEN
        RAISE EXCEPTION 'Fermeture bloquée : le montant compté (% DA) doit être strictement égal au solde attendu (% DA). Vérifiez votre comptage ou enregistrez les ventes/dépenses manquantes.',
            v_counted, v_expected_balance;
    END IF;

    IF v_counted > 0 THEN
        v_out_id := gen_random_uuid();
        v_in_id := gen_random_uuid();

        INSERT INTO public.cash_transactions (
            id, register_id, title, amount, is_inflow, type, category, linked_transaction_id, timestamp, created_at
        ) VALUES (
            v_out_id, arg_register_id, 'Remise Sortante', v_counted, false, 'transfer_out', 'transfer_out', NULL, NOW(), NOW()
        );

        INSERT INTO public.cash_transactions (
            id, register_id, title, amount, is_inflow, type, category, linked_transaction_id, timestamp, created_at
        ) VALUES (
            v_in_id, v_admin_reg.id, 'Remise Entrante', v_counted, true, 'transfer_in', 'transfer_in', v_out_id, NOW(), NOW()
        );

        UPDATE public.cash_transactions
        SET linked_transaction_id = v_in_id
        WHERE id = v_out_id;
    END IF;

    UPDATE public.cash_registers
    SET is_closed = true,
        status = 'closed',
        closed_at = NOW(),
        actual_closing_balance = v_counted,
        discrepancy_amount = 0.00,
        discrepancy_reason = NULL
    WHERE id = arg_register_id;

    INSERT INTO public.cash_register_audit_log (
        cash_register_id, action_type, performed_by, reason, metadata
    ) VALUES (
        arg_register_id,
        'STRICT_CLOSE_REGISTER',
        v_caller_id,
        'Clôture stricte immédiate',
        jsonb_build_object(
            'expected_balance', v_expected_balance,
            'counted_amount', v_counted,
            'discrepancy_amount', 0.00,
            'admin_register_id', v_admin_reg.id
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'register_id', arg_register_id,
        'admin_register_id', v_admin_reg.id,
        'transferred_amount', v_counted
    );
END;
$function$;

-- 4. Update process_register_closure to stamp closed_at = NOW()
CREATE OR REPLACE FUNCTION public.process_register_closure(
    arg_source_register_id uuid,
    arg_target_register_id uuid,
    arg_expected_balance numeric,
    arg_actual_balance numeric,
    arg_discrepancy_reason text,
    arg_source_title text,
    arg_target_title text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller_id UUID := auth.uid();
    v_source_reg RECORD;
    v_target_reg RECORD;
    v_clean_actual NUMERIC(15,2);
    v_server_expected NUMERIC(15,2);
    v_discrepancy NUMERIC(15,2);
    v_out_id UUID;
    v_in_id UUID;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = v_caller_id AND p.role = 'admin'
    ) THEN
        RAISE EXCEPTION 'Accès refusé : seule la direction (Admin) peut effectuer une clôture exceptionnelle avec écart.';
    END IF;

    v_clean_actual := ROUND(COALESCE(arg_actual_balance, 0), 2);
    IF v_clean_actual < 0 THEN
        RAISE EXCEPTION 'Le solde réel de clôture ne peut pas être négatif.';
    END IF;

    IF arg_source_register_id = arg_target_register_id THEN
        RAISE EXCEPTION 'La caisse source et la caisse cible doivent être distinctes.';
    END IF;

    PERFORM 1
    FROM public.cash_registers
    WHERE id IN (arg_source_register_id, arg_target_register_id)
    ORDER BY id ASC
    FOR UPDATE;

    SELECT * INTO v_source_reg FROM public.cash_registers WHERE id = arg_source_register_id;
    SELECT * INTO v_target_reg FROM public.cash_registers WHERE id = arg_target_register_id;

    IF v_source_reg.id IS NULL OR v_target_reg.id IS NULL THEN
        RAISE EXCEPTION 'Caisse source ou cible introuvable.';
    END IF;

    IF v_source_reg.type = 'admin' THEN
        RAISE EXCEPTION 'La caisse Admin permanente ne peut pas être clôturée.';
    END IF;

    IF v_source_reg.is_closed OR COALESCE(v_source_reg.status, 'open') = 'closed' THEN
        RAISE EXCEPTION 'La caisse source est déjà clôturée.';
    END IF;

    IF v_target_reg.is_closed OR COALESCE(v_target_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse de destination est clôturée.';
    END IF;

    v_server_expected := ROUND(
        COALESCE(v_source_reg.opening_balance, 0) +
        COALESCE((SELECT SUM(CASE WHEN is_inflow THEN amount ELSE -amount END) FROM public.cash_transactions WHERE register_id = arg_source_register_id), 0),
        2
    );

    v_discrepancy := ROUND(v_clean_actual - v_server_expected, 2);

    IF v_discrepancy != 0 AND NULLIF(TRIM(COALESCE(arg_discrepancy_reason, '')), '') IS NULL THEN
        RAISE EXCEPTION 'Un motif d''écart est obligatoire lorsque le montant compté diffère du solde attendu.';
    END IF;

    IF v_discrepancy < 0 THEN
        INSERT INTO public.cash_transactions (
            register_id, title, amount, is_inflow, category
        ) VALUES (
            arg_source_register_id, 'Ajustement: Manquant (Clôture)', ABS(v_discrepancy), false, 'expense'
        );
    ELSIF v_discrepancy > 0 THEN
        INSERT INTO public.cash_transactions (
            register_id, title, amount, is_inflow, category
        ) VALUES (
            arg_source_register_id, 'Ajustement: Excédent (Clôture)', ABS(v_discrepancy), true, 'surplus'
        );
    END IF;

    IF v_clean_actual > 0 THEN
        v_out_id := gen_random_uuid();
        v_in_id := gen_random_uuid();

        INSERT INTO public.cash_transactions (
            id, register_id, title, amount, is_inflow, type, category, linked_transaction_id
        ) VALUES (
            v_out_id, arg_source_register_id, COALESCE(NULLIF(arg_source_title, ''), 'Remise Sortante (Clôture Exceptionnelle)'), v_clean_actual, false, 'transfer_out', 'transfer_out', NULL
        );

        INSERT INTO public.cash_transactions (
            id, register_id, title, amount, is_inflow, type, category, linked_transaction_id
        ) VALUES (
            v_in_id, v_target_reg.id, COALESCE(NULLIF(arg_target_title, ''), 'Remise Entrante (Clôture Exceptionnelle)'), v_clean_actual, true, 'transfer_in', 'transfer_in', v_out_id
        );

        UPDATE public.cash_transactions SET linked_transaction_id = v_in_id WHERE id = v_out_id;
    END IF;

    UPDATE public.cash_registers
    SET is_closed = true,
        status = 'closed',
        closed_at = NOW(),
        actual_closing_balance = v_clean_actual,
        discrepancy_amount = v_discrepancy,
        discrepancy_reason = NULLIF(TRIM(arg_discrepancy_reason), '')
    WHERE id = arg_source_register_id;

    INSERT INTO public.cash_register_audit_log (
        cash_register_id, action_type, performed_by, reason, metadata
    ) VALUES (
        arg_source_register_id,
        'ADMIN_EXCEPTIONAL_CLOSURE',
        v_caller_id,
        COALESCE(NULLIF(TRIM(arg_discrepancy_reason), ''), 'Clôture exceptionnelle Admin'),
        jsonb_build_object(
            'server_expected_balance', v_server_expected,
            'actual_closing_balance', v_clean_actual,
            'discrepancy_amount', v_discrepancy,
            'target_register_id', v_target_reg.id
        )
    );
END;
$function$;

-- 5. Update reopen_cash_register to clear closed_at
CREATE OR REPLACE FUNCTION public.reopen_cash_register(
    arg_register_id uuid,
    arg_reason text DEFAULT 'Réouverture par Admin'
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller_id UUID := auth.uid();
    v_reg RECORD;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = v_caller_id AND p.role = 'admin'
    ) THEN
        RAISE EXCEPTION 'Accès refusé : seul un administrateur peut réouvrir une caisse.';
    END IF;

    SELECT * INTO v_reg
    FROM public.cash_registers
    WHERE id = arg_register_id
    FOR UPDATE;

    IF v_reg.id IS NULL THEN
        RAISE EXCEPTION 'Caisse introuvable.';
    END IF;

    IF v_reg.type = 'admin' THEN
        RAISE EXCEPTION 'La caisse Admin est déjà permanente.';
    END IF;

    UPDATE public.cash_registers
    SET is_closed = false,
        status = 'open',
        closed_at = NULL,
        reopened_at = NOW(),
        reopened_by = v_caller_id
    WHERE id = arg_register_id;

    INSERT INTO public.cash_register_audit_log (
        cash_register_id, action_type, performed_by, reason, metadata
    ) VALUES (
        arg_register_id,
        'REOPEN_REGISTER',
        v_caller_id,
        COALESCE(NULLIF(TRIM(arg_reason), ''), 'Réouverture par Admin'),
        jsonb_build_object('previous_status', v_reg.status)
    );
END;
$function$;

-- 6. Update create_cash_register to respect closed_at today (Africa/Algiers)
CREATE OR REPLACE FUNCTION public.create_cash_register(arg_driver_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
#variable_conflict use_column
DECLARE
    v_caller_id UUID := auth.uid();
    v_today_dz DATE := (NOW() AT TIME ZONE 'Africa/Algiers')::date;
    v_register_id UUID;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    IF arg_driver_id IS DISTINCT FROM v_caller_id
       AND NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = v_caller_id AND role = 'admin') THEN
        RAISE EXCEPTION 'Accès refusé.';
    END IF;

    -- Keep any existing open driver register active until explicitly closed
    SELECT id INTO v_register_id
    FROM public.cash_registers
    WHERE driver_id = arg_driver_id
      AND is_closed = false
      AND COALESCE(type, 'driver') = 'driver'
    ORDER BY date DESC, created_at DESC
    LIMIT 1;

    IF v_register_id IS NOT NULL THEN
        RETURN v_register_id;
    END IF;

    -- If a register already exists for today OR a prior-day register was closed today,
    -- return that closed register instead of silently creating a new open one.
    SELECT id INTO v_register_id
    FROM public.cash_registers
    WHERE driver_id = arg_driver_id
      AND COALESCE(type, 'driver') = 'driver'
      AND (
          date = v_today_dz
          OR (is_closed = true AND closed_at IS NOT NULL AND (closed_at AT TIME ZONE 'Africa/Algiers')::date = v_today_dz)
      )
    ORDER BY closed_at DESC NULLS LAST, date DESC, created_at DESC
    LIMIT 1;

    IF v_register_id IS NOT NULL THEN
        RETURN v_register_id;
    END IF;

    INSERT INTO public.cash_registers (
        driver_id, date, is_closed, status, type, opening_balance, current_balance, created_at
    ) VALUES (
        arg_driver_id, v_today_dz, false, 'open', 'driver', 0.00, 0.00, NOW()
    )
    RETURNING id INTO v_register_id;

    RETURN v_register_id;
END;
$function$;

-- 7. Trigger guard preventing raw client INSERT from creating a new open driver register
--    when one is already open OR one was already closed today
CREATE OR REPLACE FUNCTION public.guard_driver_cash_register_insert_fn()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_today_dz DATE := (NOW() AT TIME ZONE 'Africa/Algiers')::date;
BEGIN
    IF COALESCE(NEW.type, 'driver') != 'driver' OR NEW.driver_id IS NULL THEN
        RETURN NEW;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.cash_registers cr
        WHERE cr.driver_id = NEW.driver_id
          AND COALESCE(cr.type, 'driver') = 'driver'
          AND cr.is_closed = false
    ) THEN
        RAISE EXCEPTION 'Une caisse vendeur est déjà ouverte pour ce compte.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.cash_registers cr
        WHERE cr.driver_id = NEW.driver_id
          AND COALESCE(cr.type, 'driver') = 'driver'
          AND cr.is_closed = true
          AND (
              cr.date = v_today_dz
              OR (cr.closed_at IS NOT NULL AND (cr.closed_at AT TIME ZONE 'Africa/Algiers')::date = v_today_dz)
          )
    ) THEN
        RAISE EXCEPTION 'La caisse a déjà été clôturée pour aujourd''hui. Seul un administrateur peut la réouvrir.';
    END IF;

    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_guard_driver_cash_register_insert ON public.cash_registers;
CREATE TRIGGER trg_guard_driver_cash_register_insert
    BEFORE INSERT ON public.cash_registers
    FOR EACH ROW
    EXECUTE FUNCTION public.guard_driver_cash_register_insert_fn();

NOTIFY pgrst, 'reload schema';
