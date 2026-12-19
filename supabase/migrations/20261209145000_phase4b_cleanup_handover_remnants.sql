-- ============================================================================
-- Cleanup remaining pending_handover column, constraints, and error messages
-- ============================================================================

-- 1. Remove pending_handover_amount writes from active closure RPCs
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
            v_in_id, arg_target_reg.id, COALESCE(NULLIF(arg_target_title, ''), 'Remise Entrante (Clôture Exceptionnelle)'), v_clean_actual, true, 'transfer_in', 'transfer_in', v_out_id
        );

        UPDATE public.cash_transactions SET linked_transaction_id = v_in_id WHERE id = v_out_id;
    END IF;

    UPDATE public.cash_registers
    SET is_closed = true,
        status = 'closed',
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
            'target_register_id', arg_target_reg.id
        )
    );
END;
$function$;

-- 2. Clean stale "ou en attente" messages in transfer/expense functions
CREATE OR REPLACE FUNCTION public.process_cash_transfer(
    arg_source_register_id uuid,
    arg_target_register_id uuid,
    arg_amount numeric,
    arg_source_title text,
    arg_target_title text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_clean_amount NUMERIC(15,2);
    v_source_reg RECORD;
    v_target_reg RECORD;
    v_out_id UUID := gen_random_uuid();
    v_in_id UUID := gen_random_uuid();
BEGIN
    v_clean_amount := ROUND(COALESCE(arg_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant du transfert doit être supérieur à zéro.';
    END IF;

    IF arg_source_register_id = arg_target_register_id THEN
        RAISE EXCEPTION 'Les caisses source et destination doivent être différentes.';
    END IF;

    PERFORM 1
    FROM public.cash_registers
    WHERE id IN (arg_source_register_id, arg_target_register_id)
    ORDER BY id ASC
    FOR UPDATE;

    SELECT * INTO v_source_reg FROM public.cash_registers WHERE id = arg_source_register_id;
    SELECT * INTO v_target_reg FROM public.cash_registers WHERE id = arg_target_register_id;

    IF v_source_reg.id IS NULL OR v_target_reg.id IS NULL THEN
        RAISE EXCEPTION 'Invalid register ID(s) provided.';
    END IF;

    IF v_source_reg.is_closed OR COALESCE(v_source_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse source est clôturée.';
    END IF;

    IF v_target_reg.is_closed OR COALESCE(v_target_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse cible est clôturée.';
    END IF;

    IF ROUND(COALESCE(v_source_reg.current_balance, 0), 2) < v_clean_amount THEN
        RAISE EXCEPTION 'Fonds insuffisants dans la caisse source (Solde: %, Demandé: %).', v_source_reg.current_balance, v_clean_amount;
    END IF;

    INSERT INTO public.cash_transactions (
        id, register_id, title, amount, is_inflow, type, category, linked_transaction_id, timestamp
    ) VALUES (
        v_out_id, arg_source_register_id, COALESCE(NULLIF(arg_source_title, ''), 'Transfert Sortant'), v_clean_amount, false, 'transfer_out', 'transfer_out', NULL, NOW()
    );

    INSERT INTO public.cash_transactions (
        id, register_id, title, amount, is_inflow, type, category, linked_transaction_id, timestamp
    ) VALUES (
        v_in_id, arg_target_register_id, COALESCE(NULLIF(arg_target_title, ''), 'Transfert Entrant'), v_clean_amount, true, 'transfer_in', 'transfer_in', v_out_id, NOW()
    );

    UPDATE public.cash_transactions SET linked_transaction_id = v_in_id WHERE id = v_out_id;

    RETURN TRUE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.transfer_cash_between_registers(
    p_source_register_id uuid,
    p_destination_register_id uuid,
    p_amount numeric,
    p_description text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_clean_amount NUMERIC(15,2);
    v_source_reg RECORD;
    v_dest_reg RECORD;
    v_out_id UUID := gen_random_uuid();
    v_in_id UUID := gen_random_uuid();
BEGIN
    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant du transfert doit être supérieur à zéro.';
    END IF;

    IF p_source_register_id = p_destination_register_id THEN
        RAISE EXCEPTION 'Les caisses source et destination doivent être différentes.';
    END IF;

    PERFORM 1
    FROM public.cash_registers
    WHERE id IN (p_source_register_id, p_destination_register_id)
    ORDER BY id ASC
    FOR UPDATE;

    SELECT * INTO v_source_reg FROM public.cash_registers WHERE id = p_source_register_id;
    SELECT * INTO v_dest_reg FROM public.cash_registers WHERE id = p_destination_register_id;

    IF v_source_reg.id IS NULL OR v_dest_reg.id IS NULL THEN
        RAISE EXCEPTION 'Caisse source ou destination introuvable.';
    END IF;

    IF v_source_reg.is_closed OR COALESCE(v_source_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse source est clôturée.';
    END IF;

    IF v_dest_reg.is_closed OR COALESCE(v_dest_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse de destination est clôturée.';
    END IF;

    IF ROUND(COALESCE(v_source_reg.current_balance, 0), 2) < v_clean_amount THEN
        RAISE EXCEPTION 'Fonds insuffisants dans la caisse source (Solde: %, Demandé: %).', v_source_reg.current_balance, v_clean_amount;
    END IF;

    INSERT INTO public.cash_transactions (
        id, register_id, title, amount, is_inflow, type, category, linked_transaction_id, created_at, timestamp
    ) VALUES (
        v_out_id, p_source_register_id, 'Transfert sortant - ' || COALESCE(p_description, ''),
        v_clean_amount, false, 'transfer_out', 'transfer_out', NULL, NOW(), NOW()
    );

    INSERT INTO public.cash_transactions (
        id, register_id, title, amount, is_inflow, type, category, linked_transaction_id, created_at, timestamp
    ) VALUES (
        v_in_id, p_destination_register_id, 'Transfert entrant - ' || COALESCE(p_description, ''),
        v_clean_amount, true, 'transfer_in', 'transfer_in', v_out_id, NOW(), NOW()
    );

    UPDATE public.cash_transactions
    SET linked_transaction_id = v_in_id
    WHERE id = v_out_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.trg_expense_cashbox_sync_fn()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_is_closed BOOLEAN;
    v_status TEXT;
    v_old_is_closed BOOLEAN;
    v_category_name TEXT;
    v_amt NUMERIC(15,2);
BEGIN
    IF (TG_OP = 'INSERT' OR TG_OP = 'UPDATE') THEN
        IF NEW.category != 'expense'
           OR COALESCE(NEW.source, '') IN ('inventory', 'return_variance')
           OR COALESCE(NEW.payment_method, 'Espèces') = 'none' THEN
            RETURN NEW;
        END IF;
    ELSIF TG_OP = 'DELETE' THEN
        IF OLD.category != 'expense'
           OR COALESCE(OLD.source, '') IN ('inventory', 'return_variance')
           OR COALESCE(OLD.payment_method, 'Espèces') = 'none' THEN
            RETURN OLD;
        END IF;
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.cash_register_id IS NULL THEN
            RAISE EXCEPTION 'Une caisse (cash_register_id) est obligatoire pour enregistrer une dépense.';
        END IF;

        v_amt := ROUND(COALESCE(NEW.total_amount, 0), 2);
        IF v_amt <= 0 THEN
            RAISE EXCEPTION 'Le montant de la dépense doit être supérieur à zéro.';
        END IF;

        SELECT is_closed, COALESCE(status, 'open')
        INTO v_is_closed, v_status
        FROM public.cash_registers
        WHERE id = NEW.cash_register_id
        FOR UPDATE;

        IF v_is_closed OR v_status != 'open' THEN
            RAISE EXCEPTION 'Impossible d''ajouter cette dépense car la caisse est déjà clôturée.';
        END IF;

        SELECT name INTO v_category_name FROM public.expense_categories WHERE id = NEW.expense_category_id;

        INSERT INTO public.cash_transactions (
            register_id, title, amount, is_inflow, type, category, expense_category_id, timestamp, transaction_id
        ) VALUES (
            NEW.cash_register_id,
            COALESCE(NEW.notes, 'Dépense - ' || COALESCE(v_category_name, 'Divers')),
            v_amt,
            false,
            'expense',
            'expense',
            NEW.expense_category_id,
            NEW.created_at,
            NEW.id
        );

        RETURN NEW;

    ELSIF TG_OP = 'UPDATE' THEN
        IF OLD.cash_register_id IS NOT NULL THEN
            SELECT is_closed INTO v_old_is_closed FROM public.cash_registers WHERE id = OLD.cash_register_id FOR UPDATE;
            IF v_old_is_closed THEN
                RAISE EXCEPTION 'Impossible de modifier cette dépense car la caisse d''origine est clôturée.';
            END IF;
        END IF;

        IF NEW.cash_register_id IS NOT NULL AND NEW.cash_register_id IS DISTINCT FROM OLD.cash_register_id THEN
            SELECT is_closed INTO v_is_closed FROM public.cash_registers WHERE id = NEW.cash_register_id FOR UPDATE;
            IF v_is_closed THEN
                RAISE EXCEPTION 'Impossible de transférer cette dépense car la nouvelle caisse cible est clôturée.';
            END IF;
        END IF;

        v_amt := ROUND(COALESCE(NEW.total_amount, 0), 2);
        SELECT name INTO v_category_name FROM public.expense_categories WHERE id = NEW.expense_category_id;

        UPDATE public.cash_transactions
        SET register_id = NEW.cash_register_id,
            amount = v_amt,
            expense_category_id = NEW.expense_category_id,
            title = COALESCE(NEW.notes, 'Dépense - ' || COALESCE(v_category_name, 'Divers'))
        WHERE transaction_id = NEW.id;

        RETURN NEW;

    ELSIF TG_OP = 'DELETE' THEN
        IF OLD.cash_register_id IS NOT NULL THEN
            SELECT is_closed INTO v_is_closed FROM public.cash_registers WHERE id = OLD.cash_register_id FOR UPDATE;
            IF v_is_closed THEN
                RAISE EXCEPTION 'Impossible de supprimer cette dépense car la caisse est clôturée.';
            END IF;

            DELETE FROM public.cash_transactions WHERE transaction_id = OLD.id;
        END IF;

        RETURN OLD;
    END IF;

    RETURN NULL;
END;
$function$;

-- 3. Drop legacy column and enforce strict status CHECK constraints on cash_registers
UPDATE public.cash_registers
SET status = CASE WHEN COALESCE(is_closed, false) THEN 'closed' ELSE 'open' END
WHERE status IS NULL OR status NOT IN ('open', 'closed');

ALTER TABLE public.cash_registers
    DROP COLUMN IF EXISTS pending_handover_amount;

ALTER TABLE public.cash_registers
    DROP CONSTRAINT IF EXISTS cash_registers_status_check;

ALTER TABLE public.cash_registers
    ADD CONSTRAINT cash_registers_status_check
    CHECK (status IN ('open', 'closed'));

ALTER TABLE public.cash_registers
    DROP CONSTRAINT IF EXISTS cash_registers_closed_status_consistency;

ALTER TABLE public.cash_registers
    ADD CONSTRAINT cash_registers_closed_status_consistency
    CHECK (
        (COALESCE(is_closed, false) = false AND COALESCE(status, 'open') = 'open')
        OR (is_closed = true AND status = 'closed')
    );
