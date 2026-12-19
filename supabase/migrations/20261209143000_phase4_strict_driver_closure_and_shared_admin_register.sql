-- ============================================================================
-- PHASE 4: STRICT-MATCH DRIVER REGISTER CLOSURE, SHARED ADMIN REGISTER & RLS
-- Target: PostgreSQL 17 (Supabase)
-- ============================================================================

-- 1. Enforce at most ONE open permanent Admin register across the company
CREATE UNIQUE INDEX IF NOT EXISTS uq_cash_registers_single_open_admin
    ON public.cash_registers ((type))
    WHERE type = 'admin' AND is_closed = false;

-- 2. Drop multi-step pending_handover RPCs
DROP FUNCTION IF EXISTS public.submit_handover(uuid, numeric);
DROP FUNCTION IF EXISTS public.approve_handover(uuid, numeric, uuid, text);

-- 3. Explicit Admin-only initialization of the single shared permanent Admin register
--    (Never auto-created by driver closure RPCs)
CREATE OR REPLACE FUNCTION public.get_or_create_admin_register(arg_admin_id uuid DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
#variable_conflict use_column
DECLARE
    v_caller_id UUID := auth.uid();
    v_owner_id UUID;
    v_register_id UUID;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = v_caller_id AND p.role = 'admin'
    ) THEN
        RAISE EXCEPTION 'Accès refusé : seul un administrateur peut initialiser la caisse Admin.';
    END IF;

    v_owner_id := COALESCE(arg_admin_id, v_caller_id);

    SELECT id INTO v_register_id
    FROM public.cash_registers
    WHERE type = 'admin'
      AND is_closed = false
    ORDER BY created_at ASC
    LIMIT 1
    FOR UPDATE;

    IF v_register_id IS NULL THEN
        BEGIN
            INSERT INTO public.cash_registers (
                driver_id, date, is_closed, status, type, opening_balance, current_balance
            ) VALUES (
                v_owner_id, CURRENT_DATE, false, 'open', 'admin', 0.00, 0.00
            )
            RETURNING id INTO v_register_id;
        EXCEPTION WHEN unique_violation THEN
            SELECT id INTO v_register_id
            FROM public.cash_registers
            WHERE type = 'admin' AND is_closed = false
            ORDER BY created_at ASC
            LIMIT 1;
        END;
    END IF;

    RETURN v_register_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_or_create_admin_register(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_or_create_admin_register(uuid) TO authenticated;

-- 4. Update get_user_cash_balance so all admins read the shared permanent Admin balance
CREATE OR REPLACE FUNCTION public.get_user_cash_balance(arg_user_id uuid)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_role TEXT;
    v_total NUMERIC(15,2) := 0;
BEGIN
    SELECT role INTO v_role FROM public.profiles WHERE id = arg_user_id;

    IF v_role = 'admin' THEN
        SELECT ROUND(
            COALESCE(r.opening_balance, 0) +
            COALESCE((
                SELECT SUM(CASE WHEN t.is_inflow THEN t.amount ELSE -t.amount END)
                FROM public.cash_transactions t
                WHERE t.register_id = r.id
            ), 0),
            2
        )
        INTO v_total
        FROM public.cash_registers r
        WHERE r.type = 'admin'
          AND r.is_closed = false
        ORDER BY r.created_at ASC
        LIMIT 1;

        RETURN COALESCE(v_total, 0.00);
    END IF;

    SELECT ROUND(COALESCE(SUM(CASE WHEN t.is_inflow THEN t.amount ELSE -t.amount END), 0), 2)
    INTO v_total
    FROM public.cash_transactions t
    JOIN public.cash_registers r ON t.register_id = r.id
    WHERE r.driver_id = arg_user_id;

    RETURN COALESCE(v_total, 0.00);
END;
$function$;

-- 5. Update create_cash_register so unclosed prior-day driver registers stay single
CREATE OR REPLACE FUNCTION public.create_cash_register(arg_driver_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
#variable_conflict use_column
DECLARE
    v_caller_id UUID := auth.uid();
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

    -- Otherwise check if one already exists for today (even if closed)
    SELECT id INTO v_register_id
    FROM public.cash_registers
    WHERE driver_id = arg_driver_id
      AND date = CURRENT_DATE
    LIMIT 1;

    IF v_register_id IS NOT NULL THEN
        RETURN v_register_id;
    END IF;

    INSERT INTO public.cash_registers (
        driver_id, date, is_closed, status, type, opening_balance, current_balance, created_at
    ) VALUES (
        arg_driver_id, CURRENT_DATE, false, 'open', 'driver', 0.00, 0.00, NOW()
    )
    RETURNING id INTO v_register_id;

    RETURN v_register_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.create_cash_register(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_cash_register(uuid) TO authenticated;

-- 6. Update cash triggers & log_expense to resolve shared permanent Admin register for any admin
CREATE OR REPLACE FUNCTION public.trg_auto_cash_inflow()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    active_register_id uuid;
    v_amt NUMERIC(15,2);
    v_actor_id uuid;
    v_actor_role text;
BEGIN
    v_amt := ROUND(COALESCE(NEW.amount_paid, 0), 2);
    v_actor_id := COALESCE(NEW.created_by, NEW.driver_id);

    IF NEW.payment_method IN ('Espèces', 'cash')
       AND v_amt > 0
       AND NEW.category IN ('sale', 'customer_payment', 'income')
       AND COALESCE(NEW.source, '') != 'return'
       AND COALESCE(NEW.is_cancelled, false) = false
    THEN
        IF NEW.cash_register_id IS NOT NULL THEN
            SELECT id INTO active_register_id
            FROM public.cash_registers
            WHERE id = NEW.cash_register_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            FOR UPDATE;
        END IF;

        IF active_register_id IS NULL THEN
            SELECT id INTO active_register_id
            FROM public.cash_registers
            WHERE driver_id = v_actor_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF active_register_id IS NULL THEN
            SELECT role INTO v_actor_role FROM public.profiles WHERE id = v_actor_id;
            IF v_actor_role = 'admin' THEN
                SELECT id INTO active_register_id
                FROM public.cash_registers
                WHERE type = 'admin'
                  AND is_closed = false
                  AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;
        END IF;

        IF active_register_id IS NULL THEN
            RAISE EXCEPTION 'Opération impossible : Aucune caisse ouverte n''a été trouvée. Veuillez ouvrir une caisse avant d''encaisser des espèces.';
        END IF;

        INSERT INTO public.cash_transactions (
            register_id, transaction_id, title, amount, is_inflow, type, category, order_id, timestamp, created_at
        ) VALUES (
            active_register_id, NEW.id, 'Encaissement (' || NEW.category || ')',
            v_amt, true, 'INFLOW', NEW.category, NEW.order_id, NOW(), NOW()
        );
    END IF;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.trg_auto_cash_outflow()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    active_register RECORD;
    v_amt NUMERIC(15,2);
    v_actor_id uuid;
    v_actor_role text;
BEGIN
    v_amt := ROUND(COALESCE(NEW.amount_paid, 0), 2);
    v_actor_id := COALESCE(NEW.created_by, NEW.driver_id);

    IF NEW.payment_method IN ('Espèces', 'cash')
       AND v_amt > 0
       AND NEW.category IN ('purchase', 'supplier_payment', 'refund')
       AND COALESCE(NEW.source, '') != 'return'
       AND COALESCE(NEW.is_cancelled, false) = false
    THEN
        IF NEW.cash_register_id IS NOT NULL THEN
            SELECT id, ROUND(COALESCE(current_balance, 0), 2) AS current_balance
            INTO active_register
            FROM public.cash_registers
            WHERE id = NEW.cash_register_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            FOR UPDATE;
        END IF;

        IF active_register.id IS NULL THEN
            SELECT id, ROUND(COALESCE(current_balance, 0), 2) AS current_balance
            INTO active_register
            FROM public.cash_registers
            WHERE driver_id = v_actor_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF active_register.id IS NULL THEN
            SELECT role INTO v_actor_role FROM public.profiles WHERE id = v_actor_id;
            IF v_actor_role = 'admin' THEN
                SELECT id, ROUND(COALESCE(current_balance, 0), 2) AS current_balance
                INTO active_register
                FROM public.cash_registers
                WHERE type = 'admin'
                  AND is_closed = false
                  AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;
        END IF;

        IF active_register.id IS NULL THEN
            RAISE EXCEPTION 'Opération impossible : Aucune caisse ouverte trouvée pour effectuer cette sortie d''espèces. Veuillez ouvrir une caisse.';
        END IF;

        IF active_register.current_balance < v_amt THEN
            RAISE EXCEPTION 'Fonds insuffisants : La caisse ne contient pas assez d''espèces pour cette opération (Solde actuel: %, Montant demandé: %).', active_register.current_balance, v_amt;
        END IF;

        INSERT INTO public.cash_transactions (
            register_id, transaction_id, title, amount, is_inflow, type, category, timestamp, created_at
        ) VALUES (
            active_register.id, NEW.id, 'Décaissement (' || NEW.category || ')',
            v_amt, false, 'OUTFLOW', NEW.category, NOW(), NOW()
        );
    END IF;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.log_expense(
    arg_driver_id uuid,
    arg_amount numeric,
    arg_title text,
    arg_expense_category_id uuid DEFAULT NULL::uuid,
    arg_category text DEFAULT 'expense'::text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_clean_amount NUMERIC(15,2);
    v_active_register_id uuid;
    v_actor_role text;
    v_transaction_id uuid;
BEGIN
    v_clean_amount := ROUND(COALESCE(arg_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant de la dépense doit être supérieur à zéro.';
    END IF;

    SELECT id INTO v_active_register_id
    FROM public.cash_registers
    WHERE driver_id = arg_driver_id
      AND is_closed = false
      AND COALESCE(status, 'open') = 'open'
      AND date = CURRENT_DATE
    ORDER BY created_at DESC
    LIMIT 1
    FOR UPDATE;

    IF v_active_register_id IS NULL THEN
        SELECT id INTO v_active_register_id
        FROM public.cash_registers
        WHERE driver_id = arg_driver_id
          AND is_closed = false
          AND COALESCE(status, 'open') = 'open'
        ORDER BY date DESC, created_at DESC
        LIMIT 1
        FOR UPDATE;
    END IF;

    IF v_active_register_id IS NULL THEN
        SELECT role INTO v_actor_role FROM public.profiles WHERE id = arg_driver_id;
        IF v_actor_role = 'admin' THEN
            SELECT id INTO v_active_register_id
            FROM public.cash_registers
            WHERE type = 'admin'
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY created_at ASC
            LIMIT 1
            FOR UPDATE;
        END IF;
    END IF;

    IF v_active_register_id IS NULL THEN
        RAISE EXCEPTION 'Aucune caisse ouverte trouvée. / No open register found.';
    END IF;

    INSERT INTO public.cash_transactions (
        register_id, amount, is_inflow, title, type, category, expense_category_id
    ) VALUES (
        v_active_register_id, v_clean_amount, false, COALESCE(NULLIF(arg_title, ''), 'Dépense'),
        'expense', arg_category, arg_expense_category_id
    ) RETURNING id INTO v_transaction_id;

    RETURN json_build_object(
        'success', true,
        'transaction_id', v_transaction_id,
        'register_id', v_active_register_id
    );
END;
$function$;

-- 7. Harden check_cash_register_is_open()
CREATE OR REPLACE FUNCTION public.check_cash_register_is_open()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_is_closed BOOLEAN;
    v_status TEXT;
    v_reg_id UUID;
BEGIN
    v_reg_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.register_id ELSE NEW.register_id END;
    IF v_reg_id IS NULL THEN
        IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
    END IF;

    SELECT is_closed, COALESCE(status, 'open')
    INTO v_is_closed, v_status
    FROM public.cash_registers
    WHERE id = v_reg_id;

    IF COALESCE(v_is_closed, false) OR v_status = 'closed' THEN
        RAISE EXCEPTION 'Opération interdite : La caisse associée est clôturée.';
    END IF;

    IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END;
$function$;

-- 8. Immediate Strict-Match Driver Closure & Auto-Transfer to Existing Admin Register
--    * Requires ROUND(counted_amount, 2) = ROUND(expected_balance, 2)
--    * Requires an existing open type='admin' register (never auto-creates one)
--    * Transfers full balance (if > 0) and immediately closes driver register
CREATE OR REPLACE FUNCTION public.close_driver_register_strict(
    arg_register_id uuid,
    arg_counted_amount numeric
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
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

    -- Locate existing open permanent Admin register (do NOT auto-create)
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

    -- Deterministic lock ordering across both registers to avoid deadlocks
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

    -- Strict exact-match validation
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
        actual_closing_balance = v_counted,
        discrepancy_amount = 0.00,
        discrepancy_reason = NULL,
        pending_handover_amount = NULL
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

REVOKE ALL ON FUNCTION public.close_driver_register_strict(uuid, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_driver_register_strict(uuid, numeric) TO authenticated;

-- 9. Harden process_register_closure (Admin-only exceptional mismatch closure)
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
SET search_path = public, pg_temp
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
            v_in_id, arg_target_reg.id, COALESCE(NULLIF(arg_target_title, ''), 'Remise Entrante (Clôture Exceptionnelle)'), v_clean_actual, true, 'transfer_in', 'transfer_in', v_out_id
        );

        UPDATE public.cash_transactions SET linked_transaction_id = v_in_id WHERE id = v_out_id;
    END IF;

    UPDATE public.cash_registers
    SET is_closed = true,
        status = 'closed',
        actual_closing_balance = v_clean_actual,
        discrepancy_amount = v_discrepancy,
        discrepancy_reason = NULLIF(TRIM(arg_discrepancy_reason), ''),
        pending_handover_amount = NULL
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
            'target_register_id', arg_target_reg.id
        )
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.process_register_closure(uuid, uuid, numeric, numeric, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.process_register_closure(uuid, uuid, numeric, numeric, text, text, text) TO authenticated;

-- 10. Admin-only Reopen Register RPC (resets both is_closed = false AND status = 'open')
CREATE OR REPLACE FUNCTION public.reopen_cash_register(
    arg_register_id uuid,
    arg_reason text DEFAULT 'Réouverture par Admin'
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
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

REVOKE ALL ON FUNCTION public.reopen_cash_register(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reopen_cash_register(uuid, text) TO authenticated;

-- 11. Transfer target directory RPC (lets drivers transfer cash to other open registers
--     without exposing Admin register balances via direct cash_registers SELECT)
CREATE OR REPLACE FUNCTION public.get_transfer_target_registers()
RETURNS TABLE(
    register_id uuid,
    driver_id uuid,
    driver_name text,
    driver_role text,
    register_date date
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_caller_id UUID := auth.uid();
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    RETURN QUERY
    SELECT
        r.id AS register_id,
        r.driver_id,
        p.name AS driver_name,
        p.role AS driver_role,
        r.date AS register_date
    FROM public.cash_registers r
    JOIN public.profiles p ON p.id = r.driver_id
    WHERE r.is_closed = false
      AND COALESCE(r.status, 'open') = 'open'
      AND r.driver_id IS DISTINCT FROM v_caller_id
    ORDER BY (CASE WHEN r.type = 'admin' THEN 0 ELSE 1 END), r.date DESC, r.created_at DESC;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_transfer_target_registers() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_transfer_target_registers() TO authenticated;

-- 12. Tighten RLS on cash_registers, cash_transactions, and cash_register_audit_log
DROP POLICY IF EXISTS "Drivers can see their own registers AND open registers" ON public.cash_registers;
DROP POLICY IF EXISTS "Users can create their own registers" ON public.cash_registers;
DROP POLICY IF EXISTS "Users can update their own registers" ON public.cash_registers;

CREATE POLICY "Drivers can view their own registers"
    ON public.cash_registers
    FOR SELECT
    TO authenticated
    USING (auth.uid() = driver_id);

CREATE POLICY "Drivers can create their own open driver registers"
    ON public.cash_registers
    FOR INSERT
    TO authenticated
    WITH CHECK (
        auth.uid() = driver_id
        AND COALESCE(type, 'driver') = 'driver'
        AND is_closed = false
        AND COALESCE(status, 'open') = 'open'
    );

DROP POLICY IF EXISTS "Ensure all authenticated can read cash_transactions" ON public.cash_transactions;
DROP POLICY IF EXISTS "Users can view cash transactions" ON public.cash_transactions;
DROP POLICY IF EXISTS "Users can insert cash transactions" ON public.cash_transactions;

CREATE POLICY "Drivers can view cash transactions of own registers"
    ON public.cash_transactions
    FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.cash_registers cr
            WHERE cr.id = cash_transactions.register_id
              AND cr.driver_id = auth.uid()
        )
    );

CREATE POLICY "Drivers can insert cash transactions into own open registers"
    ON public.cash_transactions
    FOR INSERT
    TO authenticated
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.cash_registers cr
            WHERE cr.id = cash_transactions.register_id
              AND cr.driver_id = auth.uid()
              AND cr.is_closed = false
              AND COALESCE(cr.status, 'open') = 'open'
        )
    );

DROP POLICY IF EXISTS "Admins can view cash register audit logs" ON public.cash_register_audit_log;
CREATE POLICY "Admins can view cash register audit logs"
    ON public.cash_register_audit_log
    FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.profiles p
            WHERE p.id = auth.uid() AND p.role = 'admin'
        )
    );
