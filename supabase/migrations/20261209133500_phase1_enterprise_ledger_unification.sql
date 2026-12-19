-- ============================================================================
-- PHASE 1: ENTERPRISE LEDGER UNIFICATION & DOUBLE-ENTRY INTEGRITY MIGRATION
-- Target Project: gbwychrfkqseribdffzl (CONNECT / StoreFlow ERP)
-- Mode: Idempotent DDL + Authoritative Triggers & Atomic RPCs
--
-- Global Deterministic Lock Order (prevents AB-BA deadlocks):
--   1. public.profiles
--   2. public.pre_orders
--   3. public.transactions
--   4. public.transaction_items
--   5. public.inventory_batches
--   6. public.products
--   7. public.cash_registers (always ORDER BY id ASC when locking >1 row)
--   8. public.cash_transactions
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 0. SCHEMA & CONSTRAINT HARDENING
-- ----------------------------------------------------------------------------

-- Allow BEFORE INSERT FIFO trigger on transaction_items to reference NEW.id
-- when creating deficit negative batches inside the same statement.
ALTER TABLE public.inventory_batches
  DROP CONSTRAINT IF EXISTS inventory_batches_transaction_item_id_fkey;

ALTER TABLE public.inventory_batches
  ADD CONSTRAINT inventory_batches_transaction_item_id_fkey
  FOREIGN KEY (transaction_item_id)
  REFERENCES public.transaction_items(id)
  ON DELETE SET NULL
  DEFERRABLE INITIALLY DEFERRED;

-- Exact parent line tracking for returns (supports invoices with duplicate product_id lines).
ALTER TABLE public.transaction_items
  ADD COLUMN IF NOT EXISTS original_transaction_item_id UUID
  REFERENCES public.transaction_items(id) ON DELETE SET NULL;

-- Prevent zero or negative cash_transactions rows (reversals flip is_inflow instead).
ALTER TABLE public.cash_transactions
  DROP CONSTRAINT IF EXISTS cash_transactions_amount_positive;

ALTER TABLE public.cash_transactions
  ADD CONSTRAINT cash_transactions_amount_positive
  CHECK (amount > 0);

-- Helpful index for payment reversal lookups and audit queries.
CREATE INDEX IF NOT EXISTS idx_cash_transactions_linked_tx
  ON public.cash_transactions (linked_transaction_id)
  WHERE linked_transaction_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_cash_transactions_transaction_id
  ON public.cash_transactions (transaction_id)
  WHERE transaction_id IS NOT NULL;


-- ----------------------------------------------------------------------------
-- 1. DEBT LEDGER SINGLE SOURCE OF TRUTH (profiles.total_debt)
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.get_transaction_debt_delta(
    p_category text,
    p_total_amount numeric,
    p_amount_paid numeric,
    p_is_cancelled boolean DEFAULT false
)
RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_total NUMERIC(15,2) := ROUND(COALESCE(p_total_amount, 0), 2);
    v_paid  NUMERIC(15,2) := ROUND(COALESCE(p_amount_paid, 0), 2);
BEGIN
    IF COALESCE(p_is_cancelled, false) THEN
        RETURN 0.00;
    END IF;

    IF p_category IN ('sale', 'purchase') THEN
        RETURN ROUND(v_total - v_paid, 2);
    ELSIF p_category IN ('sale_return', 'purchase_return') THEN
        RETURN ROUND(-(v_total - v_paid), 2);
    ELSIF p_category IN ('customer_payment', 'supplier_payment') THEN
        RETURN ROUND(-v_total, 2);
    ELSE
        RETURN 0.00;
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_transaction_debt_delta(
    p_category text,
    p_total_amount numeric,
    p_amount_paid numeric
)
RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, pg_temp
AS $function$
BEGIN
    RETURN public.get_transaction_debt_delta(p_category, p_total_amount, p_amount_paid, false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.trg_update_profile_debt()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_delta DECIMAL(15,2) := 0;
    v_old_delta DECIMAL(15,2) := 0;
    v_new_delta DECIMAL(15,2) := 0;
    v_skip_trigger TEXT;
BEGIN
    v_skip_trigger := current_setting('app.skip_debt_trigger', true);
    IF v_skip_trigger = 'true' THEN
        IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.party_id IS NULL THEN
            RETURN NEW;
        END IF;
        v_delta := public.get_transaction_debt_delta(NEW.category, NEW.total_amount, NEW.amount_paid, NEW.is_cancelled);
        IF v_delta != 0 THEN
            UPDATE public.profiles
            SET total_debt = ROUND(COALESCE(total_debt, 0) + v_delta, 2)
            WHERE id = NEW.party_id;
        END IF;
        RETURN NEW;

    ELSIF TG_OP = 'UPDATE' THEN
        IF OLD.party_id IS DISTINCT FROM NEW.party_id THEN
            IF OLD.party_id IS NOT NULL THEN
                v_old_delta := public.get_transaction_debt_delta(OLD.category, OLD.total_amount, OLD.amount_paid, OLD.is_cancelled);
                IF v_old_delta != 0 THEN
                    UPDATE public.profiles
                    SET total_debt = ROUND(COALESCE(total_debt, 0) - v_old_delta, 2)
                    WHERE id = OLD.party_id;
                END IF;
            END IF;

            IF NEW.party_id IS NOT NULL THEN
                v_new_delta := public.get_transaction_debt_delta(NEW.category, NEW.total_amount, NEW.amount_paid, NEW.is_cancelled);
                IF v_new_delta != 0 THEN
                    UPDATE public.profiles
                    SET total_debt = ROUND(COALESCE(total_debt, 0) + v_new_delta, 2)
                    WHERE id = NEW.party_id;
                END IF;
            END IF;
        ELSIF NEW.party_id IS NOT NULL THEN
            v_old_delta := public.get_transaction_debt_delta(OLD.category, OLD.total_amount, OLD.amount_paid, OLD.is_cancelled);
            v_new_delta := public.get_transaction_debt_delta(NEW.category, NEW.total_amount, NEW.amount_paid, NEW.is_cancelled);
            v_delta := ROUND(v_new_delta - v_old_delta, 2);

            IF v_delta != 0 THEN
                UPDATE public.profiles
                SET total_debt = ROUND(COALESCE(total_debt, 0) + v_delta, 2)
                WHERE id = NEW.party_id;
            END IF;
        END IF;
        RETURN NEW;

    ELSIF TG_OP = 'DELETE' THEN
        IF OLD.party_id IS NOT NULL THEN
            v_delta := public.get_transaction_debt_delta(OLD.category, OLD.total_amount, OLD.amount_paid, OLD.is_cancelled);
            IF v_delta != 0 THEN
                UPDATE public.profiles
                SET total_debt = ROUND(COALESCE(total_debt, 0) - v_delta, 2)
                WHERE id = OLD.party_id;
            END IF;
        END IF;
        RETURN OLD;
    END IF;

    RETURN NULL;
END;
$function$;

-- Neutralize legacy direct supplier debt RPC (matches update_customer_debt.sql)
-- so PaySupplierDialog cannot double-subtract supplier debt.
CREATE OR REPLACE FUNCTION public.update_supplier_debt(p_supplier_id uuid, p_delta numeric)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
BEGIN
    -- DO NOTHING. Debt is exclusively maintained by trg_transactions_debt_update.
    -- Kept as a no-op to preserve backwards compatibility with legacy Flutter clients.
END;
$function$;


-- ----------------------------------------------------------------------------
-- 2. FIFO PAYMENT ALLOCATION & PAYMENT RPCs
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.trg_fifo_payment_allocation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_target_category TEXT;
    v_remaining_amount DECIMAL(15,2);
    v_invoice RECORD;
    v_amount_to_allocate DECIMAL(15,2);
    v_new_amount_paid DECIMAL(15,2);
    v_old_status TEXT;
    v_new_status TEXT;
    v_prev_skip TEXT;
    v_actor_id UUID;
BEGIN
    IF current_setting('app.skip_fifo_trigger', true) = 'true' THEN
        RETURN NEW;
    END IF;

    IF COALESCE(NEW.is_cancelled, false) THEN
        RETURN NEW;
    END IF;

    IF NEW.category = 'customer_payment' THEN
        v_target_category := 'sale';
    ELSIF NEW.category = 'supplier_payment' THEN
        v_target_category := 'purchase';
    ELSE
        RETURN NEW;
    END IF;

    IF NEW.party_id IS NULL THEN
        RETURN NEW;
    END IF;

    v_remaining_amount := ROUND(COALESCE(NEW.total_amount, 0), 2);
    IF v_remaining_amount <= 0 THEN
        RETURN NEW;
    END IF;

    -- Lock hierarchy: 1. profiles -> 3. transactions
    PERFORM 1 FROM public.profiles WHERE id = NEW.party_id FOR UPDATE;

    -- Preserve caller's skip_debt_trigger state around invoice amount_paid updates.
    v_prev_skip := current_setting('app.skip_debt_trigger', true);
    PERFORM set_config('app.skip_debt_trigger', 'true', true);

    v_actor_id := COALESCE(NEW.created_by, NEW.driver_id);

    FOR v_invoice IN
        SELECT id, total_amount, COALESCE(amount_paid, 0) AS amount_paid
        FROM public.transactions
        WHERE party_id = NEW.party_id
          AND category = v_target_category
          AND COALESCE(is_cancelled, false) = false
          AND COALESCE(amount_paid, 0) < total_amount
        ORDER BY created_at ASC, id ASC
        FOR UPDATE
    LOOP
        EXIT WHEN v_remaining_amount <= 0;

        v_amount_to_allocate := ROUND(
            LEAST(v_remaining_amount, v_invoice.total_amount - v_invoice.amount_paid),
            2
        );

        IF v_amount_to_allocate <= 0 THEN
            CONTINUE;
        END IF;

        v_new_amount_paid := ROUND(v_invoice.amount_paid + v_amount_to_allocate, 2);

        IF v_invoice.amount_paid = 0 THEN
            v_old_status := 'Non payée';
        ELSIF v_invoice.amount_paid < v_invoice.total_amount THEN
            v_old_status := 'Partiellement payée';
        ELSE
            v_old_status := 'Payée';
        END IF;

        IF v_new_amount_paid >= v_invoice.total_amount THEN
            v_new_status := 'Payée';
        ELSE
            v_new_status := 'Partiellement payée';
        END IF;

        UPDATE public.transactions
        SET amount_paid = v_new_amount_paid
        WHERE id = v_invoice.id;

        IF v_actor_id IS NOT NULL THEN
            INSERT INTO public.transaction_logs (
                transaction_id, user_id, action_type, old_status, new_status, reason, metadata
            ) VALUES (
                v_invoice.id,
                v_actor_id,
                'FIFO_ALLOCATION',
                v_old_status,
                v_new_status,
                'Allocation automatique FIFO',
                json_build_object(
                    'payment_id', NEW.id,
                    'allocated_amount', v_amount_to_allocate,
                    'previous_paid', v_invoice.amount_paid,
                    'new_paid', v_new_amount_paid
                )
            );
        END IF;

        v_remaining_amount := ROUND(v_remaining_amount - v_amount_to_allocate, 2);
    END LOOP;

    -- Restore exact previous skip_debt_trigger state before trg_transactions_debt_update fires.
    PERFORM set_config('app.skip_debt_trigger', COALESCE(NULLIF(v_prev_skip, ''), 'false'), true);

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_payment_allocation(
    p_party_id uuid,
    p_party_type text,
    p_amount numeric,
    p_payment_method text,
    p_notes text,
    p_driver_id uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_transaction_category TEXT;
    v_invoice_category TEXT;
    v_clean_amount NUMERIC(15,2);
    v_current_debt NUMERIC(15,2);
    v_new_debt NUMERIC(15,2);
    v_remaining_amount NUMERIC(15,2);
    v_invoice RECORD;
    v_allocate_amount NUMERIC(15,2);
    v_new_amount_paid NUMERIC(15,2);
    v_old_status TEXT;
    v_new_status TEXT;
    v_transaction_id UUID := gen_random_uuid();
BEGIN
    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Payment amount must be greater than zero.';
    END IF;

    IF p_party_id IS NULL OR p_driver_id IS NULL THEN
        RAISE EXCEPTION 'party_id and driver_id are required.';
    END IF;

    IF p_party_type = 'customer' THEN
        v_transaction_category := 'customer_payment';
        v_invoice_category := 'sale';
    ELSIF p_party_type = 'supplier' THEN
        v_transaction_category := 'supplier_payment';
        v_invoice_category := 'purchase';
    ELSE
        RAISE EXCEPTION 'Invalid party_type. Must be "customer" or "supplier".';
    END IF;

    -- 1. Lock profile first (deterministic lock order)
    SELECT ROUND(COALESCE(total_debt, 0), 2)
    INTO v_current_debt
    FROM public.profiles
    WHERE id = p_party_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Party profile not found: %', p_party_id;
    END IF;

    v_remaining_amount := v_clean_amount;
    v_new_debt := ROUND(v_current_debt - v_clean_amount, 2);

    -- Skip triggers during per-invoice allocation updates only.
    PERFORM set_config('app.skip_debt_trigger', 'true', true);
    PERFORM set_config('app.skip_fifo_trigger', 'true', true);

    FOR v_invoice IN
        SELECT id, total_amount, COALESCE(amount_paid, 0) AS amount_paid
        FROM public.transactions
        WHERE party_id = p_party_id
          AND category = v_invoice_category
          AND COALESCE(is_cancelled, false) = false
          AND COALESCE(amount_paid, 0) < total_amount
        ORDER BY created_at ASC, id ASC
        FOR UPDATE
    LOOP
        EXIT WHEN v_remaining_amount <= 0;

        v_allocate_amount := ROUND(
            LEAST(v_remaining_amount, v_invoice.total_amount - v_invoice.amount_paid),
            2
        );

        IF v_allocate_amount <= 0 THEN
            CONTINUE;
        END IF;

        v_new_amount_paid := ROUND(v_invoice.amount_paid + v_allocate_amount, 2);

        IF v_invoice.amount_paid = 0 THEN
            v_old_status := 'Non payée';
        ELSIF v_invoice.amount_paid < v_invoice.total_amount THEN
            v_old_status := 'Partiellement payée';
        ELSE
            v_old_status := 'Payée';
        END IF;

        IF v_new_amount_paid >= v_invoice.total_amount THEN
            v_new_status := 'Payée';
        ELSE
            v_new_status := 'Partiellement payée';
        END IF;

        UPDATE public.transactions
        SET amount_paid = v_new_amount_paid
        WHERE id = v_invoice.id;

        INSERT INTO public.transaction_logs (
            transaction_id, user_id, action_type, old_status, new_status, reason, metadata
        ) VALUES (
            v_invoice.id,
            p_driver_id,
            'FIFO_ALLOCATION',
            v_old_status,
            v_new_status,
            'Allocation FIFO (process_payment_allocation)',
            json_build_object(
                'payment_id', v_transaction_id,
                'allocated_amount', v_allocate_amount,
                'previous_paid', v_invoice.amount_paid,
                'new_paid', v_new_amount_paid
            )
        );

        v_remaining_amount := ROUND(v_remaining_amount - v_allocate_amount, 2);
    END LOOP;

    -- Re-enable debt trigger so inserting the payment row updates profiles.total_debt ONCE,
    -- while keeping skip_fifo_trigger = 'true' to avoid duplicate FIFO allocation.
    PERFORM set_config('app.skip_debt_trigger', 'false', true);

    INSERT INTO public.transactions (
        id, category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, created_by, driver_id, source, notes,
        payment_method, created_at
    ) VALUES (
        v_transaction_id, v_transaction_category, p_party_id, p_party_type,
        v_clean_amount, v_clean_amount, v_current_debt, v_new_debt,
        p_driver_id, p_driver_id, 'manual_payment', p_notes,
        p_payment_method, NOW()
    );

    PERFORM set_config('app.skip_fifo_trigger', 'false', true);

    RETURN json_build_object(
        'success', true,
        'transaction_id', v_transaction_id,
        'old_debt', v_current_debt,
        'new_debt', v_new_debt,
        'amount_allocated', ROUND(v_clean_amount - v_remaining_amount, 2),
        'unallocated_credit', v_remaining_amount
    );
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    PERFORM set_config('app.skip_fifo_trigger', 'false', true);
    RAISE EXCEPTION 'Payment allocation failed: %', SQLERRM;
END;
$function$;

CREATE OR REPLACE FUNCTION public.register_supplier_payment(
    p_supplier_id uuid,
    p_amount numeric,
    p_method text,
    p_notes text,
    p_user_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_clean_amount NUMERIC(15,2);
    v_current_debt NUMERIC(15,2);
    v_new_debt NUMERIC(15,2);
    v_transaction_id UUID := gen_random_uuid();
BEGIN
    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant du paiement doit être supérieur à zéro.';
    END IF;

    SELECT ROUND(COALESCE(total_debt, 0), 2)
    INTO v_current_debt
    FROM public.profiles
    WHERE id = p_supplier_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Fournisseur introuvable: %', p_supplier_id;
    END IF;

    v_new_debt := ROUND(v_current_debt - v_clean_amount, 2);

    -- trg_fifo_payment_allocation allocates open purchases;
    -- trg_update_profile_debt updates profiles.total_debt;
    -- trg_auto_cash_outflow records Espèces cashbox movement.
    INSERT INTO public.transactions (
        id, category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, payment_method, notes, created_by, driver_id, created_at
    ) VALUES (
        v_transaction_id, 'supplier_payment', p_supplier_id, 'supplier',
        v_clean_amount, v_clean_amount, v_current_debt, v_new_debt,
        p_method, p_notes, p_user_id, p_user_id, NOW()
    );

    RETURN v_transaction_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.register_customer_payment(
    p_customer_id uuid,
    p_amount numeric,
    p_method text,
    p_notes text,
    p_user_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_clean_amount NUMERIC(15,2);
    v_current_debt NUMERIC(15,2);
    v_new_debt NUMERIC(15,2);
    v_transaction_id UUID := gen_random_uuid();
BEGIN
    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant du paiement doit être supérieur à zéro.';
    END IF;

    SELECT ROUND(COALESCE(total_debt, 0), 2)
    INTO v_current_debt
    FROM public.profiles
    WHERE id = p_customer_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Client introuvable: %', p_customer_id;
    END IF;

    v_new_debt := ROUND(v_current_debt - v_clean_amount, 2);

    -- trg_fifo_payment_allocation allocates open sales;
    -- trg_update_profile_debt updates profiles.total_debt;
    -- trg_auto_cash_inflow records Espèces cashbox movement.
    INSERT INTO public.transactions (
        id, category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, payment_method, notes, created_by, driver_id, created_at
    ) VALUES (
        v_transaction_id, 'customer_payment', p_customer_id, 'customer',
        v_clean_amount, v_clean_amount, v_current_debt, v_new_debt,
        p_method, p_notes, p_user_id, p_user_id, NOW()
    );

    RETURN v_transaction_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.execute_exclusive_payment(
    p_transaction_id uuid,
    p_amount numeric,
    p_payment_method text,
    p_user_id uuid,
    p_reason text DEFAULT 'Non spécifié'::text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_clean_amount NUMERIC(15,2);
    v_transaction RECORD;
    v_remaining NUMERIC(15,2);
    v_new_debt NUMERIC(15,2);
    v_register_id UUID;
BEGIN
    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant doit être supérieur à zéro.';
    END IF;

    IF p_user_id IS NULL THEN
        RAISE EXCEPTION 'Utilisateur non authentifié.';
    END IF;

    -- Lock hierarchy: profiles first (if linked), then transactions
    PERFORM 1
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

    -- Require an open register BEFORE mutating invoice if payment is cash/Espèces
    IF p_payment_method IN ('Espèces', 'cash') THEN
        SELECT id INTO v_register_id
        FROM public.cash_registers
        WHERE driver_id = p_user_id
          AND is_closed = false
          AND COALESCE(status, 'open') = 'open'
        ORDER BY date DESC, created_at DESC
        LIMIT 1
        FOR UPDATE;

        IF v_register_id IS NULL THEN
            SELECT id INTO v_register_id
            FROM public.cash_registers
            WHERE type = 'admin'
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY created_at ASC
            LIMIT 1
            FOR UPDATE;
        END IF;

        IF v_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer cet encaissement en espèces.';
        END IF;
    END IF;

    -- Update amount_paid; trg_update_profile_debt reduces profiles.total_debt atomically.
    UPDATE public.transactions
    SET amount_paid = ROUND(COALESCE(amount_paid, 0) + v_clean_amount, 2)
    WHERE id = p_transaction_id;

    IF v_transaction.party_id IS NOT NULL THEN
        SELECT ROUND(COALESCE(total_debt, 0), 2) INTO v_new_debt
        FROM public.profiles WHERE id = v_transaction.party_id;
    END IF;

    IF p_payment_method IN ('Espèces', 'cash') THEN
        INSERT INTO public.cash_transactions (
            register_id, transaction_id, amount, is_inflow, type, category, title, timestamp
        ) VALUES (
            v_register_id,
            p_transaction_id,
            v_clean_amount,
            true,
            'customer_payment',
            'customer_payment',
            'Paiement Exclusif (Transaction ' || substring(p_transaction_id::text from 1 for 8) || ')',
            NOW()
        );
    END IF;

    INSERT INTO public.transaction_logs (
        transaction_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        p_transaction_id,
        p_user_id,
        'EXCLUSIVE_PAYMENT',
        'PARTIAL_OR_UNPAID',
        'PAYMENT_APPLIED',
        p_reason,
        json_build_object(
            'bypassed_fifo', true,
            'amount_paid', v_clean_amount,
            'new_debt', v_new_debt,
            'target_invoice_id', p_transaction_id,
            'payment_method', p_payment_method,
            'register_id', v_register_id
        )
    );

    RETURN json_build_object('success', true, 'message', 'Paiement exclusif appliqué avec succès.');
END;
$function$;

CREATE OR REPLACE FUNCTION public.execute_supplier_exclusive_payment(
    p_transaction_id uuid,
    p_amount numeric,
    p_payment_method text,
    p_user_id uuid,
    p_reason text DEFAULT 'Non spécifié'::text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_clean_amount NUMERIC(15,2);
    v_transaction RECORD;
    v_remaining NUMERIC(15,2);
    v_new_debt NUMERIC(15,2);
    v_register_id UUID;
    v_register_balance NUMERIC(15,2);
BEGIN
    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant doit être supérieur à zéro.';
    END IF;

    IF p_user_id IS NULL THEN
        RAISE EXCEPTION 'Utilisateur non authentifié.';
    END IF;

    -- Lock hierarchy: profiles first (if linked), then transactions
    PERFORM 1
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

    IF p_payment_method IN ('Espèces', 'cash') THEN
        SELECT id, ROUND(COALESCE(current_balance, 0), 2)
        INTO v_register_id, v_register_balance
        FROM public.cash_registers
        WHERE driver_id = p_user_id
          AND is_closed = false
          AND COALESCE(status, 'open') = 'open'
        ORDER BY date DESC, created_at DESC
        LIMIT 1
        FOR UPDATE;

        IF v_register_id IS NULL THEN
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

        IF v_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer ce décaissement en espèces.';
        END IF;

        IF v_register_balance < v_clean_amount THEN
            RAISE EXCEPTION 'Fonds insuffisants en caisse (Solde: %, Demandé: %).', v_register_balance, v_clean_amount;
        END IF;
    END IF;

    UPDATE public.transactions
    SET amount_paid = ROUND(COALESCE(amount_paid, 0) + v_clean_amount, 2)
    WHERE id = p_transaction_id;

    IF v_transaction.party_id IS NOT NULL THEN
        SELECT ROUND(COALESCE(total_debt, 0), 2) INTO v_new_debt
        FROM public.profiles WHERE id = v_transaction.party_id;
    END IF;

    IF p_payment_method IN ('Espèces', 'cash') THEN
        INSERT INTO public.cash_transactions (
            register_id, transaction_id, amount, is_inflow, type, category, title, timestamp
        ) VALUES (
            v_register_id,
            p_transaction_id,
            v_clean_amount,
            false,
            'supplier_payment',
            'supplier_payment',
            'Paiement Exclusif (Facture Fournisseur ' || substring(p_transaction_id::text from 1 for 8) || ')',
            NOW()
        );
    END IF;

    INSERT INTO public.transaction_logs (
        transaction_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        p_transaction_id,
        p_user_id,
        'EXCLUSIVE_PAYMENT',
        'PARTIAL_OR_UNPAID',
        'PAYMENT_APPLIED',
        p_reason,
        json_build_object(
            'bypassed_fifo', true,
            'amount_paid', v_clean_amount,
            'new_debt', v_new_debt,
            'target_invoice_id', p_transaction_id,
            'payment_method', p_payment_method,
            'register_id', v_register_id
        )
    );

    RETURN json_build_object('success', true, 'message', 'Paiement exclusif fournisseur appliqué avec succès.');
END;
$function$;

-- Immutable audit trail: never DELETE cash_transactions or mutate actual_closing_balance.
-- Properly reverses customer_payment/supplier_payment via is_cancelled = true + FIFO unallocation.
CREATE OR REPLACE FUNCTION public.cancel_payment_atomic(
    p_cash_transaction_id uuid,
    p_user_id uuid,
    p_reason text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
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

    -- Check reversal lock first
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

    -- Reverse linked transaction (deterministic lock: profiles -> transactions)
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
                -- Reverse any FIFO allocations stamped with payment_id before cancelling payment row
                PERFORM set_config('app.skip_debt_trigger', 'true', true);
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
                PERFORM set_config('app.skip_debt_trigger', 'false', true);

                -- Marking is_cancelled = true fires trg_update_profile_debt to restore full debt
                UPDATE public.transactions
                SET is_cancelled = true,
                    cancelled_at = NOW(),
                    cancelled_by = p_user_id,
                    cancellation_reason = p_reason
                WHERE id = v_transaction.id;
            ELSE
                -- Partial payment on a sale or purchase invoice
                UPDATE public.transactions
                SET amount_paid = GREATEST(0, ROUND(COALESCE(amount_paid, 0) - v_amount, 2))
                WHERE id = v_transaction.id;
            END IF;
        END IF;
    END IF;

    -- Determine open register for the compensating cash reversal entry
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

    -- Compensating immutable reversal entry (never DELETE historical cash_transactions)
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
    RAISE EXCEPTION 'Erreur lors de l''annulation du paiement: %', SQLERRM;
END;
$function$;


-- ----------------------------------------------------------------------------
-- 3. INVENTORY, FIFO BATCHES, STOCK ADJUSTMENTS & RETURNS
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.update_inventory_batch_deltas()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_delta_value NUMERIC(15,2) := 0;
    v_delta_qty NUMERIC := 0;
    v_today DATE := (NOW() AT TIME ZONE 'Africa/Algiers')::DATE;
    v_product_id UUID;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_delta_value := ROUND(NEW.remaining_quantity * NEW.unit_cost, 2);
        v_delta_qty := NEW.remaining_quantity;
        v_product_id := NEW.product_id;
    ELSIF TG_OP = 'UPDATE' THEN
        v_delta_value := ROUND((NEW.remaining_quantity * NEW.unit_cost) - (OLD.remaining_quantity * OLD.unit_cost), 2);
        v_delta_qty := NEW.remaining_quantity - OLD.remaining_quantity;
        v_product_id := NEW.product_id;
    ELSIF TG_OP = 'DELETE' THEN
        v_delta_value := -ROUND(OLD.remaining_quantity * OLD.unit_cost, 2);
        v_delta_qty := -(OLD.remaining_quantity);
        v_product_id := OLD.product_id;
    END IF;

    IF v_delta_qty != 0 THEN
        UPDATE public.products
        SET stock_actuel = COALESCE(stock_actuel, 0) + ROUND(v_delta_qty)::INTEGER
        WHERE id = v_product_id;
    END IF;

    IF v_delta_value != 0 THEN
        INSERT INTO public.inventory_value_snapshots (snapshot_date, total_value, updated_at)
        VALUES (
            v_today,
            ROUND(
                COALESCE(
                    (SELECT total_value FROM public.inventory_value_snapshots WHERE snapshot_date < v_today ORDER BY snapshot_date DESC LIMIT 1),
                    0
                ) + v_delta_value,
                2
            ),
            NOW()
        )
        ON CONFLICT (snapshot_date)
        DO UPDATE SET
            total_value = ROUND(inventory_value_snapshots.total_value + v_delta_value, 2),
            updated_at = NOW();
    END IF;

    RETURN NULL;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fifo_trigger_purchase_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_tx RECORD;
    v_line_total NUMERIC(15,2);
    v_gross_items_total NUMERIC(15,2);
    v_header_ratio NUMERIC := 1;
    v_real_cost NUMERIC;
    v_remaining_to_stock NUMERIC;
    v_neg_batch RECORD;
    v_absorb_qty NUMERIC;
BEGIN
    SELECT category, discount, total_amount, created_at
    INTO v_tx
    FROM public.transactions
    WHERE id = NEW.transaction_id
    LIMIT 1;

    IF v_tx.category IS NULL OR v_tx.category != 'purchase' THEN
        RETURN NEW;
    END IF;

    IF COALESCE(NEW.quantity, 0) <= 0 THEN
        RETURN NEW;
    END IF;

    -- Use net line total (supports both Flutter net unit_price and Desktop gross unit_price + discount_percent)
    v_line_total := ROUND(COALESCE(NULLIF(NEW.total_price, 0), NEW.quantity * NEW.unit_price), 2);

    -- Prorate header-level purchase discount if present
    IF COALESCE(v_tx.discount, 0) > 0 AND COALESCE(v_tx.total_amount, 0) >= 0 THEN
        v_gross_items_total := v_tx.total_amount + v_tx.discount;
        IF v_gross_items_total > 0 THEN
            v_header_ratio := v_tx.total_amount / v_gross_items_total;
        END IF;
    END IF;

    v_real_cost := ROUND((v_line_total * v_header_ratio) / NEW.quantity, 4);
    v_remaining_to_stock := NEW.quantity;

    -- Absorb any prior negative deficit batches for this product in chronological order
    FOR v_neg_batch IN
        SELECT id, remaining_quantity
        FROM public.inventory_batches
        WHERE product_id = NEW.product_id
          AND remaining_quantity < 0
        ORDER BY batch_timestamp ASC, created_at ASC
        FOR UPDATE
    LOOP
        EXIT WHEN v_remaining_to_stock <= 0;

        v_absorb_qty := LEAST(v_remaining_to_stock, ABS(v_neg_batch.remaining_quantity));

        UPDATE public.inventory_batches
        SET remaining_quantity = remaining_quantity + v_absorb_qty
        WHERE id = v_neg_batch.id;

        v_remaining_to_stock := v_remaining_to_stock - v_absorb_qty;
    END LOOP;

    -- Record batch with original_quantity = purchased qty and remaining_quantity = unabsorbed remainder
    INSERT INTO public.inventory_batches (
        product_id, transaction_item_id, original_quantity, remaining_quantity,
        unit_cost, batch_timestamp
    ) VALUES (
        NEW.product_id,
        NEW.id,
        NEW.quantity,
        v_remaining_to_stock,
        v_real_cost,
        COALESCE(v_tx.created_at, NOW())
    );

    UPDATE public.products
    SET buying_price = ROUND(v_real_cost, 2)
    WHERE id = NEW.product_id;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fifo_trigger_sale_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_tx_category text;
    v_product_id UUID;
    v_qty_to_deduct NUMERIC;
    v_batch_record RECORD;
    v_consume_qty NUMERIC;
    v_total_cogs NUMERIC := 0;
    v_fallback_cost NUMERIC;
BEGIN
    v_tx_category := (SELECT category FROM public.transactions WHERE id = NEW.transaction_id LIMIT 1);
    IF v_tx_category IS NULL OR v_tx_category != 'sale' THEN
        RETURN NEW;
    END IF;

    -- Prefer explicit product_id; fall back to name/ref/brand only when NULL
    v_product_id := NEW.product_id;
    IF v_product_id IS NULL THEN
        SELECT id INTO v_product_id
        FROM public.products
        WHERE name = NEW.product_name
          AND (NEW.product_reference IS NULL OR reference = NEW.product_reference)
          AND (NEW.product_brand IS NULL OR brand = NEW.product_brand)
        LIMIT 1;
    END IF;

    IF v_product_id IS NULL THEN
        NEW.fifo_actual_cogs := 0;
        RETURN NEW;
    END IF;

    SELECT COALESCE(NULLIF(buying_price, 0), COALESCE(price_per_unit, 0))
    INTO v_fallback_cost
    FROM public.products
    WHERE id = v_product_id
    LIMIT 1;

    v_qty_to_deduct := COALESCE(NEW.quantity, 0);
    IF v_qty_to_deduct <= 0 THEN
        NEW.fifo_actual_cogs := 0;
        RETURN NEW;
    END IF;

    FOR v_batch_record IN
        SELECT id, remaining_quantity, unit_cost
        FROM public.inventory_batches
        WHERE product_id = v_product_id AND remaining_quantity > 0
        ORDER BY batch_timestamp ASC, created_at ASC
        FOR UPDATE
    LOOP
        EXIT WHEN v_qty_to_deduct <= 0;

        v_consume_qty := LEAST(v_batch_record.remaining_quantity, v_qty_to_deduct);

        UPDATE public.inventory_batches
        SET remaining_quantity = remaining_quantity - v_consume_qty
        WHERE id = v_batch_record.id;

        INSERT INTO public.inventory_consumptions (
            batch_id, transaction_item_id, quantity_consumed, unit_cost
        ) VALUES (
            v_batch_record.id, NEW.id, v_consume_qty, v_batch_record.unit_cost
        );

        v_total_cogs := v_total_cogs + (v_consume_qty * v_batch_record.unit_cost);
        v_qty_to_deduct := v_qty_to_deduct - v_consume_qty;
    END LOOP;

    -- Deficit sale creates negative batch linked via DEFERRABLE transaction_item_id FK
    IF v_qty_to_deduct > 0 THEN
        INSERT INTO public.inventory_batches (
            product_id, transaction_item_id, original_quantity, remaining_quantity,
            unit_cost, batch_timestamp
        ) VALUES (
            v_product_id, NEW.id, -v_qty_to_deduct, -v_qty_to_deduct,
            v_fallback_cost, NOW()
        );

        v_total_cogs := v_total_cogs + (v_qty_to_deduct * v_fallback_cost);
    END IF;

    NEW.fifo_actual_cogs := ROUND(v_total_cogs, 2);
    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.fifo_trigger_sale_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_consumption RECORD;
BEGIN
    FOR v_consumption IN
        SELECT batch_id, quantity_consumed
        FROM public.inventory_consumptions
        WHERE transaction_item_id = OLD.id
        FOR UPDATE
    LOOP
        UPDATE public.inventory_batches
        SET remaining_quantity = remaining_quantity + v_consumption.quantity_consumed
        WHERE id = v_consumption.batch_id;
    END LOOP;

    -- Remove any deficit negative batch created directly by this item
    DELETE FROM public.inventory_batches
    WHERE transaction_item_id = OLD.id
      AND original_quantity < 0;

    RETURN OLD;
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_stock_adjustment(
    p_product_id uuid,
    p_adjustment_qty numeric,
    p_unit_cost numeric,
    p_reason text,
    p_driver_id uuid,
    p_register_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_tx_id UUID;
    v_tx_item_id UUID;
    v_product_name TEXT;
    v_product_brand TEXT;
    v_product_ref TEXT;
    v_clean_cost NUMERIC(15,4);
    v_total_amount NUMERIC(15,2) := 0;
    v_remaining_to_stock NUMERIC;
    v_neg_batch RECORD;
    v_absorb_qty NUMERIC;
    v_qty_to_deduct NUMERIC;
    v_batch_record RECORD;
    v_consume_qty NUMERIC;
    v_consumed_cost NUMERIC;
    v_total_cogs NUMERIC := 0;
BEGIN
    IF COALESCE(p_adjustment_qty, 0) = 0 THEN
        RAISE EXCEPTION 'Adjustment quantity cannot be zero';
    END IF;

    SELECT name, brand, reference
    INTO v_product_name, v_product_brand, v_product_ref
    FROM public.products
    WHERE id = p_product_id
    FOR UPDATE;

    IF v_product_name IS NULL THEN
        RAISE EXCEPTION 'Product not found';
    END IF;

    IF p_adjustment_qty > 0 THEN
        v_clean_cost := GREATEST(0, COALESCE(p_unit_cost, 0));
        v_total_amount := ROUND(p_adjustment_qty * v_clean_cost, 2);

        -- Valid category ('income') + source ('inventory') matching P&L and CHECK constraint
        INSERT INTO public.transactions (
            category, party_type, total_amount, amount_paid,
            debt_before, debt_after, created_by, driver_id, payment_method, source, notes
        ) VALUES (
            'income', 'system', v_total_amount, 0,
            0, 0, p_driver_id, p_driver_id, 'none', 'inventory', 'Stock Add: ' || COALESCE(p_reason, '')
        ) RETURNING id INTO v_tx_id;

        INSERT INTO public.transaction_items (
            transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, total_price, discount_percent
        ) VALUES (
            v_tx_id, p_product_id, v_product_name, v_product_brand, v_product_ref,
            p_adjustment_qty, ROUND(v_clean_cost, 2), v_total_amount, 0
        ) RETURNING id INTO v_tx_item_id;

        v_remaining_to_stock := p_adjustment_qty;

        -- Absorb negative deficit batches first
        FOR v_neg_batch IN
            SELECT id, remaining_quantity
            FROM public.inventory_batches
            WHERE product_id = p_product_id
              AND remaining_quantity < 0
            ORDER BY batch_timestamp ASC, created_at ASC
            FOR UPDATE
        LOOP
            EXIT WHEN v_remaining_to_stock <= 0;

            v_absorb_qty := LEAST(v_remaining_to_stock, ABS(v_neg_batch.remaining_quantity));

            UPDATE public.inventory_batches
            SET remaining_quantity = remaining_quantity + v_absorb_qty
            WHERE id = v_neg_batch.id;

            v_remaining_to_stock := v_remaining_to_stock - v_absorb_qty;
        END LOOP;

        -- Correct column name: transaction_item_id (not purchase_item_id)
        INSERT INTO public.inventory_batches (
            product_id, transaction_item_id, original_quantity, remaining_quantity, unit_cost, batch_timestamp
        ) VALUES (
            p_product_id, v_tx_item_id, p_adjustment_qty, v_remaining_to_stock, v_clean_cost, NOW()
        );

    ELSE
        v_qty_to_deduct := ABS(p_adjustment_qty);

        -- Valid category ('expense') + source ('inventory'); trg_expense_cashbox_sync skips source='inventory'
        INSERT INTO public.transactions (
            category, party_type, total_amount, amount_paid,
            debt_before, debt_after, created_by, driver_id, payment_method, source, notes
        ) VALUES (
            'expense', 'system', 0, 0,
            0, 0, p_driver_id, p_driver_id, 'none', 'inventory', 'Stock Loss: ' || COALESCE(p_reason, '')
        ) RETURNING id INTO v_tx_id;

        INSERT INTO public.transaction_items (
            transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, total_price, discount_percent
        ) VALUES (
            v_tx_id, p_product_id, v_product_name, v_product_brand, v_product_ref,
            v_qty_to_deduct, 0, 0, 0
        ) RETURNING id INTO v_tx_item_id;

        FOR v_batch_record IN
            SELECT id, remaining_quantity, unit_cost
            FROM public.inventory_batches
            WHERE product_id = p_product_id AND remaining_quantity > 0
            ORDER BY batch_timestamp ASC, created_at ASC
            FOR UPDATE
        LOOP
            EXIT WHEN v_qty_to_deduct <= 0;

            v_consume_qty := LEAST(v_batch_record.remaining_quantity, v_qty_to_deduct);
            v_consumed_cost := v_consume_qty * v_batch_record.unit_cost;
            v_total_cogs := v_total_cogs + v_consumed_cost;

            UPDATE public.inventory_batches
            SET remaining_quantity = remaining_quantity - v_consume_qty
            WHERE id = v_batch_record.id;

            INSERT INTO public.inventory_consumptions (
                batch_id, transaction_item_id, quantity_consumed, unit_cost
            ) VALUES (
                v_batch_record.id, v_tx_item_id, v_consume_qty, v_batch_record.unit_cost
            );

            v_qty_to_deduct := v_qty_to_deduct - v_consume_qty;
        END LOOP;

        IF v_qty_to_deduct > 0 THEN
            RAISE EXCEPTION 'Insufficient stock in FIFO batches. Cannot shrink % units. Physical count mismatch.', v_qty_to_deduct;
        END IF;

        v_total_cogs := ROUND(v_total_cogs, 2);

        UPDATE public.transaction_items
        SET unit_price = ROUND(v_total_cogs / ABS(p_adjustment_qty), 2),
            total_price = v_total_cogs,
            fifo_actual_cogs = v_total_cogs
        WHERE id = v_tx_item_id;

        UPDATE public.transactions
        SET total_amount = v_total_cogs
        WHERE id = v_tx_id;
    END IF;

    RETURN v_tx_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_return_transaction(
    p_parent_transaction_id uuid,
    p_category text,
    p_party_id uuid,
    p_party_type text,
    p_driver_id uuid,
    p_register_id uuid,
    p_items jsonb,
    p_apply_to_debt boolean
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_return_tx_id UUID;
    v_return_item_id UUID;
    v_total_return_amount DECIMAL(15, 2) := 0;
    v_item JSONB;
    v_orig_item_id UUID;
    v_product_id UUID;
    v_orig_qty DECIMAL(15, 2);
    v_orig_returned_qty DECIMAL(15, 2);
    v_orig_unit_price DECIMAL(15, 2);
    v_orig_total_price DECIMAL(15, 2);
    v_orig_cogs DECIMAL(15, 2);
    v_net_unit_price DECIMAL(15, 2);
    v_return_qty DECIMAL(15, 2);
    v_return_price DECIMAL(15, 2);
    v_item_total DECIMAL(15, 2);
    v_return_cogs DECIMAL(15, 2);
    v_batch_unit_cost NUMERIC;
    v_remaining_to_stock NUMERIC;
    v_neg_batch RECORD;
    v_absorb_qty NUMERIC;
    v_qty_to_deduct NUMERIC;
    v_batch_record RECORD;
    v_consume_qty NUMERIC;
    v_consumed_cost NUMERIC;
    v_current_debt DECIMAL(15, 2) := 0;
    v_new_debt DECIMAL(15, 2) := 0;
    v_original_tx_id UUID;
    v_parent_cancelled BOOLEAN;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
BEGIN
    IF p_category NOT IN ('sale_return', 'purchase_return') THEN
        RAISE EXCEPTION 'Invalid return category: %', p_category;
    END IF;

    IF p_party_id IS NULL OR p_driver_id IS NULL THEN
        RAISE EXCEPTION 'party_id and driver_id are required.';
    END IF;

    IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Return items cannot be empty.';
    END IF;

    -- Lock hierarchy: 1. profiles (when applying to debt)
    IF p_apply_to_debt THEN
        SELECT ROUND(COALESCE(total_debt, 0), 2)
        INTO v_current_debt
        FROM public.profiles
        WHERE id = p_party_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Party profile not found: %', p_party_id;
        END IF;
    ELSE
        IF p_register_id IS NULL THEN
            RAISE EXCEPTION 'Register ID is required for cash settlement';
        END IF;
    END IF;

    -- Insert header at 0 first; trg_update_profile_debt will apply the single net delta
    -- once total_amount is updated at the end (no manual profiles.total_debt UPDATE!).
    INSERT INTO public.transactions (
        category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, created_by, driver_id, parent_transaction_id, payment_method, source
    ) VALUES (
        p_category, p_party_id, p_party_type, 0, 0,
        0, 0, p_driver_id, p_driver_id, p_parent_transaction_id,
        CASE WHEN p_apply_to_debt THEN 'debt' ELSE 'cash' END,
        'return'
    ) RETURNING id INTO v_return_tx_id;

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_orig_item_id := (v_item->>'id')::UUID;
        v_return_qty := ROUND((v_item->>'return_qty')::DECIMAL, 2);
        v_return_price := ROUND((v_item->>'unit_price')::DECIMAL, 2);
        v_item_total := ROUND(v_return_qty * v_return_price, 2);

        BEGIN
            v_original_tx_id := (v_item->>'original_tx_id')::UUID;
        EXCEPTION WHEN OTHERS THEN
            v_original_tx_id := p_parent_transaction_id;
        END;

        IF v_original_tx_id IS NOT NULL THEN
            SELECT COALESCE(is_cancelled, false) INTO v_parent_cancelled
            FROM public.transactions
            WHERE id = v_original_tx_id
            FOR UPDATE;

            IF FOUND AND v_parent_cancelled THEN
                RAISE EXCEPTION 'Cannot create return against a cancelled transaction.';
            END IF;
        END IF;

        -- Lock original item
        SELECT product_id, quantity, COALESCE(returned_quantity, 0), unit_price, total_price, COALESCE(fifo_actual_cogs, 0)
        INTO v_product_id, v_orig_qty, v_orig_returned_qty, v_orig_unit_price, v_orig_total_price, v_orig_cogs
        FROM public.transaction_items
        WHERE id = v_orig_item_id
        FOR UPDATE;

        IF v_orig_qty IS NULL THEN
            RAISE EXCEPTION 'Original item not found: %', v_item->>'id';
        END IF;

        IF v_return_qty <= 0 THEN
            RAISE EXCEPTION 'Return quantity must be positive';
        END IF;

        IF v_return_qty != TRUNC(v_return_qty) THEN
            RAISE EXCEPTION 'Return quantity (%) must be a whole integer.', v_return_qty;
        END IF;

        IF (v_orig_returned_qty + v_return_qty) > v_orig_qty THEN
            RAISE EXCEPTION 'Cannot return more than available quantity for item %', v_item->>'product_name';
        END IF;

        -- Validate against net effective unit price (never refund more than net paid)
        IF COALESCE(v_orig_total_price, 0) > 0 AND v_orig_qty > 0 THEN
            v_net_unit_price := ROUND(v_orig_total_price / v_orig_qty, 2);
        ELSE
            v_net_unit_price := ROUND(v_orig_unit_price, 2);
        END IF;

        IF v_return_price > v_net_unit_price THEN
            RAISE EXCEPTION 'Return price (%) cannot exceed original net unit price (%) for item %', v_return_price, v_net_unit_price, v_item->>'product_name';
        END IF;

        UPDATE public.transaction_items
        SET returned_quantity = ROUND(returned_quantity + v_return_qty, 2)
        WHERE id = v_orig_item_id;

        INSERT INTO public.transaction_items (
            transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, total_price, discount_percent,
            original_transaction_id, original_transaction_item_id
        ) VALUES (
            v_return_tx_id, v_product_id, v_item->>'product_name', v_item->>'product_brand', v_item->>'product_reference',
            v_return_qty, v_return_price, v_item_total, 0,
            v_original_tx_id, v_orig_item_id
        ) RETURNING id INTO v_return_item_id;

        -- FIFO Inventory & COGS Handling (trg_inventory_snapshot_batches updates products.stock_actuel)
        IF p_category = 'sale_return' THEN
            IF v_orig_cogs > 0 AND v_orig_qty > 0 THEN
                v_return_cogs := ROUND((v_orig_cogs / v_orig_qty) * v_return_qty, 2);
                v_batch_unit_cost := ROUND(v_return_cogs / v_return_qty, 4);
            ELSE
                SELECT COALESCE(NULLIF(buying_price, 0), 0)
                INTO v_batch_unit_cost
                FROM public.products
                WHERE id = v_product_id;
                v_return_cogs := ROUND(v_batch_unit_cost * v_return_qty, 2);
            END IF;

            UPDATE public.transaction_items
            SET fifo_actual_cogs = v_return_cogs
            WHERE id = v_return_item_id;

            v_remaining_to_stock := v_return_qty;

            -- Absorb negative deficit batches first
            FOR v_neg_batch IN
                SELECT id, remaining_quantity
                FROM public.inventory_batches
                WHERE product_id = v_product_id
                  AND remaining_quantity < 0
                ORDER BY batch_timestamp ASC, created_at ASC
                FOR UPDATE
            LOOP
                EXIT WHEN v_remaining_to_stock <= 0;
                v_absorb_qty := LEAST(v_remaining_to_stock, ABS(v_neg_batch.remaining_quantity));
                UPDATE public.inventory_batches
                SET remaining_quantity = remaining_quantity + v_absorb_qty
                WHERE id = v_neg_batch.id;
                v_remaining_to_stock := v_remaining_to_stock - v_absorb_qty;
            END LOOP;

            INSERT INTO public.inventory_batches (
                product_id, transaction_item_id, original_quantity, remaining_quantity,
                unit_cost, batch_timestamp
            ) VALUES (
                v_product_id, v_return_item_id, v_return_qty, v_remaining_to_stock,
                v_batch_unit_cost, NOW()
            );

        ELSIF p_category = 'purchase_return' THEN
            v_qty_to_deduct := v_return_qty;
            v_consumed_cost := 0;

            -- Prefer the exact batch created by the original purchase item first, then FIFO
            FOR v_batch_record IN
                SELECT id, remaining_quantity, unit_cost
                FROM public.inventory_batches
                WHERE product_id = v_product_id
                  AND remaining_quantity > 0
                ORDER BY (CASE WHEN transaction_item_id = v_orig_item_id THEN 0 ELSE 1 END) ASC,
                         batch_timestamp ASC, created_at ASC
                FOR UPDATE
            LOOP
                EXIT WHEN v_qty_to_deduct <= 0;

                v_consume_qty := LEAST(v_batch_record.remaining_quantity, v_qty_to_deduct);

                UPDATE public.inventory_batches
                SET remaining_quantity = remaining_quantity - v_consume_qty
                WHERE id = v_batch_record.id;

                INSERT INTO public.inventory_consumptions (
                    batch_id, transaction_item_id, quantity_consumed, unit_cost
                ) VALUES (
                    v_batch_record.id, v_return_item_id, v_consume_qty, v_batch_record.unit_cost
                );

                v_consumed_cost := v_consumed_cost + (v_consume_qty * v_batch_record.unit_cost);
                v_qty_to_deduct := v_qty_to_deduct - v_consume_qty;
            END LOOP;

            IF v_qty_to_deduct > 0 THEN
                RAISE EXCEPTION 'Stock insuffisant dans les lots FIFO pour le retour fournisseur de l''article % (manquant: %).', v_item->>'product_name', v_qty_to_deduct;
            END IF;

            UPDATE public.transaction_items
            SET fifo_actual_cogs = ROUND(v_consumed_cost, 2)
            WHERE id = v_return_item_id;
        END IF;

        v_total_return_amount := ROUND(v_total_return_amount + v_item_total, 2);
    END LOOP;

    IF p_apply_to_debt THEN
        v_new_debt := ROUND(v_current_debt - v_total_return_amount, 2);

        -- Updating total_amount fires trg_update_profile_debt ONCE to decrement total_debt.
        UPDATE public.transactions
        SET total_amount = v_total_return_amount,
            debt_before = v_current_debt,
            debt_after = v_new_debt
        WHERE id = v_return_tx_id;
    ELSE
        SELECT is_closed, COALESCE(status, 'open')
        INTO v_reg_closed, v_reg_status
        FROM public.cash_registers
        WHERE id = p_register_id
        FOR UPDATE;

        IF NOT FOUND OR v_reg_closed OR v_reg_status != 'open' THEN
            RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
        END IF;

        IF p_category = 'sale_return' THEN
            INSERT INTO public.cash_transactions (
                register_id, transaction_id, title, amount, is_inflow, category, type
            ) VALUES (
                p_register_id, v_return_tx_id, 'Refund for Sale Return', v_total_return_amount, false, 'sale_return', 'sale_return'
            );
        ELSIF p_category = 'purchase_return' THEN
            INSERT INTO public.cash_transactions (
                register_id, transaction_id, title, amount, is_inflow, category, type
            ) VALUES (
                p_register_id, v_return_tx_id, 'Refund from Purchase Return', v_total_return_amount, true, 'purchase_return', 'purchase_return'
            );
        END IF;

        UPDATE public.transactions
        SET total_amount = v_total_return_amount,
            amount_paid = v_total_return_amount,
            debt_before = 0,
            debt_after = 0
        WHERE id = v_return_tx_id;
    END IF;

    RETURN v_return_tx_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_return_transaction(
    p_return_transaction_id uuid,
    p_user_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_return_tx RECORD;
    v_item RECORD;
    v_parent_item_id UUID;
    v_batch_record RECORD;
    v_consumption RECORD;
    v_total_return_amount DECIMAL(15, 2);
    v_cash_tx RECORD;
    v_cash_tx_id UUID := NULL;
    v_cash_register_id UUID := NULL;
    v_target_register_id UUID;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
BEGIN
    -- Lock hierarchy: profiles first, then transactions
    PERFORM 1
    FROM public.profiles p
    WHERE p.id = (SELECT party_id FROM public.transactions WHERE id = p_return_transaction_id)
    FOR UPDATE;

    SELECT * INTO v_return_tx
    FROM public.transactions
    WHERE id = p_return_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Return transaction not found.';
    END IF;

    IF COALESCE(v_return_tx.is_cancelled, false) THEN
        RAISE EXCEPTION 'This return transaction is already cancelled.';
    END IF;

    IF v_return_tx.category NOT IN ('sale_return', 'purchase_return') THEN
        RAISE EXCEPTION 'Cannot cancel transaction of category %', v_return_tx.category;
    END IF;

    v_total_return_amount := ROUND(v_return_tx.total_amount, 2);

    FOR v_item IN
        SELECT * FROM public.transaction_items WHERE transaction_id = p_return_transaction_id FOR UPDATE
    LOOP
        IF v_return_tx.category = 'sale_return' THEN
            SELECT * INTO v_batch_record
            FROM public.inventory_batches
            WHERE transaction_item_id = v_item.id
            FOR UPDATE;

            IF FOUND THEN
                IF v_batch_record.remaining_quantity < v_batch_record.original_quantity THEN
                    RAISE EXCEPTION 'Impossible d''annuler cet Avoir : Les articles retournés (%) ont déjà été revendus ou absorbés.', v_item.product_name;
                END IF;
                -- Deleting the batch triggers update_inventory_batch_deltas to decrement stock_actuel
                DELETE FROM public.inventory_batches WHERE id = v_batch_record.id;
            END IF;

        ELSIF v_return_tx.category = 'purchase_return' THEN
            -- Restore batches consumed by this purchase_return (trigger restores stock_actuel)
            FOR v_consumption IN
                SELECT batch_id, quantity_consumed
                FROM public.inventory_consumptions
                WHERE transaction_item_id = v_item.id
                FOR UPDATE
            LOOP
                UPDATE public.inventory_batches
                SET remaining_quantity = remaining_quantity + v_consumption.quantity_consumed
                WHERE id = v_consumption.batch_id;
            END LOOP;

            DELETE FROM public.inventory_consumptions
            WHERE transaction_item_id = v_item.id;
        END IF;

        -- Restore returned_quantity using exact original_transaction_item_id when available
        v_parent_item_id := v_item.original_transaction_item_id;
        IF v_parent_item_id IS NULL THEN
            SELECT id INTO v_parent_item_id
            FROM public.transaction_items
            WHERE transaction_id = COALESCE(v_item.original_transaction_id, v_return_tx.parent_transaction_id)
              AND product_id = v_item.product_id
            LIMIT 1;
        END IF;

        IF v_parent_item_id IS NOT NULL THEN
            UPDATE public.transaction_items
            SET returned_quantity = GREATEST(0, ROUND(COALESCE(returned_quantity, 0) - v_item.quantity, 2))
            WHERE id = v_parent_item_id;
        END IF;
    END LOOP;

    -- Cash reversal (if settled in cash)
    IF COALESCE(v_return_tx.payment_method, 'debt') != 'debt' AND COALESCE(v_return_tx.amount_paid, 0) > 0 THEN
        SELECT * INTO v_cash_tx
        FROM public.cash_transactions
        WHERE transaction_id = p_return_transaction_id
        LIMIT 1;

        IF NOT FOUND THEN
            SELECT * INTO v_cash_tx
            FROM public.cash_transactions
            WHERE category = v_return_tx.category
              AND amount = v_total_return_amount
              AND ABS(EXTRACT(EPOCH FROM (created_at - v_return_tx.created_at))) < 10
            LIMIT 1;
        END IF;

        IF FOUND THEN
            v_cash_tx_id := v_cash_tx.id;
            v_cash_register_id := v_cash_tx.register_id;

            SELECT is_closed, COALESCE(status, 'open')
            INTO v_reg_closed, v_reg_status
            FROM public.cash_registers
            WHERE id = v_cash_register_id
            FOR UPDATE;

            IF FOUND AND NOT v_reg_closed AND v_reg_status = 'open' THEN
                v_target_register_id := v_cash_register_id;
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
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour annuler le remboursement en espèces.';
        END IF;

        INSERT INTO public.cash_transactions (
            register_id, transaction_id, linked_transaction_id,
            title, amount, is_inflow, category, type
        ) VALUES (
            v_target_register_id,
            p_return_transaction_id,
            v_cash_tx_id,
            'Annulation de Remboursement - Avoir',
            v_total_return_amount,
            (v_return_tx.category = 'sale_return'),
            'reversal',
            'reversal'
        );
    END IF;

    -- Setting is_cancelled = true fires trg_update_profile_debt ONCE (no manual profile UPDATE!).
    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = p_user_id
    WHERE id = p_return_transaction_id;

    IF p_user_id IS NOT NULL THEN
        INSERT INTO public.transaction_logs (
            transaction_id, user_id, action_type, old_status, new_status, reason
        ) VALUES (
            p_return_transaction_id, p_user_id, 'CANCEL_RETURN', 'VALIDATED', 'CANCELLED', 'Annulation Avoir'
        );
    END IF;

    RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_sale_transaction(
    p_transaction_id uuid,
    p_user_id uuid,
    p_reason text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_transaction RECORD;
    v_item RECORD;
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

    -- Delete consumption records so subsequent deletions cannot double-restore via fifo_trigger_sale_delete
    DELETE FROM public.inventory_consumptions
    WHERE transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id);

    -- Remove any negative deficit batches directly linked to this sale's items
    DELETE FROM public.inventory_batches
    WHERE transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id)
      AND original_quantity < 0;

    -- Compensating cash movements (route to open register if original is closed)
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

    -- Setting is_cancelled = true fires trg_update_profile_debt to restore customer debt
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
    RAISE EXCEPTION 'Erreur lors de l''annulation de la vente: %', SQLERRM;
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_purchase_transaction(
    p_transaction_id uuid,
    p_user_id uuid,
    p_reason text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_transaction RECORD;
    v_item RECORD;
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

    -- Deleting batches triggers trg_inventory_snapshot_batches to decrement products.stock_actuel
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
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer le remboursement en espèces.';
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

    RETURN json_build_object('success', true, 'message', 'Achat annulé avec succès, lots supprimés et paiements remboursés.');
EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'Erreur lors de l''annulation de l''achat: %', SQLERRM;
END;
$function$;

CREATE OR REPLACE FUNCTION public.execute_retour_en_brouillon(
    p_pre_order_id uuid,
    p_user_id uuid,
    p_reason text DEFAULT 'Non spécifié'::text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_pre_order RECORD;
    v_transaction RECORD;
    v_item RECORD;
    v_consumption RECORD;
    v_batch_count INT;
BEGIN
    SELECT * INTO v_pre_order
    FROM public.pre_orders
    WHERE id = p_pre_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN json_build_object('success', false, 'message', 'Devis introuvable.');
    END IF;

    IF v_pre_order.converted_transaction_id IS NULL THEN
        RETURN json_build_object('success', false, 'message', 'Ce devis n''a pas de transaction convertie.');
    END IF;

    PERFORM 1
    FROM public.profiles p
    WHERE p.id = (SELECT party_id FROM public.transactions WHERE id = v_pre_order.converted_transaction_id)
    FOR UPDATE;

    SELECT * INTO v_transaction
    FROM public.transactions
    WHERE id = v_pre_order.converted_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN json_build_object('success', false, 'message', 'Transaction liée introuvable.');
    END IF;

    IF COALESCE(v_transaction.is_cancelled, false) THEN
        RETURN json_build_object('success', false, 'message', 'La transaction liée est déjà annulée.');
    END IF;

    IF COALESCE(v_transaction.amount_paid, 0) > 0 THEN
        RETURN json_build_object('success', false, 'message', 'La transaction a des paiements actifs. Annulez-les d''abord.');
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.transaction_items
        WHERE transaction_id = v_transaction.id AND COALESCE(returned_quantity, 0) > 0
    ) THEN
        RETURN json_build_object('success', false, 'message', 'La transaction possède des retours (Avoirs) actifs. Annulez-les d''abord.');
    END IF;

    IF v_transaction.category = 'sale' THEN
        SELECT COUNT(*) INTO v_batch_count
        FROM public.inventory_consumptions ic
        JOIN public.inventory_batches ib ON ic.batch_id = ib.id
        WHERE ic.transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = v_transaction.id)
          AND (ib.remaining_quantity + ic.quantity_consumed) < ib.original_quantity;

        IF v_batch_count > 0 THEN
            RETURN json_build_object('success', false, 'message', 'Impossible de retourner en brouillon : certains lots consommés ont été modifiés ultérieurement.');
        END IF;

        FOR v_item IN
            SELECT id FROM public.transaction_items WHERE transaction_id = v_transaction.id FOR UPDATE
        LOOP
            FOR v_consumption IN
                SELECT batch_id, quantity_consumed
                FROM public.inventory_consumptions
                WHERE transaction_item_id = v_item.id
                FOR UPDATE
            LOOP
                UPDATE public.inventory_batches
                SET remaining_quantity = remaining_quantity + v_consumption.quantity_consumed
                WHERE id = v_consumption.batch_id;
            END LOOP;

            DELETE FROM public.inventory_consumptions WHERE transaction_item_id = v_item.id;
            DELETE FROM public.inventory_batches WHERE transaction_item_id = v_item.id AND original_quantity < 0;
        END LOOP;

    ELSIF v_transaction.category = 'purchase' THEN
        SELECT COUNT(*) INTO v_batch_count
        FROM public.inventory_batches
        WHERE transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = v_transaction.id)
          AND remaining_quantity < original_quantity;

        IF v_batch_count > 0 THEN
            RETURN json_build_object('success', false, 'message', 'Impossible de retourner en brouillon : des produits de cet achat ont déjà été consommés.');
        END IF;

        FOR v_item IN
            SELECT id FROM public.transaction_items WHERE transaction_id = v_transaction.id FOR UPDATE
        LOOP
            DELETE FROM public.inventory_batches WHERE transaction_item_id = v_item.id;
        END LOOP;
    END IF;

    -- Keep category valid against CHECK constraint and trigger debt reversal via is_cancelled = true
    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = p_user_id,
        cancellation_reason = p_reason,
        notes = COALESCE(notes, '') || E'\n[Annulé et Retourné en Brouillon] Raison: ' || COALESCE(p_reason, ''),
        amount_paid = 0,
        debt_after = debt_before
    WHERE id = v_transaction.id;

    UPDATE public.pre_orders
    SET status = 'Brouillon',
        converted_transaction_id = NULL
    WHERE id = p_pre_order_id;

    INSERT INTO public.transaction_logs (
        transaction_id, pre_order_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_transaction.id, p_pre_order_id, p_user_id,
        'RETURNED_TO_BROUILLON', 'CONVERTED', 'CANCELLED', p_reason,
        json_build_object('amount_reversed', v_transaction.total_amount, 'category', v_transaction.category)
    );

    RETURN json_build_object('success', true, 'message', 'Retour en brouillon exécuté avec succès.');
END;
$function$;


-- ----------------------------------------------------------------------------
-- 4. CASHBOX TRIGGERS, EXPENSES, TRANSFERS, HANDOVERS & CLOSURES
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.update_cash_register_current_balance()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
BEGIN
    IF (TG_OP = 'INSERT') THEN
        IF NEW.register_id IS NOT NULL THEN
            UPDATE public.cash_registers
            SET current_balance = ROUND(
                COALESCE(current_balance, 0) + CASE WHEN NEW.is_inflow THEN NEW.amount ELSE -NEW.amount END,
                2
            )
            WHERE id = NEW.register_id;
        END IF;
        RETURN NEW;
    END IF;

    IF (TG_OP = 'DELETE') THEN
        IF OLD.register_id IS NOT NULL THEN
            UPDATE public.cash_registers
            SET current_balance = ROUND(
                COALESCE(current_balance, 0) - CASE WHEN OLD.is_inflow THEN OLD.amount ELSE -OLD.amount END,
                2
            )
            WHERE id = OLD.register_id;
        END IF;
        RETURN OLD;
    END IF;

    IF (TG_OP = 'UPDATE') THEN
        IF OLD.register_id IS NOT NULL THEN
            UPDATE public.cash_registers
            SET current_balance = ROUND(
                COALESCE(current_balance, 0) - CASE WHEN OLD.is_inflow THEN OLD.amount ELSE -OLD.amount END,
                2
            )
            WHERE id = OLD.register_id;
        END IF;

        IF NEW.register_id IS NOT NULL THEN
            UPDATE public.cash_registers
            SET current_balance = ROUND(
                COALESCE(current_balance, 0) + CASE WHEN NEW.is_inflow THEN NEW.amount ELSE -NEW.amount END,
                2
            )
            WHERE id = NEW.register_id;
        END IF;
        RETURN NEW;
    END IF;

    RETURN NULL;
END;
$function$;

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

    IF v_status = 'pending_handover' AND current_setting('app.in_handover_approval', true) IS DISTINCT FROM 'true' THEN
        RAISE EXCEPTION 'Opération interdite : La caisse est en attente de validation de remise.';
    END IF;

    IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.trg_auto_cash_inflow()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    active_register_id uuid;
    v_amt NUMERIC(15,2);
BEGIN
    v_amt := ROUND(COALESCE(NEW.amount_paid, 0), 2);
    -- Preserves 'Espèces' scope so Flutter 'cash' calls (which manage cashbox separately until Phase 3) do not double-insert.
    IF NEW.payment_method = 'Espèces' AND v_amt > 0 AND NEW.category IN ('sale', 'customer_payment', 'income') THEN
        SELECT id INTO active_register_id
        FROM public.cash_registers
        WHERE driver_id = NEW.created_by
          AND is_closed = false
          AND COALESCE(status, 'open') = 'open'
        ORDER BY date DESC, created_at DESC
        LIMIT 1
        FOR UPDATE;

        IF active_register_id IS NULL THEN
            RAISE EXCEPTION 'Opération impossible : Aucune caisse ouverte n''a été trouvée. Veuillez ouvrir une caisse avant d''encaisser des espèces.';
        END IF;

        INSERT INTO public.cash_transactions (
            register_id, transaction_id, title, amount, is_inflow, type, category, timestamp, created_at
        ) VALUES (
            active_register_id, NEW.id, 'Encaissement (' || NEW.category || ')',
            v_amt, true, 'INFLOW', NEW.category, NOW(), NOW()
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
BEGIN
    v_amt := ROUND(COALESCE(NEW.amount_paid, 0), 2);
    -- Excludes 'expense' (handled exclusively by trg_expense_cashbox_sync_fn) to prevent double outflow.
    IF NEW.payment_method = 'Espèces' AND v_amt > 0 AND NEW.category IN ('purchase', 'supplier_payment', 'refund') THEN
        SELECT id, ROUND(COALESCE(current_balance, 0), 2) AS current_balance
        INTO active_register
        FROM public.cash_registers
        WHERE driver_id = NEW.created_by
          AND is_closed = false
          AND COALESCE(status, 'open') = 'open'
        ORDER BY date DESC, created_at DESC
        LIMIT 1
        FOR UPDATE;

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

CREATE OR REPLACE FUNCTION public.trg_expense_cashbox_sync_fn()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_is_closed BOOLEAN;
    v_status TEXT;
    v_old_is_closed BOOLEAN;
    v_category_name TEXT;
    v_amt NUMERIC(15,2);
BEGIN
    IF (TG_OP = 'INSERT' OR TG_OP = 'UPDATE') THEN
        -- Skip non-cash accounting expenses (inventory shrinkage & return variances)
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
            RAISE EXCEPTION 'Impossible d''ajouter cette dépense car la caisse est déjà clôturée ou en attente.';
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

CREATE OR REPLACE FUNCTION public.add_cash_transaction(
    arg_register_id uuid,
    arg_amount numeric,
    arg_is_inflow boolean,
    arg_title text,
    arg_category text,
    arg_order_id uuid DEFAULT NULL::uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
#variable_conflict use_column
DECLARE
    v_clean_amount NUMERIC(15,2);
    v_txn_id UUID;
    v_type TEXT;
BEGIN
    v_clean_amount := ROUND(COALESCE(arg_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant de l''opération de caisse doit être supérieur à zéro.';
    END IF;

    IF arg_category IN (
        'sale', 'delivery', 'expense', 'food', 'money income',
        'transfer_out', 'transfer_in', 'purchase', 'supplier_payment',
        'customer_payment', 'sale_return', 'purchase_return', 'fuel'
    ) THEN
        v_type := arg_category;
    ELSE
        v_type := NULL;
    END IF;

    INSERT INTO public.cash_transactions (
        register_id, title, amount, is_inflow, type, category, timestamp, order_id
    ) VALUES (
        arg_register_id, COALESCE(NULLIF(arg_title, ''), 'Opération de caisse'), v_clean_amount, arg_is_inflow, v_type, arg_category, NOW(), arg_order_id
    ) RETURNING id INTO v_txn_id;

    RETURN v_txn_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.submit_handover(
    arg_register_id uuid,
    arg_driver_amount numeric
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_reg RECORD;
    v_clean_amount NUMERIC(15,2);
BEGIN
    v_clean_amount := ROUND(COALESCE(arg_driver_amount, 0), 2);
    IF v_clean_amount < 0 THEN
        RAISE EXCEPTION 'Le montant déclaré ne peut pas être négatif.';
    END IF;

    SELECT is_closed, COALESCE(status, 'open') AS status
    INTO v_reg
    FROM public.cash_registers
    WHERE id = arg_register_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Caisse introuvable.';
    END IF;
    IF v_reg.is_closed OR v_reg.status != 'open' THEN
        RAISE EXCEPTION 'La caisse est déjà clôturée ou en attente de remise.';
    END IF;

    UPDATE public.cash_registers
    SET status = 'pending_handover',
        pending_handover_amount = v_clean_amount
    WHERE id = arg_register_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.approve_handover(
    arg_driver_register_id uuid,
    arg_admin_actual_amount numeric,
    arg_admin_register_id uuid,
    arg_discrepancy_reason text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_clean_actual NUMERIC(15,2);
    v_driver_reg RECORD;
    v_admin_reg RECORD;
    v_expected_balance NUMERIC(15,2);
    v_discrepancy NUMERIC(15,2);
    v_out_id UUID;
    v_in_id UUID;
BEGIN
    v_clean_actual := ROUND(COALESCE(arg_admin_actual_amount, 0), 2);
    IF v_clean_actual < 0 THEN
        RAISE EXCEPTION 'Le montant réel compté ne peut pas être négatif.';
    END IF;

    IF arg_driver_register_id = arg_admin_register_id THEN
        RAISE EXCEPTION 'La caisse source et la caisse admin doivent être distinctes.';
    END IF;

    -- Lock both registers in deterministic ID order to prevent deadlocks
    PERFORM 1
    FROM public.cash_registers
    WHERE id IN (arg_driver_register_id, arg_admin_register_id)
    ORDER BY id ASC
    FOR UPDATE;

    SELECT * INTO v_driver_reg FROM public.cash_registers WHERE id = arg_driver_register_id;
    SELECT * INTO v_admin_reg  FROM public.cash_registers WHERE id = arg_admin_register_id;

    IF v_driver_reg.id IS NULL OR v_admin_reg.id IS NULL THEN
        RAISE EXCEPTION 'Caisse source ou caisse admin introuvable.';
    END IF;

    IF COALESCE(v_driver_reg.status, '') != 'pending_handover' OR v_driver_reg.is_closed THEN
        RAISE EXCEPTION 'La caisse n''est pas en attente de remise.';
    END IF;

    IF v_admin_reg.is_closed OR COALESCE(v_admin_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse admin de destination est clôturée.';
    END IF;

    v_expected_balance := ROUND(
        COALESCE(v_driver_reg.opening_balance, 0) +
        COALESCE((SELECT SUM(CASE WHEN is_inflow THEN amount ELSE -amount END) FROM public.cash_transactions WHERE register_id = arg_driver_register_id), 0),
        2
    );

    v_discrepancy := ROUND(v_clean_actual - v_expected_balance, 2);

    PERFORM set_config('app.in_handover_approval', 'true', true);

    IF v_discrepancy < 0 THEN
        INSERT INTO public.cash_transactions (
            register_id, title, amount, is_inflow, category
        ) VALUES (
            arg_driver_register_id, 'Ajustement: Manquant (Remise)', ABS(v_discrepancy), false, 'expense'
        );
    ELSIF v_discrepancy > 0 THEN
        INSERT INTO public.cash_transactions (
            register_id, title, amount, is_inflow, category
        ) VALUES (
            arg_driver_register_id, 'Ajustement: Excédent (Remise)', ABS(v_discrepancy), true, 'surplus'
        );
    END IF;

    IF v_clean_actual > 0 THEN
        v_out_id := gen_random_uuid();
        v_in_id := gen_random_uuid();

        INSERT INTO public.cash_transactions (
            id, register_id, title, amount, is_inflow, type, category, linked_transaction_id
        ) VALUES (
            v_out_id, arg_driver_register_id, 'Remise Sortante', v_clean_actual, false, 'transfer_out', 'transfer_out', NULL
        );

        INSERT INTO public.cash_transactions (
            id, register_id, title, amount, is_inflow, type, category, linked_transaction_id
        ) VALUES (
            v_in_id, arg_admin_register_id, 'Remise Entrante', v_clean_actual, true, 'transfer_in', 'transfer_in', v_out_id
        );

        UPDATE public.cash_transactions SET linked_transaction_id = v_in_id WHERE id = v_out_id;
    END IF;

    UPDATE public.cash_registers
    SET is_closed = true,
        status = 'closed',
        actual_closing_balance = v_clean_actual,
        discrepancy_amount = v_discrepancy,
        discrepancy_reason = arg_discrepancy_reason
    WHERE id = arg_driver_register_id;

    IF auth.uid() IS NOT NULL THEN
        INSERT INTO public.cash_register_audit_log (
            cash_register_id, action_type, performed_by, reason, metadata
        ) VALUES (
            arg_driver_register_id,
            'APPROVE_HANDOVER',
            auth.uid(),
            COALESCE(NULLIF(arg_discrepancy_reason, ''), 'Approbation de remise'),
            jsonb_build_object(
                'expected_balance', v_expected_balance,
                'actual_amount', v_clean_actual,
                'discrepancy_amount', v_discrepancy,
                'admin_register_id', arg_admin_register_id
            )
        );
    END IF;

    PERFORM set_config('app.in_handover_approval', 'false', true);
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.in_handover_approval', 'false', true);
    RAISE;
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
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_source_reg RECORD;
    v_target_reg RECORD;
    v_clean_actual NUMERIC(15,2);
    v_server_expected NUMERIC(15,2);
    v_discrepancy NUMERIC(15,2);
    v_out_id UUID;
    v_in_id UUID;
BEGIN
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

    IF v_source_reg.is_closed OR COALESCE(v_source_reg.status, 'open') = 'closed' THEN
        RAISE EXCEPTION 'La caisse source est déjà clôturée.';
    END IF;

    IF v_target_reg.is_closed OR COALESCE(v_target_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse de destination est clôturée.';
    END IF;

    -- Recompute authoritative expected balance server-side (ignore client-supplied arg_expected_balance)
    v_server_expected := ROUND(
        COALESCE(v_source_reg.opening_balance, 0) +
        COALESCE((SELECT SUM(CASE WHEN is_inflow THEN amount ELSE -amount END) FROM public.cash_transactions WHERE register_id = arg_source_register_id), 0),
        2
    );

    v_discrepancy := ROUND(v_clean_actual - v_server_expected, 2);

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
            v_out_id, arg_source_register_id, COALESCE(NULLIF(arg_source_title, ''), 'Transfert Clôture Sortant'), v_clean_actual, false, 'transfer_out', 'transfer_out', NULL
        );

        INSERT INTO public.cash_transactions (
            id, register_id, title, amount, is_inflow, type, category, linked_transaction_id
        ) VALUES (
            v_in_id, arg_target_register_id, COALESCE(NULLIF(arg_target_title, ''), 'Transfert Clôture Entrant'), v_clean_actual, true, 'transfer_in', 'transfer_in', v_out_id
        );

        UPDATE public.cash_transactions SET linked_transaction_id = v_in_id WHERE id = v_out_id;
    END IF;

    UPDATE public.cash_registers
    SET is_closed = true,
        status = 'closed',
        actual_closing_balance = v_clean_actual,
        discrepancy_amount = v_discrepancy,
        discrepancy_reason = arg_discrepancy_reason
    WHERE id = arg_source_register_id;

    IF auth.uid() IS NOT NULL THEN
        INSERT INTO public.cash_register_audit_log (
            cash_register_id, action_type, performed_by, reason, metadata
        ) VALUES (
            arg_source_register_id,
            'CLOSE_REGISTER',
            auth.uid(),
            COALESCE(NULLIF(arg_discrepancy_reason, ''), 'Clôture de caisse'),
            jsonb_build_object(
                'server_expected_balance', v_server_expected,
                'actual_closing_balance', v_clean_actual,
                'discrepancy_amount', v_discrepancy,
                'target_register_id', arg_target_register_id
            )
        );
    END IF;
END;
$function$;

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
SET search_path = public, pg_temp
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
        RAISE EXCEPTION 'La caisse source est clôturée ou en attente.';
    END IF;

    IF v_target_reg.is_closed OR COALESCE(v_target_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse cible est clôturée ou en attente.';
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
SET search_path = public, pg_temp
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
        RAISE EXCEPTION 'La caisse source est clôturée ou en attente.';
    END IF;

    IF v_dest_reg.is_closed OR COALESCE(v_dest_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse de destination est clôturée ou en attente.';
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

-- ----------------------------------------------------------------------------
-- 5. DETERMINISTIC TRIGGER EXECUTION ORDER ON public.transactions
-- Ensures FIFO allocation (trg_p...) and debt update (trg_t...) always acquire
-- locks on profiles/transactions BEFORE cashbox triggers (trg_z...) lock
-- cash_registers/cash_transactions, matching the global lock hierarchy.
-- ----------------------------------------------------------------------------

DROP TRIGGER IF EXISTS trg_auto_cash_inflow_trigger ON public.transactions;
DROP TRIGGER IF EXISTS trg_z_auto_cash_inflow_trigger ON public.transactions;
CREATE TRIGGER trg_z_auto_cash_inflow_trigger
  AFTER INSERT ON public.transactions
  FOR EACH ROW
  EXECUTE FUNCTION public.trg_auto_cash_inflow();

DROP TRIGGER IF EXISTS trg_auto_cash_outflow_trigger ON public.transactions;
DROP TRIGGER IF EXISTS trg_z_auto_cash_outflow_trigger ON public.transactions;
CREATE TRIGGER trg_z_auto_cash_outflow_trigger
  AFTER INSERT ON public.transactions
  FOR EACH ROW
  EXECUTE FUNCTION public.trg_auto_cash_outflow();

DROP TRIGGER IF EXISTS trg_expense_cashbox_sync ON public.transactions;
DROP TRIGGER IF EXISTS trg_z_expense_cashbox_sync ON public.transactions;
CREATE TRIGGER trg_z_expense_cashbox_sync
  AFTER INSERT OR DELETE OR UPDATE ON public.transactions
  FOR EACH ROW
  EXECUTE FUNCTION public.trg_expense_cashbox_sync_fn();

