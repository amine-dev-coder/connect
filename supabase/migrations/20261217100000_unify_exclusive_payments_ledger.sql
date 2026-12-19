-- ============================================================================
-- Unify Exclusive Payments (PE) into First-Class Accounting Ledger Rows
--   1. Upgrade execute_exclusive_payment & execute_supplier_exclusive_payment
--      so every PE inserts a real transactions row (category customer_payment /
--      supplier_payment, source = 'exclusive_payment', parent_transaction_id =
--      target invoice), avoids double-counting profiles.total_debt via
--      app.skip_debt_trigger, and delegates cashbox inflow/outflow cleanly to
--      trg_z_auto_cash_inflow_trigger / trg_z_auto_cash_outflow_trigger.
--   2. Add cancel_payment_by_transaction_atomic (supports both Cash and non-cash
--      Chèque/Virement, and both FIFO and Exclusive payments) and harden
--      cancel_payment_atomic, cancel_sale_transaction, cancel_purchase_transaction
--      to cleanly reverse linked exclusive payments.
--   3. Extend get_sales_history_workspace & get_purchase_history_workspace with
--      exclusive_payment filtering and parent_doc_ref metadata.
-- ============================================================================

-- 1A. Customer Exclusive Payment -> First-class customer_payment ledger row
DROP FUNCTION IF EXISTS public.execute_exclusive_payment(uuid, numeric, text, uuid, text, uuid);

CREATE OR REPLACE FUNCTION public.execute_exclusive_payment(
    p_transaction_id uuid,
    p_amount numeric,
    p_payment_method text,
    p_user_id uuid,
    p_reason text DEFAULT 'Non spécifié'::text,
    p_register_id uuid DEFAULT NULL::uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_actor_id UUID;
    v_clean_amount NUMERIC(15,2);
    v_is_cash BOOLEAN;
    v_payment_method TEXT;
    v_transaction RECORD;
    v_party_rec RECORD;
    v_remaining NUMERIC(15,2);
    v_current_debt NUMERIC(15,2) := 0;
    v_new_debt NUMERIC(15,2) := 0;
    v_register_id UUID := NULL;
    v_reg_rec RECORD;
    v_payment_tx_id UUID := gen_random_uuid();
    v_doc_ref TEXT;
    v_notes TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        v_actor_id := p_user_id;
    END IF;

    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant doit être supérieur à zéro.';
    END IF;

    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Utilisateur non authentifié.';
    END IF;

    v_is_cash := LOWER(BTRIM(COALESCE(p_payment_method, ''))) IN ('espèces', 'especes', 'cash');
    v_payment_method := CASE
        WHEN v_is_cash THEN 'Espèces'
        ELSE COALESCE(NULLIF(BTRIM(p_payment_method), ''), 'Espèces')
    END;

    -- Lock hierarchy: profiles first, then transactions
    SELECT id, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_party_rec
    FROM public.profiles p
    WHERE p.id = (SELECT party_id FROM public.transactions WHERE id = p_transaction_id)
    FOR UPDATE;

    SELECT * INTO v_transaction
    FROM public.transactions
    WHERE id = p_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Facture introuvable.';
    END IF;

    IF COALESCE(v_transaction.is_cancelled, false) THEN
        RAISE EXCEPTION 'Impossible d''encaisser une facture annulée.';
    END IF;

    IF v_transaction.category != 'sale' THEN
        RAISE EXCEPTION 'Paiement exclusif client réservé aux factures de vente.';
    END IF;

    v_remaining := ROUND(v_transaction.total_amount - COALESCE(v_transaction.amount_paid, 0), 2);
    IF v_clean_amount > v_remaining THEN
        RAISE EXCEPTION 'Le montant (%) dépasse le reste à payer (%) pour cette facture.', v_clean_amount, v_remaining;
    END IF;

    IF v_is_cash THEN
        IF p_register_id IS NOT NULL THEN
            SELECT id, driver_id, is_closed, COALESCE(status, 'open') AS status
            INTO v_reg_rec
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_rec.is_closed, false) OR v_reg_rec.status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            IF v_caller_role = 'driver' AND v_reg_rec.driver_id IS DISTINCT FROM v_actor_id THEN
                RAISE EXCEPTION 'Un livreur ne peut utiliser que sa propre caisse ouverte.';
            END IF;
            v_register_id := v_reg_rec.id;
        ELSE
            SELECT id INTO v_register_id
            FROM public.cash_registers
            WHERE driver_id = v_actor_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;

            IF v_register_id IS NULL AND v_caller_role = 'admin' THEN
                SELECT id INTO v_register_id
                FROM public.cash_registers
                WHERE type = 'admin'
                  AND is_closed = false
                  AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;
        END IF;

        IF v_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer cet encaissement en espèces.';
        END IF;
    END IF;

    IF v_transaction.party_id IS NOT NULL THEN
        v_current_debt := COALESCE(v_party_rec.total_debt, 0);
        v_new_debt := ROUND(v_current_debt - v_clean_amount, 2);
    END IF;

    v_doc_ref := '#FAC-' || UPPER(LEFT(REPLACE(p_transaction_id::text, '-', ''), 8));
    v_notes := NULLIF(BTRIM(COALESCE(p_reason, '')), '');
    IF v_notes IS NULL OR LOWER(v_notes) = 'non spécifié' THEN
        v_notes := 'Paiement exclusif ' || v_doc_ref;
    END IF;

    -- Update target invoice under app.skip_debt_trigger = 'true' so debt is
    -- adjusted ONCE when inserting the first-class customer_payment row below.
    PERFORM set_config('app.skip_debt_trigger', 'true', true);
    PERFORM set_config('app.skip_fifo_trigger', 'true', true);

    UPDATE public.transactions
    SET amount_paid = ROUND(COALESCE(amount_paid, 0) + v_clean_amount, 2)
    WHERE id = p_transaction_id;

    PERFORM set_config('app.skip_debt_trigger', 'false', true);

    -- trg_transactions_debt_update subtracts v_clean_amount;
    -- trg_z_auto_cash_inflow_trigger inserts cash_transactions if v_is_cash.
    INSERT INTO public.transactions (
        id, category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, created_by, driver_id, cash_register_id,
        parent_transaction_id, source, notes, payment_method, created_at
    ) VALUES (
        v_payment_tx_id, 'customer_payment', v_transaction.party_id,
        COALESCE(v_transaction.party_type, 'customer'),
        v_clean_amount, v_clean_amount, v_current_debt, v_new_debt,
        v_actor_id, v_actor_id, v_register_id,
        p_transaction_id, 'exclusive_payment', v_notes, v_payment_method, NOW()
    );

    PERFORM set_config('app.skip_fifo_trigger', 'false', true);

    INSERT INTO public.transaction_logs (
        transaction_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        p_transaction_id,
        v_actor_id,
        'EXCLUSIVE_PAYMENT',
        'PARTIAL_OR_UNPAID',
        'PAYMENT_APPLIED',
        v_notes,
        json_build_object(
            'payment_id', v_payment_tx_id,
            'bypassed_fifo', true,
            'amount_paid', v_clean_amount,
            'new_debt', v_new_debt,
            'target_invoice_id', p_transaction_id,
            'payment_method', v_payment_method,
            'register_id', v_register_id
        )
    );

    RETURN json_build_object(
        'success', true,
        'transaction_id', v_payment_tx_id,
        'new_debt', v_new_debt,
        'message', 'Paiement exclusif appliqué avec succès.'
    );
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    PERFORM set_config('app.skip_fifo_trigger', 'false', true);
    RAISE;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.execute_exclusive_payment(uuid, numeric, text, uuid, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.execute_exclusive_payment(uuid, numeric, text, uuid, text, uuid) TO service_role;


-- 1B. Supplier Exclusive Payment -> First-class supplier_payment ledger row
DROP FUNCTION IF EXISTS public.execute_supplier_exclusive_payment(uuid, numeric, text, uuid, text, uuid);

CREATE OR REPLACE FUNCTION public.execute_supplier_exclusive_payment(
    p_transaction_id uuid,
    p_amount numeric,
    p_payment_method text,
    p_user_id uuid,
    p_reason text DEFAULT 'Non spécifié'::text,
    p_register_id uuid DEFAULT NULL::uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_actor_id UUID;
    v_clean_amount NUMERIC(15,2);
    v_is_cash BOOLEAN;
    v_payment_method TEXT;
    v_transaction RECORD;
    v_party_rec RECORD;
    v_remaining NUMERIC(15,2);
    v_current_debt NUMERIC(15,2) := 0;
    v_new_debt NUMERIC(15,2) := 0;
    v_register_id UUID := NULL;
    v_register_balance NUMERIC(15,2) := 0;
    v_reg_rec RECORD;
    v_payment_tx_id UUID := gen_random_uuid();
    v_doc_ref TEXT;
    v_notes TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        v_actor_id := p_user_id;
    END IF;

    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant doit être supérieur à zéro.';
    END IF;

    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Utilisateur non authentifié.';
    END IF;

    v_is_cash := LOWER(BTRIM(COALESCE(p_payment_method, ''))) IN ('espèces', 'especes', 'cash');
    v_payment_method := CASE
        WHEN v_is_cash THEN 'Espèces'
        ELSE COALESCE(NULLIF(BTRIM(p_payment_method), ''), 'Espèces')
    END;

    -- Lock hierarchy: profiles first, then transactions
    SELECT id, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_party_rec
    FROM public.profiles p
    WHERE p.id = (SELECT party_id FROM public.transactions WHERE id = p_transaction_id)
    FOR UPDATE;

    SELECT * INTO v_transaction
    FROM public.transactions
    WHERE id = p_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Facture fournisseur introuvable.';
    END IF;

    IF COALESCE(v_transaction.is_cancelled, false) THEN
        RAISE EXCEPTION 'Impossible de payer une facture d''achat annulée.';
    END IF;

    IF v_transaction.category != 'purchase' THEN
        RAISE EXCEPTION 'Paiement exclusif fournisseur réservé aux factures d''achat.';
    END IF;

    v_remaining := ROUND(v_transaction.total_amount - COALESCE(v_transaction.amount_paid, 0), 2);
    IF v_clean_amount > v_remaining THEN
        RAISE EXCEPTION 'Le montant (%) dépasse le reste à payer (%) pour cette facture.', v_clean_amount, v_remaining;
    END IF;

    IF v_is_cash THEN
        IF p_register_id IS NOT NULL THEN
            SELECT id, driver_id, is_closed, COALESCE(status, 'open') AS status,
                   ROUND(COALESCE(current_balance, 0), 2) AS current_balance
            INTO v_reg_rec
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_rec.is_closed, false) OR v_reg_rec.status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            IF v_caller_role = 'driver' AND v_reg_rec.driver_id IS DISTINCT FROM v_actor_id THEN
                RAISE EXCEPTION 'Un livreur ne peut utiliser que sa propre caisse ouverte.';
            END IF;
            v_register_id := v_reg_rec.id;
            v_register_balance := v_reg_rec.current_balance;
        ELSE
            SELECT id, ROUND(COALESCE(current_balance, 0), 2)
            INTO v_register_id, v_register_balance
            FROM public.cash_registers
            WHERE driver_id = v_actor_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;

            IF v_register_id IS NULL AND v_caller_role = 'admin' THEN
                SELECT id, ROUND(COALESCE(current_balance, 0), 2)
                INTO v_register_id, v_register_balance
                FROM public.cash_registers
                WHERE type = 'admin'
                  AND is_closed = false
                  AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;
        END IF;

        IF v_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer ce décaissement en espèces.';
        END IF;

        IF v_register_balance < v_clean_amount THEN
            RAISE EXCEPTION 'Fonds insuffisants en caisse (Solde: % DA, Demandé: % DA).', v_register_balance, v_clean_amount;
        END IF;
    END IF;

    IF v_transaction.party_id IS NOT NULL THEN
        v_current_debt := COALESCE(v_party_rec.total_debt, 0);
        v_new_debt := ROUND(v_current_debt - v_clean_amount, 2);
    END IF;

    v_doc_ref := '#ACH-' || UPPER(LEFT(REPLACE(p_transaction_id::text, '-', ''), 8));
    v_notes := NULLIF(BTRIM(COALESCE(p_reason, '')), '');
    IF v_notes IS NULL OR LOWER(v_notes) = 'non spécifié' THEN
        v_notes := 'Paiement exclusif ' || v_doc_ref;
    END IF;

    PERFORM set_config('app.skip_debt_trigger', 'true', true);
    PERFORM set_config('app.skip_fifo_trigger', 'true', true);

    UPDATE public.transactions
    SET amount_paid = ROUND(COALESCE(amount_paid, 0) + v_clean_amount, 2)
    WHERE id = p_transaction_id;

    PERFORM set_config('app.skip_debt_trigger', 'false', true);

    -- trg_transactions_debt_update subtracts v_clean_amount;
    -- trg_z_auto_cash_outflow_trigger inserts cash_transactions if v_is_cash.
    INSERT INTO public.transactions (
        id, category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, created_by, driver_id, cash_register_id,
        parent_transaction_id, source, notes, payment_method, created_at
    ) VALUES (
        v_payment_tx_id, 'supplier_payment', v_transaction.party_id,
        COALESCE(v_transaction.party_type, 'supplier'),
        v_clean_amount, v_clean_amount, v_current_debt, v_new_debt,
        v_actor_id, v_actor_id, v_register_id,
        p_transaction_id, 'exclusive_payment', v_notes, v_payment_method, NOW()
    );

    PERFORM set_config('app.skip_fifo_trigger', 'false', true);

    INSERT INTO public.transaction_logs (
        transaction_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        p_transaction_id,
        v_actor_id,
        'EXCLUSIVE_PAYMENT',
        'PARTIAL_OR_UNPAID',
        'PAYMENT_APPLIED',
        v_notes,
        json_build_object(
            'payment_id', v_payment_tx_id,
            'bypassed_fifo', true,
            'amount_paid', v_clean_amount,
            'new_debt', v_new_debt,
            'target_invoice_id', p_transaction_id,
            'payment_method', v_payment_method,
            'register_id', v_register_id
        )
    );

    RETURN json_build_object(
        'success', true,
        'transaction_id', v_payment_tx_id,
        'new_debt', v_new_debt,
        'message', 'Paiement exclusif fournisseur appliqué avec succès.'
    );
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    PERFORM set_config('app.skip_fifo_trigger', 'false', true);
    RAISE;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.execute_supplier_exclusive_payment(uuid, numeric, text, uuid, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.execute_supplier_exclusive_payment(uuid, numeric, text, uuid, text, uuid) TO service_role;


-- 2A. Unified Transaction-Level Payment Cancellation (supports Cash AND Chèque/Virement, FIFO AND Exclusive)
CREATE OR REPLACE FUNCTION public.cancel_payment_by_transaction_atomic(
    p_transaction_id uuid,
    p_user_id uuid,
    p_reason text DEFAULT 'Annulation manuelle'::text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_actor_id UUID;
    v_payment RECORD;
    v_alloc RECORD;
    v_alloc_amt NUMERIC(15,2);
    v_cash_tx RECORD;
    v_target_register_id UUID;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RETURN json_build_object('success', false, 'message', 'Accès refusé.');
        END IF;
        v_actor_id := v_caller;
    ELSE
        v_actor_id := p_user_id;
    END IF;

    IF v_actor_id IS NULL THEN
        RETURN json_build_object('success', false, 'message', 'Utilisateur non authentifié.');
    END IF;

    -- Lock hierarchy: profiles first, then transactions
    PERFORM 1
    FROM public.profiles p
    WHERE p.id = (SELECT party_id FROM public.transactions WHERE id = p_transaction_id)
    FOR UPDATE;

    SELECT * INTO v_payment
    FROM public.transactions
    WHERE id = p_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN json_build_object('success', false, 'message', 'Paiement introuvable.');
    END IF;

    IF v_payment.category NOT IN ('customer_payment', 'supplier_payment') THEN
        RETURN json_build_object('success', false, 'message', 'Cette procédure est réservée aux règlements client ou fournisseur.');
    END IF;

    IF COALESCE(v_payment.is_cancelled, false) THEN
        RETURN json_build_object('success', false, 'message', 'Ce paiement est déjà annulé.');
    END IF;

    -- Unallocate target invoice(s) under skip_debt_trigger = 'true'
    PERFORM set_config('app.skip_debt_trigger', 'true', true);

    IF v_payment.parent_transaction_id IS NOT NULL THEN
        PERFORM 1 FROM public.transactions WHERE id = v_payment.parent_transaction_id FOR UPDATE;
        UPDATE public.transactions
        SET amount_paid = GREATEST(0, ROUND(COALESCE(amount_paid, 0) - COALESCE(v_payment.total_amount, 0), 2))
        WHERE id = v_payment.parent_transaction_id;
    ELSE
        FOR v_alloc IN
            SELECT tl.transaction_id AS invoice_id,
                   ROUND(COALESCE((tl.metadata->>'allocated_amount')::NUMERIC, 0), 2) AS allocated_amount
            FROM public.transaction_logs tl
            WHERE tl.action_type = 'FIFO_ALLOCATION'
              AND tl.metadata->>'payment_id' = v_payment.id::text
        LOOP
            v_alloc_amt := v_alloc.allocated_amount;
            IF v_alloc_amt > 0 THEN
                UPDATE public.transactions
                SET amount_paid = GREATEST(0, ROUND(COALESCE(amount_paid, 0) - v_alloc_amt, 2))
                WHERE id = v_alloc.invoice_id;
            END IF;
        END LOOP;
    END IF;

    PERFORM set_config('app.skip_debt_trigger', 'false', true);

    -- Reverse any associated cash_transactions (if cash; zero rows for Chèque/Virement)
    FOR v_cash_tx IN
        SELECT * FROM public.cash_transactions
        WHERE transaction_id = v_payment.id
          AND COALESCE(type, '') NOT IN ('reversal', 'refund')
        FOR UPDATE
    LOOP
        IF EXISTS (
            SELECT 1 FROM public.cash_transactions r
            WHERE r.linked_transaction_id = v_cash_tx.id AND r.type IN ('reversal', 'refund')
        ) THEN
            CONTINUE;
        END IF;

        v_target_register_id := NULL;
        IF v_cash_tx.register_id IS NOT NULL THEN
            SELECT is_closed, COALESCE(status, 'open')
            INTO v_reg_closed, v_reg_status
            FROM public.cash_registers
            WHERE id = v_cash_tx.register_id
            FOR UPDATE;

            IF FOUND AND NOT v_reg_closed AND v_reg_status = 'open' THEN
                v_target_register_id := v_cash_tx.register_id;
            END IF;
        END IF;

        IF v_target_register_id IS NULL THEN
            SELECT id INTO v_target_register_id
            FROM public.cash_registers
            WHERE driver_id = v_actor_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_target_register_id IS NULL THEN
            SELECT id INTO v_target_register_id
            FROM public.cash_registers
            WHERE type = 'admin'
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY created_at ASC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_target_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer la contre-passation en espèces.';
        END IF;

        INSERT INTO public.cash_transactions (
            register_id, transaction_id, linked_transaction_id,
            title, amount, is_inflow, type, category, timestamp
        ) VALUES (
            v_target_register_id,
            v_payment.id,
            v_cash_tx.id,
            'Annulation Paiement: ' || COALESCE(v_cash_tx.title, ''),
            ROUND(v_cash_tx.amount, 2),
            NOT v_cash_tx.is_inflow,
            'reversal',
            'reversal',
            NOW()
        );
    END LOOP;

    -- Setting is_cancelled = true fires trg_update_profile_debt once to restore party debt
    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = v_actor_id,
        cancellation_reason = COALESCE(NULLIF(BTRIM(p_reason), ''), 'Annulation manuelle')
    WHERE id = v_payment.id;

    INSERT INTO public.transaction_logs (
        transaction_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_payment.id,
        v_actor_id,
        'CANCEL_PAYMENT',
        'PAID',
        'PAYMENT_CANCELLED',
        COALESCE(NULLIF(BTRIM(p_reason), ''), 'Annulation manuelle'),
        json_build_object(
            'amount_reversed', v_payment.total_amount,
            'source', v_payment.source,
            'parent_transaction_id', v_payment.parent_transaction_id,
            'payment_method', v_payment.payment_method
        )
    );

    RETURN json_build_object('success', true, 'message', 'Paiement annulé avec succès.');
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    RETURN json_build_object('success', false, 'message', SQLERRM);
END;
$function$;

GRANT EXECUTE ON FUNCTION public.cancel_payment_by_transaction_atomic(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_payment_by_transaction_atomic(uuid, uuid, text) TO service_role;


-- 2B. Harden cancel_payment_atomic so cashbox-triggered cancellations also unallocate exclusive payments
CREATE OR REPLACE FUNCTION public.cancel_payment_atomic(
    p_cash_transaction_id uuid,
    p_user_id uuid,
    p_reason text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_cash_tx RECORD;
    v_transaction RECORD;
    v_amount NUMERIC(15,2);
    v_target_register_id UUID;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
    v_alloc RECORD;
    v_alloc_amt NUMERIC(15,2);
BEGIN
    IF p_user_id IS NULL THEN
        RAISE EXCEPTION 'Utilisateur non authentifié.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.cash_transactions
        WHERE linked_transaction_id = p_cash_transaction_id
          AND type = 'reversal'
    ) THEN
        RAISE EXCEPTION 'Ce mouvement de caisse a déjà été annulé.';
    END IF;

    SELECT * INTO v_cash_tx
    FROM public.cash_transactions
    WHERE id = p_cash_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Paiement introuvable.';
    END IF;

    IF v_cash_tx.type = 'reversal' THEN
        RAISE EXCEPTION 'Impossible d''annuler une écriture de contre-passation.';
    END IF;

    v_amount := ROUND(v_cash_tx.amount, 2);

    IF v_cash_tx.transaction_id IS NOT NULL THEN
        PERFORM 1
        FROM public.profiles p
        WHERE p.id = (SELECT party_id FROM public.transactions WHERE id = v_cash_tx.transaction_id)
        FOR UPDATE;

        SELECT * INTO v_transaction
        FROM public.transactions
        WHERE id = v_cash_tx.transaction_id
        FOR UPDATE;

        IF FOUND AND NOT COALESCE(v_transaction.is_cancelled, false) THEN
            IF v_transaction.category IN ('customer_payment', 'supplier_payment') THEN
                PERFORM set_config('app.skip_debt_trigger', 'true', true);
                IF v_transaction.parent_transaction_id IS NOT NULL THEN
                    PERFORM 1 FROM public.transactions WHERE id = v_transaction.parent_transaction_id FOR UPDATE;
                    UPDATE public.transactions
                    SET amount_paid = GREATEST(0, ROUND(COALESCE(amount_paid, 0) - COALESCE(v_transaction.total_amount, 0), 2))
                    WHERE id = v_transaction.parent_transaction_id;
                ELSE
                    FOR v_alloc IN
                        SELECT tl.transaction_id AS invoice_id,
                               ROUND(COALESCE((tl.metadata->>'allocated_amount')::NUMERIC, 0), 2) AS allocated_amount
                        FROM public.transaction_logs tl
                        WHERE tl.action_type = 'FIFO_ALLOCATION'
                          AND tl.metadata->>'payment_id' = v_transaction.id::text
                    LOOP
                        v_alloc_amt := v_alloc.allocated_amount;
                        IF v_alloc_amt > 0 THEN
                            UPDATE public.transactions
                            SET amount_paid = GREATEST(0, ROUND(COALESCE(amount_paid, 0) - v_alloc_amt, 2))
                            WHERE id = v_alloc.invoice_id;
                        END IF;
                    END LOOP;
                END IF;
                PERFORM set_config('app.skip_debt_trigger', 'false', true);

                UPDATE public.transactions
                SET is_cancelled = true,
                    cancelled_at = NOW(),
                    cancelled_by = p_user_id,
                    cancellation_reason = p_reason
                WHERE id = v_transaction.id;
            ELSE
                UPDATE public.transactions
                SET amount_paid = GREATEST(0, ROUND(COALESCE(amount_paid, 0) - v_amount, 2))
                WHERE id = v_transaction.id;
            END IF;
        END IF;
    END IF;

    IF v_cash_tx.register_id IS NOT NULL THEN
        SELECT is_closed, COALESCE(status, 'open')
        INTO v_reg_closed, v_reg_status
        FROM public.cash_registers
        WHERE id = v_cash_tx.register_id
        FOR UPDATE;

        IF FOUND AND NOT v_reg_closed AND v_reg_status = 'open' THEN
            v_target_register_id := v_cash_tx.register_id;
        END IF;
    END IF;

    IF v_target_register_id IS NULL THEN
        SELECT id INTO v_target_register_id
        FROM public.cash_registers
        WHERE driver_id = p_user_id
          AND is_closed = false
          AND COALESCE(status, 'open') = 'open'
        ORDER BY date DESC, created_at DESC
        LIMIT 1
        FOR UPDATE;
    END IF;

    IF v_target_register_id IS NULL THEN
        SELECT id INTO v_target_register_id
        FROM public.cash_registers
        WHERE type = 'admin'
          AND is_closed = false
          AND COALESCE(status, 'open') = 'open'
        ORDER BY created_at ASC
        LIMIT 1
        FOR UPDATE;
    END IF;

    IF v_target_register_id IS NULL THEN
        RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer la contre-passation en espèces.';
    END IF;

    INSERT INTO public.cash_transactions (
        register_id, transaction_id, linked_transaction_id,
        title, amount, is_inflow, type, category, timestamp
    ) VALUES (
        v_target_register_id,
        v_cash_tx.transaction_id,
        p_cash_transaction_id,
        'Annulation Paiement: ' || COALESCE(v_cash_tx.title, ''),
        v_amount,
        NOT v_cash_tx.is_inflow,
        'reversal',
        'reversal',
        NOW()
    );

    INSERT INTO public.transaction_logs (
        transaction_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_cash_tx.transaction_id,
        p_user_id,
        'CANCEL_PAYMENT',
        'PAID',
        'PAYMENT_CANCELLED',
        p_reason,
        json_build_object(
            'cash_transaction_id', p_cash_transaction_id,
            'amount_reversed', v_amount,
            'reversal_register_id', v_target_register_id
        )
    );

    RETURN json_build_object('success', true, 'message', 'Paiement annulé avec succès (contre-passation enregistrée).');
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    RETURN json_build_object('success', false, 'message', SQLERRM);
END;
$function$;


-- 2C. Update cancel_sale_transaction to auto-reverse any linked active exclusive_payment rows
CREATE OR REPLACE FUNCTION public.cancel_sale_transaction(
    p_transaction_id uuid,
    p_user_id uuid,
    p_reason text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_transaction RECORD;
    v_item RECORD;
    v_pe RECORD;
    v_cash_tx RECORD;
    v_batch_count INT;
    v_target_register_id UUID;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
BEGIN
    -- Lock hierarchy: profiles first, then transactions
    PERFORM 1
    FROM public.profiles p
    WHERE p.id = (SELECT party_id FROM public.transactions WHERE id = p_transaction_id)
    FOR UPDATE;

    SELECT * INTO v_transaction
    FROM public.transactions
    WHERE id = p_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN json_build_object('success', false, 'message', 'Transaction introuvable.');
    END IF;
    IF COALESCE(v_transaction.is_cancelled, false) THEN
        RETURN json_build_object('success', false, 'message', 'La transaction est déjà annulée.');
    END IF;
    IF v_transaction.category != 'sale' THEN
        RETURN json_build_object('success', false, 'message', 'Cette procédure est réservée aux ventes.');
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.transaction_items
        WHERE transaction_id = p_transaction_id AND COALESCE(returned_quantity, 0) > 0
    ) THEN
        RAISE EXCEPTION 'Impossible d''annuler cette vente car des articles ont déjà fait l''objet d''un Avoir. Annulez d''abord les avoirs associés.';
    END IF;

    SELECT COUNT(*) INTO v_batch_count
    FROM public.inventory_consumptions ic
    JOIN public.inventory_batches ib ON ic.batch_id = ib.id
    WHERE ic.transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id)
      AND (ib.remaining_quantity + ic.quantity_consumed) < ib.original_quantity;

    IF v_batch_count > 0 THEN
        RAISE EXCEPTION 'Impossible d''annuler cette vente car les produits proviennent de lots qui ont été altérés ou consommés par la suite. Veuillez utiliser un Avoir Client.';
    END IF;

    -- Auto-reverse any linked active exclusive_payment children on this sale
    FOR v_pe IN
        SELECT * FROM public.transactions
        WHERE parent_transaction_id = p_transaction_id
          AND category = 'customer_payment'
          AND COALESCE(is_cancelled, false) = false
        FOR UPDATE
    LOOP
        PERFORM set_config('app.skip_debt_trigger', 'true', true);
        UPDATE public.transactions
        SET amount_paid = GREATEST(0, ROUND(COALESCE(amount_paid, 0) - COALESCE(v_pe.total_amount, 0), 2))
        WHERE id = p_transaction_id;
        PERFORM set_config('app.skip_debt_trigger', 'false', true);

        FOR v_cash_tx IN
            SELECT * FROM public.cash_transactions
            WHERE transaction_id = v_pe.id
              AND COALESCE(type, '') NOT IN ('reversal', 'refund')
            FOR UPDATE
        LOOP
            IF EXISTS (
                SELECT 1 FROM public.cash_transactions r
                WHERE r.linked_transaction_id = v_cash_tx.id AND r.type IN ('reversal', 'refund')
            ) THEN
                CONTINUE;
            END IF;

            v_target_register_id := NULL;
            IF v_cash_tx.register_id IS NOT NULL THEN
                SELECT is_closed, COALESCE(status, 'open')
                INTO v_reg_closed, v_reg_status
                FROM public.cash_registers
                WHERE id = v_cash_tx.register_id
                FOR UPDATE;

                IF FOUND AND NOT v_reg_closed AND v_reg_status = 'open' THEN
                    v_target_register_id := v_cash_tx.register_id;
                END IF;
            END IF;

            IF v_target_register_id IS NULL THEN
                SELECT id INTO v_target_register_id
                FROM public.cash_registers
                WHERE driver_id = p_user_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY date DESC, created_at DESC
                LIMIT 1
                FOR UPDATE;
            END IF;

            IF v_target_register_id IS NULL THEN
                SELECT id INTO v_target_register_id
                FROM public.cash_registers
                WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;

            IF v_target_register_id IS NULL THEN
                RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour rembourser le paiement exclusif lié.';
            END IF;

            INSERT INTO public.cash_transactions (
                register_id, transaction_id, linked_transaction_id, title, amount, is_inflow, type, category, timestamp
            ) VALUES (
                v_target_register_id,
                v_pe.id,
                v_cash_tx.id,
                'Remboursement PE suite à annulation Vente',
                ROUND(v_cash_tx.amount, 2),
                NOT v_cash_tx.is_inflow,
                'refund',
                'refund',
                NOW()
            );
        END LOOP;

        UPDATE public.transactions
        SET is_cancelled = true,
            cancelled_at = NOW(),
            cancelled_by = p_user_id,
            cancellation_reason = 'Annulation facture parente: ' || COALESCE(p_reason, '')
        WHERE id = v_pe.id;

        INSERT INTO public.transaction_logs (transaction_id, user_id, action_type, old_status, new_status, reason)
        VALUES (v_pe.id, p_user_id, 'CANCEL_PAYMENT', 'PAID', 'PAYMENT_CANCELLED', 'Annulation facture parente');
    END LOOP;

    -- Restore FIFO batches (trg_inventory_snapshot_batches updates products.stock_actuel automatically)
    FOR v_item IN
        SELECT ic.id AS consumption_id, ic.batch_id, ic.quantity_consumed
        FROM public.inventory_consumptions ic
        WHERE ic.transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id)
        FOR UPDATE
    LOOP
        UPDATE public.inventory_batches
        SET remaining_quantity = remaining_quantity + v_item.quantity_consumed
        WHERE id = v_item.batch_id;
    END LOOP;

    DELETE FROM public.inventory_consumptions
    WHERE transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id);

    DELETE FROM public.inventory_batches
    WHERE transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id)
      AND original_quantity < 0;

    -- Compensating cash movements for upfront payment on the sale itself
    FOR v_cash_tx IN
        SELECT * FROM public.cash_transactions
        WHERE transaction_id = p_transaction_id
          AND COALESCE(type, '') NOT IN ('reversal', 'refund')
        FOR UPDATE
    LOOP
        IF EXISTS (
            SELECT 1 FROM public.cash_transactions r
            WHERE r.linked_transaction_id = v_cash_tx.id AND r.type IN ('reversal', 'refund')
        ) THEN
            CONTINUE;
        END IF;

        v_target_register_id := NULL;
        IF v_cash_tx.register_id IS NOT NULL THEN
            SELECT is_closed, COALESCE(status, 'open')
            INTO v_reg_closed, v_reg_status
            FROM public.cash_registers
            WHERE id = v_cash_tx.register_id
            FOR UPDATE;

            IF FOUND AND NOT v_reg_closed AND v_reg_status = 'open' THEN
                v_target_register_id := v_cash_tx.register_id;
            END IF;
        END IF;

        IF v_target_register_id IS NULL THEN
            SELECT id INTO v_target_register_id
            FROM public.cash_registers
            WHERE driver_id = p_user_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_target_register_id IS NULL THEN
            SELECT id INTO v_target_register_id
            FROM public.cash_registers
            WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY created_at ASC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_target_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer le remboursement en espèces.';
        END IF;

        INSERT INTO public.cash_transactions (
            register_id, transaction_id, linked_transaction_id, title, amount, is_inflow, type, category
        ) VALUES (
            v_target_register_id,
            p_transaction_id,
            v_cash_tx.id,
            'Remboursement suite à annulation de Vente',
            ROUND(v_cash_tx.amount, 2),
            NOT v_cash_tx.is_inflow,
            'refund',
            'refund'
        );
    END LOOP;

    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = p_user_id,
        cancellation_reason = p_reason
    WHERE id = p_transaction_id;

    INSERT INTO public.transaction_logs (transaction_id, user_id, action_type, old_status, new_status, reason)
    VALUES (p_transaction_id, p_user_id, 'CANCEL_SALE', 'VALIDATED', 'CANCELLED', p_reason);

    RETURN json_build_object('success', true, 'message', 'Vente annulée avec succès, stocks restitués et paiements remboursés.');
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    RAISE EXCEPTION 'Erreur lors de l''annulation de la vente: %', SQLERRM;
END;
$function$;


-- 2D. Update cancel_purchase_transaction to auto-reverse any linked active exclusive_payment rows
CREATE OR REPLACE FUNCTION public.cancel_purchase_transaction(
    p_transaction_id uuid,
    p_user_id uuid,
    p_reason text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_transaction RECORD;
    v_item RECORD;
    v_pe RECORD;
    v_cash_tx RECORD;
    v_batch_count INT;
    v_target_register_id UUID;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
BEGIN
    PERFORM 1
    FROM public.profiles p
    WHERE p.id = (SELECT party_id FROM public.transactions WHERE id = p_transaction_id)
    FOR UPDATE;

    SELECT * INTO v_transaction
    FROM public.transactions
    WHERE id = p_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN json_build_object('success', false, 'message', 'Transaction introuvable.');
    END IF;
    IF COALESCE(v_transaction.is_cancelled, false) THEN
        RETURN json_build_object('success', false, 'message', 'La transaction est déjà annulée.');
    END IF;
    IF v_transaction.category != 'purchase' THEN
        RETURN json_build_object('success', false, 'message', 'Cette procédure est réservée aux achats.');
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.transaction_items
        WHERE transaction_id = p_transaction_id AND COALESCE(returned_quantity, 0) > 0
    ) THEN
        RAISE EXCEPTION 'Impossible d''annuler cet achat car des articles ont déjà fait l''objet d''un Avoir Fournisseur. Annulez d''abord les avoirs associés.';
    END IF;

    SELECT COUNT(*) INTO v_batch_count
    FROM public.inventory_batches
    WHERE transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id)
      AND remaining_quantity < original_quantity;

    IF v_batch_count > 0 THEN
        RAISE EXCEPTION 'Impossible d''annuler cet achat car certains produits ont déjà été revendus (FIFO entamé). Veuillez utiliser un Avoir Fournisseur.';
    END IF;

    -- Auto-reverse any linked active exclusive_payment children on this purchase
    FOR v_pe IN
        SELECT * FROM public.transactions
        WHERE parent_transaction_id = p_transaction_id
          AND category = 'supplier_payment'
          AND COALESCE(is_cancelled, false) = false
        FOR UPDATE
    LOOP
        PERFORM set_config('app.skip_debt_trigger', 'true', true);
        UPDATE public.transactions
        SET amount_paid = GREATEST(0, ROUND(COALESCE(amount_paid, 0) - COALESCE(v_pe.total_amount, 0), 2))
        WHERE id = p_transaction_id;
        PERFORM set_config('app.skip_debt_trigger', 'false', true);

        FOR v_cash_tx IN
            SELECT * FROM public.cash_transactions
            WHERE transaction_id = v_pe.id
              AND COALESCE(type, '') NOT IN ('reversal', 'refund')
            FOR UPDATE
        LOOP
            IF EXISTS (
                SELECT 1 FROM public.cash_transactions r
                WHERE r.linked_transaction_id = v_cash_tx.id AND r.type IN ('reversal', 'refund')
            ) THEN
                CONTINUE;
            END IF;

            v_target_register_id := NULL;
            IF v_cash_tx.register_id IS NOT NULL THEN
                SELECT is_closed, COALESCE(status, 'open')
                INTO v_reg_closed, v_reg_status
                FROM public.cash_registers
                WHERE id = v_cash_tx.register_id
                FOR UPDATE;

                IF FOUND AND NOT v_reg_closed AND v_reg_status = 'open' THEN
                    v_target_register_id := v_cash_tx.register_id;
                END IF;
            END IF;

            IF v_target_register_id IS NULL THEN
                SELECT id INTO v_target_register_id
                FROM public.cash_registers
                WHERE driver_id = p_user_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY date DESC, created_at DESC
                LIMIT 1
                FOR UPDATE;
            END IF;

            IF v_target_register_id IS NULL THEN
                SELECT id INTO v_target_register_id
                FROM public.cash_registers
                WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;

            IF v_target_register_id IS NULL THEN
                RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour annuler le paiement exclusif fournisseur lié.';
            END IF;

            INSERT INTO public.cash_transactions (
                register_id, transaction_id, linked_transaction_id, title, amount, is_inflow, type, category, timestamp
            ) VALUES (
                v_target_register_id,
                v_pe.id,
                v_cash_tx.id,
                'Remboursement PE suite à annulation Achat',
                ROUND(v_cash_tx.amount, 2),
                NOT v_cash_tx.is_inflow,
                'refund',
                'refund',
                NOW()
            );
        END LOOP;

        UPDATE public.transactions
        SET is_cancelled = true,
            cancelled_at = NOW(),
            cancelled_by = p_user_id,
            cancellation_reason = 'Annulation achat parent: ' || COALESCE(p_reason, '')
        WHERE id = v_pe.id;

        INSERT INTO public.transaction_logs (transaction_id, user_id, action_type, old_status, new_status, reason)
        VALUES (v_pe.id, p_user_id, 'CANCEL_PAYMENT', 'PAID', 'PAYMENT_CANCELLED', 'Annulation achat parent');
    END LOOP;

    FOR v_item IN SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id FOR UPDATE
    LOOP
        DELETE FROM public.inventory_batches WHERE transaction_item_id = v_item.id;
    END LOOP;

    FOR v_cash_tx IN
        SELECT * FROM public.cash_transactions
        WHERE transaction_id = p_transaction_id
          AND COALESCE(type, '') NOT IN ('reversal', 'refund')
        FOR UPDATE
    LOOP
        IF EXISTS (
            SELECT 1 FROM public.cash_transactions r
            WHERE r.linked_transaction_id = v_cash_tx.id AND r.type IN ('reversal', 'refund')
        ) THEN
            CONTINUE;
        END IF;

        v_target_register_id := NULL;
        IF v_cash_tx.register_id IS NOT NULL THEN
            SELECT is_closed, COALESCE(status, 'open')
            INTO v_reg_closed, v_reg_status
            FROM public.cash_registers
            WHERE id = v_cash_tx.register_id
            FOR UPDATE;

            IF FOUND AND NOT v_reg_closed AND v_reg_status = 'open' THEN
                v_target_register_id := v_cash_tx.register_id;
            END IF;
        END IF;

        IF v_target_register_id IS NULL THEN
            SELECT id INTO v_target_register_id
            FROM public.cash_registers
            WHERE driver_id = p_user_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_target_register_id IS NULL THEN
            SELECT id INTO v_target_register_id
            FROM public.cash_registers
            WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY created_at ASC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_target_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer le remboursement fournisseur.';
        END IF;

        INSERT INTO public.cash_transactions (
            register_id, transaction_id, linked_transaction_id, title, amount, is_inflow, type, category
        ) VALUES (
            v_target_register_id,
            p_transaction_id,
            v_cash_tx.id,
            'Remboursement suite à annulation d''Achat',
            ROUND(v_cash_tx.amount, 2),
            NOT v_cash_tx.is_inflow,
            'refund',
            'refund'
        );
    END LOOP;

    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = p_user_id,
        cancellation_reason = p_reason
    WHERE id = p_transaction_id;

    INSERT INTO public.transaction_logs (transaction_id, user_id, action_type, old_status, new_status, reason)
    VALUES (p_transaction_id, p_user_id, 'CANCEL_PURCHASE', 'VALIDATED', 'CANCELLED', p_reason);

    RETURN json_build_object('success', true, 'message', 'Achat annulé avec succès, lots supprimés et trésorerie régularisée.');
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    RAISE EXCEPTION 'Erreur lors de l''annulation de l''achat: %', SQLERRM;
END;
$function$;


-- 3A. Extend get_sales_history_workspace for Paiement Exclusif (PE) filtering & parent_doc_ref
CREATE OR REPLACE FUNCTION public.get_sales_history_workspace(
    p_category text DEFAULT 'sale'::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_status text DEFAULT 'Tous'::text,
    p_payment_method text DEFAULT 'Tous'::text,
    p_source text DEFAULT 'Tous'::text,
    p_driver_id uuid DEFAULT NULL::uuid,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 25
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_cat TEXT;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_search TEXT;
    v_status TEXT;
    v_pm TEXT;
    v_source TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_summary JSONB;
    v_total_count INT := 0;
    v_tab_total_amount NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_drivers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles
            WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;

        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : droits administrateur requis.';
        END IF;
    END IF;

    v_cat := CASE
        WHEN LOWER(COALESCE(p_category, 'sale')) IN ('sale', 'sale_return', 'customer_payment')
            THEN LOWER(p_category)
        ELSE 'sale'
    END;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Tous');
    v_pm := COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Tous');
    v_source := COALESCE(NULLIF(BTRIM(COALESCE(p_source, '')), ''), 'Tous');

    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 25), 1), 10000);
    v_offset := (v_page - 1) * v_page_size;

    WITH base_filtered AS (
        SELECT
            t.id,
            t.category,
            t.party_id,
            t.party_type,
            ROUND(COALESCE(t.total_amount, 0), 2) AS total_amount,
            ROUND(COALESCE(t.amount_paid, 0), 2) AS amount_paid,
            ROUND(COALESCE(t.debt_before, 0), 2) AS debt_before,
            ROUND(COALESCE(t.debt_after, 0), 2) AS debt_after,
            t.created_by,
            t.driver_id,
            t.source,
            t.notes,
            ROUND(COALESCE(t.discount, 0), 2) AS discount,
            t.order_id,
            t.payment_method,
            t.created_at,
            t.parent_transaction_id,
            COALESCE(t.is_cancelled, false) AS is_cancelled,
            t.cancelled_at,
            t.cancelled_by,
            t.cancellation_reason,
            t.expense_category_id,
            t.cash_register_id,
            p.name AS party_name,
            p.phone AS party_phone,
            d.name AS driver_name,
            cb.name AS created_by_name,
            po.id AS pre_order_id,
            CASE
                WHEN t.parent_transaction_id IS NOT NULL AND t.category = 'customer_payment'
                    THEN '#FAC-' || UPPER(LEFT(REPLACE(t.parent_transaction_id::text, '-', ''), 8))
                WHEN t.parent_transaction_id IS NOT NULL
                    THEN '#AVR-' || UPPER(LEFT(REPLACE(t.parent_transaction_id::text, '-', ''), 8))
                ELSE NULL
            END AS parent_doc_ref,
            GREATEST(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2), 0) AS remaining_amount,
            CASE
                WHEN COALESCE(t.is_cancelled, false) THEN 'Annulée'
                WHEN t.category = 'sale_return' THEN 'Validé'
                WHEN t.category = 'customer_payment' THEN 'Encaissé'
                WHEN ROUND(COALESCE(t.amount_paid, 0), 2) >= ROUND(COALESCE(t.total_amount, 0), 2) THEN 'Payée'
                WHEN ROUND(COALESCE(t.amount_paid, 0), 2) > 0 THEN 'Partielle'
                ELSE 'Impayée'
            END AS computed_status
        FROM public.transactions t
        LEFT JOIN public.profiles p ON t.party_id = p.id
        LEFT JOIN public.profiles d ON t.driver_id = d.id
        LEFT JOIN public.profiles cb ON t.created_by = cb.id
        LEFT JOIN LATERAL (
            SELECT pr.id
            FROM public.pre_orders pr
            WHERE pr.converted_transaction_id = t.id
            LIMIT 1
        ) po ON true
        WHERE t.category IN ('sale', 'sale_return', 'customer_payment')
          AND (v_utc_start IS NULL OR t.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR t.created_at < v_utc_end)
          AND (p_driver_id IS NULL OR t.driver_id = p_driver_id)
          AND (
              v_pm = 'Tous'
              OR (v_pm = 'Espèces' AND LOWER(COALESCE(t.payment_method, '')) IN ('espèces', 'especes', 'cash'))
              OR (v_pm = 'Chèque' AND LOWER(COALESCE(t.payment_method, '')) IN ('chèque', 'cheque', 'check'))
              OR (v_pm = 'Virement' AND LOWER(COALESCE(t.payment_method, '')) IN ('virement', 'transfer', 'bank_transfer'))
              OR (v_pm = 'TPE / Carte' AND LOWER(COALESCE(t.payment_method, '')) IN ('tpe', 'carte bancaire', 'carte', 'card'))
              OR LOWER(COALESCE(t.payment_method, '')) = LOWER(v_pm)
          )
          AND (
              v_source = 'Tous'
              OR (v_source = 'Vente Bureau (ERP)' AND LOWER(COALESCE(t.source, '')) = 'desktop_sale')
              OR (v_source = 'Vente Directe Mobile' AND LOWER(COALESCE(t.source, '')) = 'direct_sale')
              OR (v_source = 'Commande Mobile' AND LOWER(COALESCE(t.source, '')) IN ('order', 'mobile_order'))
              OR (v_source IN ('Encaissement Manuel', 'FIFO (Automatique)') AND LOWER(COALESCE(t.source, '')) = 'manual_payment')
              OR (v_source IN ('Paiement Exclusif (PE)', 'Exclusif (PE)') AND LOWER(COALESCE(t.source, '')) = 'exclusive_payment')
              OR (v_source = 'Avoir / Retour' AND (LOWER(COALESCE(t.source, '')) LIKE '%avoir%' OR LOWER(COALESCE(t.source, '')) LIKE '%return%'))
              OR LOWER(COALESCE(t.source, '')) = LOWER(v_source)
          )
          AND (
              v_search IS NULL
              OR t.id::text ILIKE '%' || v_search || '%'
              OR ('#FAC-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#AV-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#AVR-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#PAI-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR (t.parent_transaction_id IS NOT NULL AND ('#FAC-' || UPPER(LEFT(REPLACE(t.parent_transaction_id::text, '-', ''), 8))) ILIKE '%' || v_search || '%')
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(d.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(t.notes, '') ILIKE '%' || v_search || '%'
              OR EXISTS (
                  SELECT 1
                  FROM public.transaction_items ti_s
                  WHERE ti_s.transaction_id = t.id
                    AND (
                        COALESCE(ti_s.product_name, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(ti_s.product_reference, '') ILIKE '%' || v_search || '%'
                    )
              )
          )
    ),
    tab_filtered AS (
        SELECT *
        FROM base_filtered bf
        WHERE bf.category = v_cat
          AND (
              v_status = 'Tous'
              OR (v_status = 'Actives' AND NOT bf.is_cancelled)
              OR (v_status = 'Annulée' AND bf.is_cancelled)
              OR (v_status IN ('Payée', 'Partielle', 'Impayée') AND NOT bf.is_cancelled AND bf.computed_status = v_status)
          )
    ),
    paged AS (
        SELECT *
        FROM tab_filtered
        ORDER BY created_at DESC, id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'active_sales_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0),
                'active_returns_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale_return' AND NOT is_cancelled), 0),
                'net_ca', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0)
                          - COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale_return' AND NOT is_cancelled), 0),
                'sales_collected_total', COALESCE(SUM(amount_paid) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0),
                'sales_remaining_total', COALESCE(SUM(remaining_amount) FILTER (WHERE category = 'sale' AND NOT is_cancelled), 0),
                'active_sales_count', COUNT(*) FILTER (WHERE category = 'sale' AND NOT is_cancelled),
                'cancelled_sales_count', COUNT(*) FILTER (WHERE category = 'sale' AND is_cancelled),
                'cancelled_sales_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'sale' AND is_cancelled), 0),
                'returns_count', COUNT(*) FILTER (WHERE category = 'sale_return' AND NOT is_cancelled),
                'payments_count', COUNT(*) FILTER (WHERE category = 'customer_payment' AND NOT is_cancelled),
                'payments_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'customer_payment' AND NOT is_cancelled), 0)
            )
            FROM base_filtered
        ),
        (SELECT COUNT(*) FROM tab_filtered),
        (SELECT COALESCE(SUM(total_amount) FILTER (WHERE NOT is_cancelled), 0) FROM tab_filtered),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'category', p.category,
                    'party_id', p.party_id,
                    'party_type', p.party_type,
                    'total_amount', p.total_amount,
                    'amount_paid', p.amount_paid,
                    'debt_before', p.debt_before,
                    'debt_after', p.debt_after,
                    'created_by', p.created_by,
                    'driver_id', p.driver_id,
                    'source', p.source,
                    'notes', p.notes,
                    'discount', p.discount,
                    'order_id', p.order_id,
                    'payment_method', p.payment_method,
                    'created_at', p.created_at,
                    'parent_transaction_id', p.parent_transaction_id,
                    'parent_doc_ref', p.parent_doc_ref,
                    'is_cancelled', p.is_cancelled,
                    'cancelled_at', p.cancelled_at,
                    'cancelled_by', p.cancelled_by,
                    'cancellation_reason', p.cancellation_reason,
                    'expense_category_id', p.expense_category_id,
                    'cash_register_id', p.cash_register_id,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'driver_name', p.driver_name,
                    'created_by_name', p.created_by_name,
                    'pre_order_id', p.pre_order_id,
                    'computed_status', p.computed_status,
                    'items', COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'id', ti.id,
                                'transaction_id', ti.transaction_id,
                                'product_id', ti.product_id,
                                'product_name', ti.product_name,
                                'quantity', ti.quantity,
                                'returned_quantity', COALESCE(ti.returned_quantity, 0),
                                'unit_price', COALESCE(ti.unit_price, 0),
                                'discount_percent', COALESCE(ti.discount_percent, 0),
                                'total_price', COALESCE(ti.total_price, 0),
                                'fifo_actual_cogs', ROUND(COALESCE(ti.fifo_actual_cogs, 0), 2),
                                'original_transaction_id', ti.original_transaction_id,
                                'product_brand', ti.product_brand,
                                'product_reference', ti.product_reference
                            )
                            ORDER BY ti.created_at ASC, ti.id ASC
                        )
                        FROM public.transaction_items ti
                        WHERE ti.transaction_id = p.id
                    ), '[]'::jsonb)
                )
                ORDER BY p.created_at DESC, p.id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_tab_total_amount, v_items;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object('id', dr.id, 'name', COALESCE(dr.name, dr.email, 'Livreur'))
        ORDER BY COALESCE(dr.name, dr.email)
    ), '[]'::jsonb)
    INTO v_drivers
    FROM public.profiles dr
    WHERE dr.role IN ('driver', 'admin')
      AND (
          dr.role = 'driver'
          OR EXISTS (
              SELECT 1 FROM public.transactions t_d
              WHERE t_d.driver_id = dr.id
                AND t_d.category IN ('sale', 'sale_return', 'customer_payment')
          )
      );

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'tab_total_amount', v_tab_total_amount,
        'items', v_items,
        'drivers', v_drivers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_sales_history_workspace(text, date, date, text, text, text, text, uuid, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_sales_history_workspace(text, date, date, text, text, text, text, uuid, integer, integer) TO service_role;


-- 3B. Extend get_purchase_history_workspace for Paiement Exclusif (PE) filtering & parent_doc_ref
CREATE OR REPLACE FUNCTION public.get_purchase_history_workspace(
    p_category text DEFAULT 'purchase'::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_status text DEFAULT 'Tous'::text,
    p_payment_method text DEFAULT 'Tous'::text,
    p_source text DEFAULT 'Tous'::text,
    p_supplier_id uuid DEFAULT NULL::uuid,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 25
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_cat TEXT;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_search TEXT;
    v_status TEXT;
    v_pm TEXT;
    v_source TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_summary JSONB;
    v_total_count INT := 0;
    v_tab_total_amount NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_suppliers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles
            WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;

        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : droits administrateur requis.';
        END IF;
    END IF;

    v_cat := CASE
        WHEN LOWER(COALESCE(p_category, 'purchase')) IN ('purchase', 'purchase_return', 'supplier_payment')
            THEN LOWER(p_category)
        ELSE 'purchase'
    END;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Tous');
    v_pm := COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Tous');
    v_source := COALESCE(NULLIF(BTRIM(COALESCE(p_source, '')), ''), 'Tous');

    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 25), 1), 10000);
    v_offset := (v_page - 1) * v_page_size;

    WITH base_filtered AS (
        SELECT
            t.id,
            t.category,
            t.party_id,
            t.party_type,
            ROUND(COALESCE(t.total_amount, 0), 2) AS total_amount,
            ROUND(COALESCE(t.amount_paid, 0), 2) AS amount_paid,
            ROUND(COALESCE(t.debt_before, 0), 2) AS debt_before,
            ROUND(COALESCE(t.debt_after, 0), 2) AS debt_after,
            t.created_by,
            t.driver_id,
            CASE
                WHEN NULLIF(BTRIM(COALESCE(t.source, '')), '') IS NULL AND po.id IS NOT NULL THEN 'bon_de_commande'
                ELSE t.source
            END AS source,
            t.notes,
            ROUND(COALESCE(t.discount, 0), 2) AS discount,
            t.order_id,
            t.payment_method,
            t.created_at,
            t.parent_transaction_id,
            COALESCE(t.is_cancelled, false) AS is_cancelled,
            t.cancelled_at,
            t.cancelled_by,
            t.cancellation_reason,
            t.expense_category_id,
            t.cash_register_id,
            p.name AS party_name,
            p.phone AS party_phone,
            d.name AS driver_name,
            cb.name AS created_by_name,
            po.id AS pre_order_id,
            CASE
                WHEN t.parent_transaction_id IS NOT NULL AND t.category = 'supplier_payment'
                    THEN '#ACH-' || UPPER(LEFT(REPLACE(t.parent_transaction_id::text, '-', ''), 8))
                WHEN t.parent_transaction_id IS NOT NULL
                    THEN '#AVF-' || UPPER(LEFT(REPLACE(t.parent_transaction_id::text, '-', ''), 8))
                ELSE NULL
            END AS parent_doc_ref,
            GREATEST(ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2), 0) AS remaining_amount,
            CASE
                WHEN COALESCE(t.is_cancelled, false) THEN 'Annulée'
                WHEN t.category = 'purchase_return' THEN 'Validé'
                WHEN t.category = 'supplier_payment' THEN 'Payé'
                WHEN ROUND(COALESCE(t.amount_paid, 0), 2) >= ROUND(COALESCE(t.total_amount, 0), 2) THEN 'Payée'
                WHEN ROUND(COALESCE(t.amount_paid, 0), 2) > 0 THEN 'Partielle'
                ELSE 'Impayée'
            END AS computed_status
        FROM public.transactions t
        LEFT JOIN public.profiles p ON t.party_id = p.id
        LEFT JOIN public.profiles d ON t.driver_id = d.id
        LEFT JOIN public.profiles cb ON t.created_by = cb.id
        LEFT JOIN LATERAL (
            SELECT pr.id
            FROM public.pre_orders pr
            WHERE pr.converted_transaction_id = t.id
            LIMIT 1
        ) po ON true
        WHERE t.category IN ('purchase', 'purchase_return', 'supplier_payment')
          AND (v_utc_start IS NULL OR t.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR t.created_at < v_utc_end)
          AND (p_supplier_id IS NULL OR t.party_id = p_supplier_id)
          AND (
              v_pm = 'Tous'
              OR (v_pm = 'Espèces' AND LOWER(COALESCE(t.payment_method, '')) IN ('espèces', 'especes', 'cash'))
              OR (v_pm = 'Chèque' AND LOWER(COALESCE(t.payment_method, '')) IN ('chèque', 'cheque', 'check'))
              OR (v_pm = 'Virement' AND LOWER(COALESCE(t.payment_method, '')) IN ('virement', 'transfer', 'bank_transfer'))
              OR (v_pm = 'TPE / Carte' AND LOWER(COALESCE(t.payment_method, '')) IN ('tpe', 'carte bancaire', 'carte', 'card'))
              OR LOWER(COALESCE(t.payment_method, '')) = LOWER(v_pm)
          )
          AND (
              v_source = 'Tous'
              OR (v_source = 'Achat Direct (ERP)' AND LOWER(COALESCE(t.source, '')) = 'desktop_purchase')
              OR (v_source = 'Bon de Commande' AND (
                  LOWER(COALESCE(t.source, '')) IN ('bon_de_commande', 'purchase_order')
                  OR (NULLIF(BTRIM(COALESCE(t.source, '')), '') IS NULL AND po.id IS NOT NULL)
              ))
              OR (v_source IN ('Paiement Manuel', 'FIFO (Automatique)') AND (
                  LOWER(COALESCE(t.source, '')) = 'manual_payment'
                  OR (t.category = 'supplier_payment' AND NULLIF(BTRIM(COALESCE(t.source, '')), '') IS NULL)
              ))
              OR (v_source IN ('Paiement Exclusif (PE)', 'Exclusif (PE)') AND LOWER(COALESCE(t.source, '')) = 'exclusive_payment')
              OR (v_source = 'Avoir / Retour' AND (
                  LOWER(COALESCE(t.source, '')) LIKE '%avoir%'
                  OR LOWER(COALESCE(t.source, '')) LIKE '%return%'
                  OR (t.category = 'purchase_return' AND NULLIF(BTRIM(COALESCE(t.source, '')), '') IS NULL)
              ))
              OR LOWER(COALESCE(t.source, '')) = LOWER(v_source)
          )
          AND (
              v_search IS NULL
              OR t.id::text ILIKE '%' || v_search || '%'
              OR ('#ACH-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#AVF-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR ('#PAF-' || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR (t.parent_transaction_id IS NOT NULL AND ('#ACH-' || UPPER(LEFT(REPLACE(t.parent_transaction_id::text, '-', ''), 8))) ILIKE '%' || v_search || '%')
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(cb.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(d.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(t.notes, '') ILIKE '%' || v_search || '%'
              OR EXISTS (
                  SELECT 1
                  FROM public.transaction_items ti_s
                  WHERE ti_s.transaction_id = t.id
                    AND (
                        COALESCE(ti_s.product_name, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(ti_s.product_reference, '') ILIKE '%' || v_search || '%'
                    )
              )
          )
    ),
    tab_filtered AS (
        SELECT *
        FROM base_filtered bf
        WHERE bf.category = v_cat
          AND (
              v_status = 'Tous'
              OR (v_status = 'Actives' AND NOT bf.is_cancelled)
              OR (v_status = 'Annulée' AND bf.is_cancelled)
              OR (v_status IN ('Payée', 'Partielle', 'Impayée') AND NOT bf.is_cancelled AND bf.computed_status = v_status)
          )
    ),
    paged AS (
        SELECT *
        FROM tab_filtered
        ORDER BY created_at DESC, id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'active_purchases_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'purchase' AND NOT is_cancelled), 0),
                'active_returns_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'purchase_return' AND NOT is_cancelled), 0),
                'net_purchases', COALESCE(SUM(total_amount) FILTER (WHERE category = 'purchase' AND NOT is_cancelled), 0)
                                 - COALESCE(SUM(total_amount) FILTER (WHERE category = 'purchase_return' AND NOT is_cancelled), 0),
                'purchases_paid_total', COALESCE(SUM(amount_paid) FILTER (WHERE category = 'purchase' AND NOT is_cancelled), 0),
                'purchases_remaining_total', COALESCE(SUM(remaining_amount) FILTER (WHERE category = 'purchase' AND NOT is_cancelled), 0),
                'active_purchases_count', COUNT(*) FILTER (WHERE category = 'purchase' AND NOT is_cancelled),
                'cancelled_purchases_count', COUNT(*) FILTER (WHERE category = 'purchase' AND is_cancelled),
                'cancelled_purchases_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'purchase' AND is_cancelled), 0),
                'returns_count', COUNT(*) FILTER (WHERE category = 'purchase_return' AND NOT is_cancelled),
                'payments_count', COUNT(*) FILTER (WHERE category = 'supplier_payment' AND NOT is_cancelled),
                'payments_total', COALESCE(SUM(total_amount) FILTER (WHERE category = 'supplier_payment' AND NOT is_cancelled), 0)
            )
            FROM base_filtered
        ),
        (SELECT COUNT(*) FROM tab_filtered),
        (SELECT COALESCE(SUM(total_amount) FILTER (WHERE NOT is_cancelled), 0) FROM tab_filtered),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'category', p.category,
                    'party_id', p.party_id,
                    'party_type', p.party_type,
                    'total_amount', p.total_amount,
                    'amount_paid', p.amount_paid,
                    'debt_before', p.debt_before,
                    'debt_after', p.debt_after,
                    'created_by', p.created_by,
                    'driver_id', p.driver_id,
                    'source', p.source,
                    'notes', p.notes,
                    'discount', p.discount,
                    'order_id', p.order_id,
                    'payment_method', p.payment_method,
                    'created_at', p.created_at,
                    'parent_transaction_id', p.parent_transaction_id,
                    'parent_doc_ref', p.parent_doc_ref,
                    'is_cancelled', p.is_cancelled,
                    'cancelled_at', p.cancelled_at,
                    'cancelled_by', p.cancelled_by,
                    'cancellation_reason', p.cancellation_reason,
                    'expense_category_id', p.expense_category_id,
                    'cash_register_id', p.cash_register_id,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'driver_name', p.driver_name,
                    'created_by_name', p.created_by_name,
                    'pre_order_id', p.pre_order_id,
                    'computed_status', p.computed_status,
                    'items', COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'id', ti.id,
                                'transaction_id', ti.transaction_id,
                                'product_id', ti.product_id,
                                'product_name', ti.product_name,
                                'quantity', ti.quantity,
                                'returned_quantity', COALESCE(ti.returned_quantity, 0),
                                'unit_price', COALESCE(ti.unit_price, 0),
                                'discount_percent', COALESCE(ti.discount_percent, 0),
                                'total_price', COALESCE(ti.total_price, 0),
                                'fifo_actual_cogs', ROUND(COALESCE(ti.fifo_actual_cogs, 0), 2),
                                'original_transaction_id', ti.original_transaction_id,
                                'product_brand', ti.product_brand,
                                'product_reference', ti.product_reference
                            )
                            ORDER BY ti.created_at ASC, ti.id ASC
                        )
                        FROM public.transaction_items ti
                        WHERE ti.transaction_id = p.id
                    ), '[]'::jsonb)
                )
                ORDER BY p.created_at DESC, p.id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_tab_total_amount, v_items;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object('id', s.id, 'name', COALESCE(s.name, s.email, 'Fournisseur'))
        ORDER BY COALESCE(s.name, s.email)
    ), '[]'::jsonb)
    INTO v_suppliers
    FROM public.profiles s
    WHERE s.role = 'supplier';

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'tab_total_amount', v_tab_total_amount,
        'items', v_items,
        'suppliers', v_suppliers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_purchase_history_workspace(text, date, date, text, text, text, text, uuid, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_purchase_history_workspace(text, date, date, text, text, text, text, uuid, integer, integer) TO service_role;
