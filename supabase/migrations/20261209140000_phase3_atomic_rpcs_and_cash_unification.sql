-- ============================================================================
-- PHASE 3: ATOMIC RPCs, REPORTING CLEANUP & UNIFIED CASH TRIGGER HANDLING
-- Target: PostgreSQL 17 (Supabase)
-- ============================================================================

-- 1. Drop the leftover 5-argument overload of get_split_bi_analytics
--    (The 5th argument is uuid, not text, so Phase 2's drop skipped it.)
DROP FUNCTION IF EXISTS public.get_split_bi_analytics(date, date, uuid, text, uuid);

-- 2. Atomic Order Delivery RPC (replaces multi-step non-atomic client writes
--    in Flutter OrderService.confirmDelivery)
CREATE OR REPLACE FUNCTION public.confirm_order_delivery(
    p_order_id uuid,
    p_paid_amount numeric,
    p_total_amount numeric,
    p_discount numeric DEFAULT 0,
    p_driver_id uuid DEFAULT NULL,
    p_customer_id uuid DEFAULT NULL,
    p_payment_method text DEFAULT 'cash'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_actor_id UUID;
    v_order RECORD;
    v_customer_id UUID;
    v_gross_total NUMERIC(15,2);
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_paid NUMERIC(15,2);
    v_debt_before NUMERIC(15,2) := 0;
    v_debt_after NUMERIC(15,2) := 0;
    v_tx_id UUID := gen_random_uuid();
    v_method TEXT;
    v_item JSONB;
    v_product_id UUID;
    v_qty INTEGER;
    v_item_total NUMERIC(15,2);
    v_unit_price NUMERIC(15,2);
    v_disc_pct NUMERIC(15,2);
BEGIN
    v_actor_id := COALESCE(p_driver_id, auth.uid());
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'User not authenticated';
    END IF;

    v_gross_total := ROUND(GREATEST(0, COALESCE(p_total_amount, 0)), 2);
    v_discount := ROUND(GREATEST(0, LEAST(COALESCE(p_discount, 0), v_gross_total)), 2);
    v_net_total := ROUND(v_gross_total - v_discount, 2);
    v_paid := ROUND(GREATEST(0, COALESCE(p_paid_amount, 0)), 2);
    v_method := COALESCE(NULLIF(TRIM(p_payment_method), ''), 'cash');

    -- Global lock hierarchy:
    -- 1. profiles -> 2. products -> 3. orders / transactions -> 4. cash_registers
    SELECT o.customer_id
    INTO v_customer_id
    FROM public.orders o
    WHERE o.id = p_order_id;

    v_customer_id := COALESCE(v_customer_id, p_customer_id);

    IF v_customer_id IS NOT NULL THEN
        SELECT ROUND(COALESCE(total_debt, 0), 2)
        INTO v_debt_before
        FROM public.profiles
        WHERE id = v_customer_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Customer profile not found: %', v_customer_id;
        END IF;
    END IF;

    -- Lock referenced products in deterministic UUID order before locking order/tx
    PERFORM 1
    FROM public.products p
    WHERE p.id IN (
        SELECT DISTINCT (elem->>'product_id')::UUID
        FROM public.orders o,
             LATERAL jsonb_array_elements(COALESCE(o.items, '[]'::jsonb)) elem
        WHERE o.id = p_order_id
          AND elem->>'product_id' IS NOT NULL
          AND elem->>'product_id' ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    )
    ORDER BY p.id ASC
    FOR UPDATE;

    SELECT *
    INTO v_order
    FROM public.orders
    WHERE id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Order not found: %', p_order_id;
    END IF;

    IF v_order.status = 'delivered' THEN
        RAISE EXCEPTION 'Order already delivered — debt already calculated';
    END IF;

    IF v_order.status = 'cancelled' THEN
        RAISE EXCEPTION 'Cannot deliver a cancelled order';
    END IF;

    v_customer_id := COALESCE(v_order.customer_id, p_customer_id);
    IF v_customer_id IS NULL THEN
        RAISE EXCEPTION 'Customer ID is required';
    END IF;

    v_debt_after := ROUND(v_debt_before + (v_net_total - v_paid), 2);

    -- Inserting into transactions fires:
    --  * trg_transactions_debt_update (updates profiles.total_debt once)
    --  * trg_z_auto_cash_inflow_trigger (updates cashbox once when cash/Espèces & v_paid > 0)
    INSERT INTO public.transactions (
        id, category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, created_by, driver_id, source, notes,
        discount, order_id, payment_method, created_at
    ) VALUES (
        v_tx_id, 'sale', v_customer_id, 'customer', v_net_total, v_paid,
        v_debt_before, v_debt_after, v_actor_id, v_actor_id, 'order_delivery',
        'Order Delivery #' || substring(p_order_id::text FROM 1 FOR 8),
        v_discount, p_order_id, v_method, NOW()
    );

    -- Inserting into transaction_items fires trg_fifo_sale_insert_action
    -- (FIFO inventory consumption + products.stock_actuel update)
    IF v_order.items IS NOT NULL AND jsonb_typeof(v_order.items) = 'array' THEN
        FOR v_item IN SELECT * FROM jsonb_array_elements(v_order.items)
        LOOP
            v_product_id := NULL;
            IF NULLIF(v_item->>'product_id', '') IS NOT NULL THEN
                v_product_id := (v_item->>'product_id')::UUID;
            END IF;

            v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INTEGER;
            v_item_total := ROUND(COALESCE((v_item->>'total_price')::NUMERIC, 0), 2);
            v_unit_price := ROUND(COALESCE(
                NULLIF((v_item->>'unit_price')::NUMERIC, 0),
                CASE WHEN v_qty > 0 THEN v_item_total / v_qty ELSE 0 END
            ), 2);
            v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);

            IF v_qty > 0 THEN
                INSERT INTO public.transaction_items (
                    transaction_id, product_id, product_name, quantity,
                    unit_price, discount_percent, total_price, product_brand, product_reference
                ) VALUES (
                    v_tx_id,
                    v_product_id,
                    COALESCE(NULLIF(v_item->>'product_name', ''), NULLIF(v_item->>'name', ''), 'Unknown'),
                    v_qty,
                    v_unit_price,
                    v_disc_pct,
                    v_item_total,
                    NULLIF(COALESCE(v_item->>'brand', v_item->>'product_brand'), ''),
                    NULLIF(COALESCE(v_item->>'reference', v_item->>'product_reference'), '')
                );
            END IF;
        END LOOP;
    END IF;

    UPDATE public.orders
    SET status = 'delivered',
        paid_amount = v_paid,
        total_amount = v_gross_total,
        delivered_at = NOW(),
        delivered_by = v_actor_id
    WHERE id = p_order_id;

    RETURN jsonb_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'order_id', p_order_id,
        'debt_before', v_debt_before,
        'debt_after', v_debt_after
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.confirm_order_delivery(uuid, numeric, numeric, numeric, uuid, uuid, text) TO authenticated;

-- 3. Unify 'Espèces' and 'cash' in server-side cashbox triggers
--    All Flutter & Desktop clients now rely on these atomic triggers instead of
--    manual cash_transactions inserts for sales, purchases, and debt payments.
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
