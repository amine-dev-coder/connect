-- ============================================================================
-- FIFO & Negative-Stock Accounting Integrity Overhaul:
-- 1. purchase_deficit_absorptions table + RLS (full traceability when purchases
--    or stock additions absorb prior negative deficit batches).
-- 2. fifo_trigger_sale_insert(): lock product row FOR UPDATE, remove retail
--    price_per_unit fallback -> use 0.00 temporary fallback when buying_price<=0.
-- 3. fifo_trigger_purchase_insert() & process_stock_adjustment(): lock product
--    row FOR UPDATE, record purchase_deficit_absorptions, and post explicit
--    cogs_variance transactions when actual cost != fallback cost.
-- 4. cancel_sale_transaction() & fifo_trigger_sale_delete(): restore absorbed
--    units back to source purchase batch (and cancel linked cogs_variance),
--    blocking safely if return_deficit_absorptions or missing lot prevents it.
-- 5. process_return_transaction() & confirm_order_delivery(): deterministic
--    product row locking (ORDER BY id ASC FOR UPDATE).
-- 6. P&L (get_profit_and_loss, get_comprehensive_financial_report),
--    get_analytics_inventory, get_dashboard_master_kpi, get_products_workspace,
--    and new Admin-only get_admin_deficit_products() RPC.
-- ============================================================================

-- 1. Table: purchase_deficit_absorptions
CREATE TABLE IF NOT EXISTS public.purchase_deficit_absorptions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    source_batch_id UUID NOT NULL REFERENCES public.inventory_batches(id) ON DELETE CASCADE,
    deficit_batch_id UUID REFERENCES public.inventory_batches(id) ON DELETE SET NULL,
    deficit_transaction_item_id UUID REFERENCES public.transaction_items(id) ON DELETE SET NULL,
    absorbed_qty NUMERIC(15,2) NOT NULL CHECK (absorbed_qty > 0),
    fallback_unit_cost NUMERIC(15,4) NOT NULL DEFAULT 0,
    replenishment_unit_cost NUMERIC(15,4) NOT NULL DEFAULT 0,
    variance_tx_id UUID REFERENCES public.transactions(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_purchase_deficit_absorptions_source
    ON public.purchase_deficit_absorptions (source_batch_id);
CREATE INDEX IF NOT EXISTS idx_purchase_deficit_absorptions_deficit_item
    ON public.purchase_deficit_absorptions (deficit_transaction_item_id);
CREATE INDEX IF NOT EXISTS idx_purchase_deficit_absorptions_deficit_batch
    ON public.purchase_deficit_absorptions (deficit_batch_id);

ALTER TABLE public.purchase_deficit_absorptions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Staff read purchase deficit absorptions" ON public.purchase_deficit_absorptions;
CREATE POLICY "Staff read purchase deficit absorptions"
    ON public.purchase_deficit_absorptions
    FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.profiles p
            WHERE p.id = (SELECT auth.uid()) AND p.role IN ('admin', 'driver')
        )
    );

-- 2. Harden fifo_trigger_sale_insert(): lock product row + remove retail fallback
CREATE OR REPLACE FUNCTION public.fifo_trigger_sale_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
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

    -- Lock product row first so concurrent mobile/desktop sales serialize cleanly per product
    SELECT ROUND(COALESCE(NULLIF(buying_price, 0), 0), 4)
    INTO v_fallback_cost
    FROM public.products
    WHERE id = v_product_id
    FOR UPDATE;

    v_fallback_cost := COALESCE(v_fallback_cost, 0);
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

-- 3. Harden fifo_trigger_purchase_insert(): product lock + absorptions + cogs_variance
CREATE OR REPLACE FUNCTION public.fifo_trigger_purchase_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_tx RECORD;
    v_prod_name TEXT;
    v_line_total NUMERIC(15,2);
    v_gross_items_total NUMERIC(15,2);
    v_header_ratio NUMERIC := 1;
    v_real_cost NUMERIC;
    v_remaining_to_stock NUMERIC;
    v_absorbed_total NUMERIC := 0;
    v_neg_batch RECORD;
    v_absorb_qty NUMERIC;
    v_var_amount NUMERIC(15,2);
    v_var_tx_id UUID;
    v_new_batch_id UUID;
    v_abs_records JSONB[] := '{}'::JSONB[];
    v_abs_item JSONB;
BEGIN
    SELECT category, discount, total_amount, created_by, driver_id, created_at
    INTO v_tx
    FROM public.transactions
    WHERE id = NEW.transaction_id
    LIMIT 1;

    IF v_tx.category IS NULL OR v_tx.category != 'purchase' THEN
        RETURN NEW;
    END IF;

    IF COALESCE(NEW.quantity, 0) <= 0 OR NEW.product_id IS NULL THEN
        RETURN NEW;
    END IF;

    -- Lock product row before batch mutation
    SELECT name INTO v_prod_name
    FROM public.products
    WHERE id = NEW.product_id
    FOR UPDATE;

    IF NEW.total_price IS NOT NULL
       AND ROUND(NEW.total_price, 2) = 0
       AND (COALESCE(NEW.unit_price, 0) = 0 OR COALESCE(NEW.discount_percent, 0) >= 100) THEN
        v_line_total := 0;
    ELSE
        v_line_total := ROUND(COALESCE(NULLIF(NEW.total_price, 0), NEW.quantity * NEW.unit_price), 2);
    END IF;

    IF COALESCE(v_tx.discount, 0) > 0 AND COALESCE(v_tx.total_amount, 0) >= 0 THEN
        v_gross_items_total := v_tx.total_amount + v_tx.discount;
        IF v_gross_items_total > 0 THEN
            v_header_ratio := v_tx.total_amount / v_gross_items_total;
        END IF;
    END IF;

    v_real_cost := ROUND((v_line_total * v_header_ratio) / NEW.quantity, 4);
    v_remaining_to_stock := NEW.quantity;

    FOR v_neg_batch IN
        SELECT id, transaction_item_id, remaining_quantity, unit_cost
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

        v_var_tx_id := NULL;
        v_var_amount := ROUND((v_real_cost - COALESCE(v_neg_batch.unit_cost, 0)) * v_absorb_qty, 2);
        IF ABS(v_var_amount) >= 0.01 THEN
            INSERT INTO public.transactions (
                category, party_id, party_type, total_amount, amount_paid,
                debt_before, debt_after, created_by, driver_id,
                parent_transaction_id, payment_method, source, notes
            ) VALUES (
                CASE WHEN v_var_amount > 0 THEN 'expense' ELSE 'income' END,
                NULL,
                'system',
                ABS(v_var_amount),
                0, 0, 0,
                COALESCE(v_tx.driver_id, v_tx.created_by, auth.uid()),
                COALESCE(v_tx.driver_id, v_tx.created_by, auth.uid()),
                NEW.transaction_id,
                'none',
                'cogs_variance',
                'Ajustement COGS FIFO (déficit comblé): ' || COALESCE(v_prod_name, 'Produit')
                    || ' (' || v_absorb_qty || ' u, provisoire ' || ROUND(COALESCE(v_neg_batch.unit_cost, 0), 2)
                    || ' -> réel ' || ROUND(v_real_cost, 2) || ' DA)'
            ) RETURNING id INTO v_var_tx_id;
        END IF;

        v_abs_records := array_append(v_abs_records, jsonb_build_object(
            'deficit_batch_id', v_neg_batch.id,
            'deficit_tx_item_id', v_neg_batch.transaction_item_id,
            'absorbed_qty', v_absorb_qty,
            'fallback_cost', COALESCE(v_neg_batch.unit_cost, 0),
            'variance_tx_id', v_var_tx_id
        ));

        v_remaining_to_stock := v_remaining_to_stock - v_absorb_qty;
        v_absorbed_total := v_absorbed_total + v_absorb_qty;
    END LOOP;

    INSERT INTO public.inventory_batches (
        product_id, transaction_item_id, original_quantity, remaining_quantity,
        absorbed_deficit_quantity, unit_cost, batch_timestamp
    ) VALUES (
        NEW.product_id,
        NEW.id,
        NEW.quantity,
        v_remaining_to_stock,
        v_absorbed_total,
        v_real_cost,
        COALESCE(v_tx.created_at, NOW())
    ) RETURNING id INTO v_new_batch_id;

    FOREACH v_abs_item IN ARRAY v_abs_records
    LOOP
        INSERT INTO public.purchase_deficit_absorptions (
            source_batch_id, deficit_batch_id, deficit_transaction_item_id,
            absorbed_qty, fallback_unit_cost, replenishment_unit_cost, variance_tx_id
        ) VALUES (
            v_new_batch_id,
            (v_abs_item->>'deficit_batch_id')::UUID,
            NULLIF(v_abs_item->>'deficit_tx_item_id', '')::UUID,
            (v_abs_item->>'absorbed_qty')::NUMERIC,
            (v_abs_item->>'fallback_cost')::NUMERIC,
            v_real_cost,
            NULLIF(v_abs_item->>'variance_tx_id', '')::UUID
        );
    END LOOP;

    UPDATE public.products
    SET buying_price = CASE
        WHEN v_real_cost > 0 THEN ROUND(v_real_cost, 2)
        ELSE COALESCE(buying_price, 0)
    END
    WHERE id = NEW.product_id;

    RETURN NEW;
END;
$function$;

-- 4. Update process_stock_adjustment to also log purchase_deficit_absorptions & cogs_variance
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
SET search_path TO 'public', 'pg_temp'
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
    v_absorbed_total NUMERIC := 0;
    v_neg_batch RECORD;
    v_absorb_qty NUMERIC;
    v_var_amount NUMERIC(15,2);
    v_var_tx_id UUID;
    v_new_batch_id UUID;
    v_abs_records JSONB[] := '{}'::JSONB[];
    v_abs_item JSONB;
    v_qty_to_deduct NUMERIC;
    v_batch_record RECORD;
    v_consume_qty NUMERIC;
    v_consumed_cost NUMERIC;
    v_total_cogs NUMERIC := 0;
    v_actor UUID := COALESCE(p_driver_id, auth.uid());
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

        INSERT INTO public.transactions (
            category, party_type, total_amount, amount_paid,
            debt_before, debt_after, created_by, driver_id, payment_method, source, notes
        ) VALUES (
            'income', 'system', v_total_amount, 0,
            0, 0, v_actor, v_actor, 'none', 'inventory', 'Stock Add: ' || COALESCE(p_reason, '')
        ) RETURNING id INTO v_tx_id;

        INSERT INTO public.transaction_items (
            transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, total_price, discount_percent
        ) VALUES (
            v_tx_id, p_product_id, v_product_name, v_product_brand, v_product_ref,
            p_adjustment_qty, ROUND(v_clean_cost, 2), v_total_amount, 0
        ) RETURNING id INTO v_tx_item_id;

        v_remaining_to_stock := p_adjustment_qty;

        FOR v_neg_batch IN
            SELECT id, transaction_item_id, remaining_quantity, unit_cost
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

            v_var_tx_id := NULL;
            v_var_amount := ROUND((v_clean_cost - COALESCE(v_neg_batch.unit_cost, 0)) * v_absorb_qty, 2);
            IF ABS(v_var_amount) >= 0.01 THEN
                INSERT INTO public.transactions (
                    category, party_id, party_type, total_amount, amount_paid,
                    debt_before, debt_after, created_by, driver_id,
                    parent_transaction_id, payment_method, source, notes
                ) VALUES (
                    CASE WHEN v_var_amount > 0 THEN 'expense' ELSE 'income' END,
                    NULL,
                    'system',
                    ABS(v_var_amount),
                    0, 0, 0,
                    v_actor, v_actor,
                    v_tx_id,
                    'none',
                    'cogs_variance',
                    'Ajustement COGS FIFO (stock add): ' || v_product_name
                        || ' (' || v_absorb_qty || ' u, provisoire ' || ROUND(COALESCE(v_neg_batch.unit_cost, 0), 2)
                        || ' -> coût ' || ROUND(v_clean_cost, 2) || ' DA)'
                ) RETURNING id INTO v_var_tx_id;
            END IF;

            v_abs_records := array_append(v_abs_records, jsonb_build_object(
                'deficit_batch_id', v_neg_batch.id,
                'deficit_tx_item_id', v_neg_batch.transaction_item_id,
                'absorbed_qty', v_absorb_qty,
                'fallback_cost', COALESCE(v_neg_batch.unit_cost, 0),
                'variance_tx_id', v_var_tx_id
            ));

            v_remaining_to_stock := v_remaining_to_stock - v_absorb_qty;
            v_absorbed_total := v_absorbed_total + v_absorb_qty;
        END LOOP;

        INSERT INTO public.inventory_batches (
            product_id, transaction_item_id, original_quantity, remaining_quantity,
            absorbed_deficit_quantity, unit_cost, batch_timestamp
        ) VALUES (
            p_product_id, v_tx_item_id, p_adjustment_qty, v_remaining_to_stock,
            v_absorbed_total, v_clean_cost, NOW()
        ) RETURNING id INTO v_new_batch_id;

        FOREACH v_abs_item IN ARRAY v_abs_records
        LOOP
            INSERT INTO public.purchase_deficit_absorptions (
                source_batch_id, deficit_batch_id, deficit_transaction_item_id,
                absorbed_qty, fallback_unit_cost, replenishment_unit_cost, variance_tx_id
            ) VALUES (
                v_new_batch_id,
                (v_abs_item->>'deficit_batch_id')::UUID,
                NULLIF(v_abs_item->>'deficit_tx_item_id', '')::UUID,
                (v_abs_item->>'absorbed_qty')::NUMERIC,
                (v_abs_item->>'fallback_cost')::NUMERIC,
                v_clean_cost,
                NULLIF(v_abs_item->>'variance_tx_id', '')::UUID
            );
        END LOOP;

    ELSE
        v_qty_to_deduct := ABS(p_adjustment_qty);

        INSERT INTO public.transactions (
            category, party_type, total_amount, amount_paid,
            debt_before, debt_after, created_by, driver_id, payment_method, source, notes
        ) VALUES (
            'expense', 'system', 0, 0,
            0, 0, v_actor, v_actor, 'none', 'inventory', 'Stock Loss: ' || COALESCE(p_reason, '')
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

-- 5. Update fifo_trigger_sale_delete() & cancel_sale_transaction() to unwind absorbed deficit batches safely
CREATE OR REPLACE FUNCTION public.fifo_trigger_sale_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_consumption RECORD;
    v_abs RECORD;
    v_src_batch RECORD;
BEGIN
    IF OLD.product_id IS NOT NULL THEN
        PERFORM 1 FROM public.products WHERE id = OLD.product_id FOR UPDATE;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.return_deficit_absorptions rda
        JOIN public.inventory_batches db ON db.id = rda.deficit_batch_id
        WHERE db.transaction_item_id = OLD.id
    ) THEN
        RAISE EXCEPTION 'Impossible de supprimer cette ligne : son déficit FIFO a déjà été absorbé par un Avoir Client.';
    END IF;

    FOR v_abs IN
        SELECT *
        FROM public.purchase_deficit_absorptions
        WHERE deficit_transaction_item_id = OLD.id
        FOR UPDATE
    LOOP
        SELECT id, original_quantity, remaining_quantity
        INTO v_src_batch
        FROM public.inventory_batches
        WHERE id = v_abs.source_batch_id
        FOR UPDATE;

        IF NOT FOUND OR (v_src_batch.remaining_quantity + v_abs.absorbed_qty) > (v_src_batch.original_quantity + 0.001) THEN
            RAISE EXCEPTION 'Impossible d''annuler cette ligne de déficit car son lot de régularisation a été modifié ou supprimé.';
        END IF;

        UPDATE public.inventory_batches
        SET remaining_quantity = remaining_quantity + v_abs.absorbed_qty,
            absorbed_deficit_quantity = GREATEST(0, COALESCE(absorbed_deficit_quantity, 0) - v_abs.absorbed_qty)
        WHERE id = v_abs.source_batch_id;

        IF v_abs.variance_tx_id IS NOT NULL THEN
            UPDATE public.transactions
            SET is_cancelled = true,
                cancelled_at = NOW(),
                cancellation_reason = 'Suppression ligne vente déficit'
            WHERE id = v_abs.variance_tx_id AND COALESCE(is_cancelled, false) = false;
        END IF;

        DELETE FROM public.purchase_deficit_absorptions WHERE id = v_abs.id;
    END LOOP;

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

    DELETE FROM public.inventory_batches
    WHERE transaction_item_id = OLD.id
      AND original_quantity < 0;

    RETURN OLD;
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
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_transaction RECORD;
    v_item RECORD;
    v_abs RECORD;
    v_src_batch RECORD;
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

    -- Lock involved product rows in deterministic order before reading/restoring batches
    PERFORM 1
    FROM public.products p
    WHERE p.id IN (
        SELECT DISTINCT ti.product_id
        FROM public.transaction_items ti
        WHERE ti.transaction_id = p_transaction_id AND ti.product_id IS NOT NULL
    )
    ORDER BY p.id ASC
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

    IF EXISTS (
        SELECT 1
        FROM public.return_deficit_absorptions rda
        JOIN public.inventory_batches db ON db.id = rda.deficit_batch_id
        WHERE db.transaction_item_id IN (
            SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id
        )
    ) THEN
        RAISE EXCEPTION 'Impossible d''annuler cette vente : son déficit FIFO a déjà été absorbé par un Avoir Client. Annulez d''abord l''avoir associé.';
    END IF;

    SELECT COUNT(*) INTO v_batch_count
    FROM public.inventory_consumptions ic
    JOIN public.inventory_batches ib ON ic.batch_id = ib.id
    WHERE ic.transaction_item_id IN (SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id)
      AND (ib.remaining_quantity + ic.quantity_consumed) < ib.original_quantity;

    IF v_batch_count > 0 THEN
        RAISE EXCEPTION 'Impossible d''annuler cette vente car les produits proviennent de lots qui ont été altérés ou consommés par la suite. Veuillez utiliser un Avoir Client.';
    END IF;

    -- Restore any deficit units previously absorbed by purchases or stock additions
    FOR v_abs IN
        SELECT *
        FROM public.purchase_deficit_absorptions
        WHERE deficit_transaction_item_id IN (
            SELECT id FROM public.transaction_items WHERE transaction_id = p_transaction_id
        )
        FOR UPDATE
    LOOP
        SELECT id, original_quantity, remaining_quantity
        INTO v_src_batch
        FROM public.inventory_batches
        WHERE id = v_abs.source_batch_id
        FOR UPDATE;

        IF NOT FOUND OR (v_src_batch.remaining_quantity + v_abs.absorbed_qty) > (v_src_batch.original_quantity + 0.001) THEN
            RAISE EXCEPTION 'Impossible d''annuler cette vente : le lot d''achat ou d''ajustement ayant comblé le déficit a déjà été consommé ou supprimé.';
        END IF;

        UPDATE public.inventory_batches
        SET remaining_quantity = remaining_quantity + v_abs.absorbed_qty,
            absorbed_deficit_quantity = GREATEST(0, COALESCE(absorbed_deficit_quantity, 0) - v_abs.absorbed_qty)
        WHERE id = v_abs.source_batch_id;

        IF v_abs.variance_tx_id IS NOT NULL THEN
            UPDATE public.transactions
            SET is_cancelled = true,
                cancelled_at = NOW(),
                cancelled_by = p_user_id,
                cancellation_reason = 'Annulation vente déficit d''origine: ' || COALESCE(p_reason, '')
            WHERE id = v_abs.variance_tx_id
              AND COALESCE(is_cancelled, false) = false;
        END IF;

        DELETE FROM public.purchase_deficit_absorptions WHERE id = v_abs.id;
    END LOOP;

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

    -- Restore FIFO consumptions and delete residual negative deficit batches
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

-- 6. Deterministic product row lock inside process_return_transaction() too
CREATE OR REPLACE FUNCTION public.process_return_transaction(
    p_parent_transaction_id uuid,
    p_category text,
    p_party_id uuid,
    p_party_type text,
    p_driver_id uuid,
    p_register_id uuid,
    p_items jsonb,
    p_apply_to_debt boolean,
    p_pre_order_id uuid DEFAULT NULL::uuid,
    p_notes text DEFAULT NULL::text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_actor_id UUID;
    v_expected_role TEXT;
    v_expected_orig_category TEXT;
    v_avoir_type TEXT;
    v_avoir_prefix TEXT;

    v_return_tx_id UUID;
    v_return_item_id UUID;
    v_avoir_doc_id UUID;
    v_existing_po RECORD;

    v_total_return_amount DECIMAL(15, 2) := 0;
    v_total_purchase_fifo_cost DECIMAL(15, 2) := 0;
    v_variance NUMERIC(15,2) := 0;

    v_item JSONB;
    v_orig_item_id UUID;
    v_product_id UUID;
    v_orig_qty DECIMAL(15, 2);
    v_orig_returned_qty DECIMAL(15, 2);
    v_orig_unit_price DECIMAL(15, 2);
    v_orig_disc_pct DECIMAL(15, 2);
    v_orig_total_price DECIMAL(15, 2);
    v_orig_cogs DECIMAL(15, 2);
    v_sum_lines NUMERIC(15, 2);
    v_header_ratio NUMERIC;
    v_net_unit_price DECIMAL(15, 2);

    v_return_qty DECIMAL(15, 2);
    v_return_price DECIMAL(15, 2);
    v_item_total DECIMAL(15, 2);
    v_return_cogs DECIMAL(15, 2);
    v_batch_unit_cost NUMERIC;
    v_remaining_to_stock NUMERIC;
    v_absorbed_total NUMERIC := 0;
    v_new_batch_id UUID;

    v_neg_batch RECORD;
    v_absorb_qty NUMERIC;
    v_qty_to_deduct NUMERIC;
    v_batch_record RECORD;
    v_consume_qty NUMERIC;
    v_consumed_cost NUMERIC;

    v_party_rec RECORD;
    v_current_debt DECIMAL(15, 2) := 0;
    v_new_debt DECIMAL(15, 2) := 0;
    v_original_tx_id UUID;
    v_orig_tx RECORD;
    v_parent_rec RECORD;
    v_alloc_share RECORD;
    v_open_unpaid NUMERIC(15,2);
    v_alloc_amt NUMERIC(15,2);
    v_prev_skip TEXT;

    v_reg_rec RECORD;
    v_final_notes TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : rôle administrateur ou livreur requis.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        v_actor_id := p_driver_id;
    END IF;

    IF p_category NOT IN ('sale_return', 'purchase_return') THEN
        RAISE EXCEPTION 'Catégorie de retour invalide : %', p_category;
    END IF;

    v_expected_role := CASE WHEN p_category = 'sale_return' THEN 'customer' ELSE 'supplier' END;
    v_expected_orig_category := CASE WHEN p_category = 'sale_return' THEN 'sale' ELSE 'purchase' END;
    v_avoir_type := CASE WHEN p_category = 'sale_return' THEN 'avoir_client' ELSE 'avoir_fournisseur' END;
    v_avoir_prefix := CASE WHEN p_category = 'sale_return' THEN '#AVR-' ELSE '#AVF-' END;

    IF p_party_id IS NULL OR v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Tiers et opérateur requis.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'L''avoir doit contenir au moins un article à retourner.';
    END IF;

    SELECT id, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_party_rec
    FROM public.profiles
    WHERE id = p_party_id
    FOR UPDATE;

    IF NOT FOUND OR v_party_rec.role IS DISTINCT FROM v_expected_role THEN
        RAISE EXCEPTION 'Isolation métier violée : tiers introuvable ou rôle incohérent (% requis).', v_expected_role;
    END IF;
    v_current_debt := v_party_rec.total_debt;

    -- Lock hierarchy 2: products (deterministic UUID sort order) before transaction/batch locks
    PERFORM 1
    FROM public.products p
    WHERE p.id IN (
        SELECT DISTINCT ti.product_id
        FROM public.transaction_items ti
        WHERE ti.id IN (
            SELECT (el->>'id')::UUID
            FROM jsonb_array_elements(p_items) el
            WHERE NULLIF(el->>'id', '') IS NOT NULL
        )
        AND ti.product_id IS NOT NULL
    )
    ORDER BY p.id ASC
    FOR UPDATE;

    IF p_pre_order_id IS NOT NULL THEN
        SELECT * INTO v_existing_po
        FROM public.pre_orders
        WHERE id = p_pre_order_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Brouillon d''avoir introuvable.';
        END IF;
        IF v_existing_po.type IS DISTINCT FROM v_avoir_type THEN
            RAISE EXCEPTION 'Isolation métier : document de type "%" incompatible avec "%".', v_existing_po.type, p_category;
        END IF;
        IF v_existing_po.status = 'Validé' OR (v_existing_po.converted_transaction_id IS NOT NULL AND v_existing_po.status != 'Brouillon') THEN
            RAISE EXCEPTION 'Cet avoir a déjà été validé ou annulé.';
        END IF;
    END IF;

    IF NOT p_apply_to_debt THEN
        IF p_register_id IS NULL THEN
            RAISE EXCEPTION 'Une caisse ouverte est obligatoire pour un règlement en espèces.';
        END IF;
    END IF;

    v_final_notes := NULLIF(BTRIM(COALESCE(p_notes, v_existing_po.notes, '')), '');

    INSERT INTO public.transactions (
        category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, created_by, driver_id, parent_transaction_id,
        payment_method, cash_register_id, source, notes
    ) VALUES (
        p_category, p_party_id, v_expected_role, 0, 0,
        0, 0, v_actor_id, v_actor_id, p_parent_transaction_id,
        CASE WHEN p_apply_to_debt THEN 'debt' ELSE 'cash' END,
        CASE WHEN p_apply_to_debt THEN NULL ELSE p_register_id END,
        'return',
        v_final_notes
    ) RETURNING id INTO v_return_tx_id;

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_orig_item_id := (v_item->>'id')::UUID;
        v_return_qty := ROUND((v_item->>'return_qty')::DECIMAL, 2);
        v_return_price := ROUND((v_item->>'unit_price')::DECIMAL, 2);
        v_item_total := ROUND(v_return_qty * v_return_price, 2);

        IF v_return_qty <= 0 OR v_return_qty != TRUNC(v_return_qty) THEN
            RAISE EXCEPTION 'La quantité retournée (%) doit être un entier positif.', v_return_qty;
        END IF;
        IF v_return_price < 0 THEN
            RAISE EXCEPTION 'Le prix unitaire de retour ne peut pas être négatif.';
        END IF;

        SELECT ti.product_id, ti.quantity, COALESCE(ti.returned_quantity, 0) AS returned_quantity,
               ti.unit_price, COALESCE(ti.discount_percent, 0) AS discount_percent,
               ti.total_price, COALESCE(ti.fifo_actual_cogs, 0) AS fifo_actual_cogs,
               ti.transaction_id AS real_tx_id
        INTO v_product_id, v_orig_qty, v_orig_returned_qty, v_orig_unit_price, v_orig_disc_pct, v_orig_total_price, v_orig_cogs, v_original_tx_id
        FROM public.transaction_items ti
        WHERE ti.id = v_orig_item_id
        FOR UPDATE;

        IF v_orig_qty IS NULL THEN
            RAISE EXCEPTION 'Ligne de facture d''origine introuvable (%).', v_item->>'id';
        END IF;

        SELECT id, category, party_id, COALESCE(is_cancelled, false) AS is_cancelled, COALESCE(discount, 0) AS discount
        INTO v_orig_tx
        FROM public.transactions
        WHERE id = v_original_tx_id
        FOR UPDATE;

        IF NOT FOUND OR v_orig_tx.is_cancelled THEN
            RAISE EXCEPTION 'Impossible de créer un avoir sur une transaction annulée ou introuvable.';
        END IF;
        IF v_orig_tx.party_id IS DISTINCT FROM p_party_id OR v_orig_tx.category IS DISTINCT FROM v_expected_orig_category THEN
            RAISE EXCEPTION 'Isolation métier : la facture d''origine ne correspond pas au tiers ou au sens du retour.';
        END IF;

        IF (v_orig_returned_qty + v_return_qty) > v_orig_qty THEN
            RAISE EXCEPTION 'Quantité demandée supérieure au disponible retournable pour "%".', COALESCE(v_item->>'product_name', '');
        END IF;

        SELECT COALESCE(SUM(COALESCE(li.total_price, li.quantity * li.unit_price)), 0)
        INTO v_sum_lines
        FROM public.transaction_items li
        WHERE li.transaction_id = v_original_tx_id;

        v_header_ratio := CASE
            WHEN v_orig_tx.discount > 0 AND v_sum_lines > 0
                THEN GREATEST(0, LEAST(1, (v_sum_lines - v_orig_tx.discount) / v_sum_lines))
            ELSE 1
        END;

        IF COALESCE(v_orig_total_price, 0) > 0 AND v_orig_qty > 0 THEN
            v_net_unit_price := ROUND((v_orig_total_price / v_orig_qty) * v_header_ratio, 2);
        ELSE
            v_net_unit_price := ROUND(v_orig_unit_price * (1.0 - v_orig_disc_pct / 100.0) * v_header_ratio, 2);
        END IF;

        IF v_return_price > v_net_unit_price + 0.01 THEN
            RAISE EXCEPTION 'Prix de retour (% DA) supérieur au prix net unitaire facturé (% DA) pour "%".',
                v_return_price, v_net_unit_price, COALESCE(v_item->>'product_name', '');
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
            v_absorbed_total := 0;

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
                v_absorbed_total := v_absorbed_total + v_absorb_qty;
            END LOOP;

            INSERT INTO public.inventory_batches (
                product_id, transaction_item_id, original_quantity, remaining_quantity,
                absorbed_deficit_quantity, unit_cost, batch_timestamp
            ) VALUES (
                v_product_id, v_return_item_id, v_return_qty, v_remaining_to_stock,
                v_absorbed_total, v_batch_unit_cost, NOW()
            ) RETURNING id INTO v_new_batch_id;

            IF v_absorbed_total > 0 THEN
                INSERT INTO public.return_deficit_absorptions (return_batch_id, deficit_batch_id, absorbed_qty)
                VALUES (v_new_batch_id, NULL, v_absorbed_total);
            END IF;

        ELSIF p_category = 'purchase_return' THEN
            v_qty_to_deduct := v_return_qty;
            v_consumed_cost := 0;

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
                RAISE EXCEPTION 'Stock insuffisant dans les lots FIFO pour le retour fournisseur de "%" (manquant : %).',
                    COALESCE(v_item->>'product_name', ''), v_qty_to_deduct;
            END IF;

            UPDATE public.transaction_items
            SET fifo_actual_cogs = ROUND(v_consumed_cost, 2)
            WHERE id = v_return_item_id;

            v_total_purchase_fifo_cost := ROUND(v_total_purchase_fifo_cost + v_consumed_cost, 2);
        END IF;

        v_total_return_amount := ROUND(v_total_return_amount + v_item_total, 2);
    END LOOP;

    IF p_category = 'purchase_return' THEN
        v_variance := ROUND(v_total_purchase_fifo_cost - v_total_return_amount, 2);
        IF ABS(v_variance) >= 0.01 THEN
            INSERT INTO public.transactions (
                category, party_id, party_type, total_amount, amount_paid,
                debt_before, debt_after, created_by, driver_id, parent_transaction_id,
                payment_method, source, notes
            ) VALUES (
                CASE WHEN v_variance > 0 THEN 'expense' ELSE 'income' END,
                NULL,
                'system',
                ABS(v_variance),
                0, 0, 0,
                v_actor_id, v_actor_id, v_return_tx_id,
                'none', 'return_variance',
                'Écart coût FIFO / Avoir fournisseur ' || v_avoir_prefix || UPPER(LEFT(REPLACE(v_return_tx_id::text, '-', ''), 8))
            );
        END IF;
    END IF;

    IF p_apply_to_debt THEN
        v_new_debt := ROUND(v_current_debt - v_total_return_amount, 2);

        v_prev_skip := current_setting('app.skip_debt_trigger', true);
        PERFORM set_config('app.skip_debt_trigger', 'true', true);

        FOR v_alloc_share IN
            SELECT original_transaction_id AS tx_id, ROUND(SUM(total_price), 2) AS share_amt
            FROM public.transaction_items
            WHERE transaction_id = v_return_tx_id
              AND original_transaction_id IS NOT NULL
            GROUP BY original_transaction_id
            ORDER BY original_transaction_id ASC
        LOOP
            SELECT id, total_amount, COALESCE(amount_paid, 0) AS amount_paid
            INTO v_parent_rec
            FROM public.transactions
            WHERE id = v_alloc_share.tx_id
            FOR UPDATE;

            IF FOUND THEN
                v_open_unpaid := ROUND(GREATEST(0, v_parent_rec.total_amount - v_parent_rec.amount_paid), 2);
                v_alloc_amt := ROUND(LEAST(v_alloc_share.share_amt, v_open_unpaid), 2);
                IF v_alloc_amt > 0 THEN
                    UPDATE public.transactions
                    SET amount_paid = ROUND(COALESCE(amount_paid, 0) + v_alloc_amt, 2)
                    WHERE id = v_parent_rec.id;

                    INSERT INTO public.transaction_logs (
                        transaction_id, user_id, action_type, old_status, new_status, reason, metadata
                    ) VALUES (
                        v_parent_rec.id,
                        v_actor_id,
                        'AVOIR_SETTLEMENT',
                        'UNPAID_OR_PARTIAL',
                        'CREDITED_BY_AVOIR',
                        'Imputation Avoir ' || v_avoir_prefix || UPPER(LEFT(REPLACE(v_return_tx_id::text, '-', ''), 8)),
                        jsonb_build_object('return_tx_id', v_return_tx_id, 'allocated_amount', v_alloc_amt)
                    );
                END IF;
            END IF;
        END LOOP;

        PERFORM set_config('app.skip_debt_trigger', COALESCE(NULLIF(v_prev_skip, ''), 'false'), true);

        UPDATE public.transactions
        SET total_amount = v_total_return_amount,
            debt_before = v_current_debt,
            debt_after = v_new_debt
        WHERE id = v_return_tx_id;
    ELSE
        SELECT id, is_closed, COALESCE(status, 'open') AS status,
               ROUND(COALESCE(current_balance, 0), 2) AS current_balance, driver_id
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

        IF p_category = 'sale_return' THEN
            IF v_reg_rec.current_balance < v_total_return_amount THEN
                RAISE EXCEPTION 'Fonds insuffisants dans la caisse sélectionnée (Solde actuel : % DA, Remboursement : % DA).',
                    v_reg_rec.current_balance, v_total_return_amount;
            END IF;

            INSERT INTO public.cash_transactions (
                register_id, transaction_id, title, amount, is_inflow, category, type
            ) VALUES (
                p_register_id, v_return_tx_id, 'Remboursement Avoir Client', v_total_return_amount, false, 'sale_return', 'sale_return'
            );
        ELSE
            INSERT INTO public.cash_transactions (
                register_id, transaction_id, title, amount, is_inflow, category, type
            ) VALUES (
                p_register_id, v_return_tx_id, 'Remboursement Avoir Fournisseur', v_total_return_amount, true, 'purchase_return', 'purchase_return'
            );
        END IF;

        UPDATE public.transactions
        SET total_amount = v_total_return_amount,
            amount_paid = v_total_return_amount,
            debt_before = 0,
            debt_after = 0
        WHERE id = v_return_tx_id;
    END IF;

    IF p_pre_order_id IS NOT NULL THEN
        UPDATE public.pre_orders
        SET status = 'Validé',
            converted_transaction_id = v_return_tx_id,
            total_amount = v_total_return_amount,
            settlement_mode = CASE WHEN p_apply_to_debt THEN 'debt' ELSE 'cash' END,
            cash_register_id = CASE WHEN p_apply_to_debt THEN NULL ELSE p_register_id END
        WHERE id = p_pre_order_id;
        v_avoir_doc_id := p_pre_order_id;
    ELSE
        v_avoir_doc_id := gen_random_uuid();
        INSERT INTO public.pre_orders (
            id, type, party_id, party_type, status, total_amount, discount,
            notes, converted_transaction_id, settlement_mode, cash_register_id,
            created_at, created_by
        ) VALUES (
            v_avoir_doc_id, v_avoir_type, p_party_id, v_expected_role, 'Validé',
            v_total_return_amount, 0, v_final_notes, v_return_tx_id,
            CASE WHEN p_apply_to_debt THEN 'debt' ELSE 'cash' END,
            CASE WHEN p_apply_to_debt THEN NULL ELSE p_register_id END,
            NOW(), v_actor_id
        );

        INSERT INTO public.pre_order_items (
            id, pre_order_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, discount_percent, total_price,
            original_transaction_id, original_transaction_item_id, original_transaction_number
        )
        SELECT
            gen_random_uuid(),
            v_avoir_doc_id,
            ti.product_id,
            ti.product_name,
            ti.product_brand,
            ti.product_reference,
            ti.quantity,
            ti.unit_price,
            0,
            ti.total_price,
            ti.original_transaction_id,
            ti.original_transaction_item_id,
            (CASE WHEN p_category = 'sale_return' THEN '#FAC-' ELSE '#ACH-' END)
                || UPPER(LEFT(REPLACE(ti.original_transaction_id::text, '-', ''), 8))
        FROM public.transaction_items ti
        WHERE ti.transaction_id = v_return_tx_id;
    END IF;

    INSERT INTO public.transaction_logs (
        transaction_id, pre_order_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_return_tx_id,
        v_avoir_doc_id,
        v_actor_id,
        'VALIDATE_AVOIR',
        COALESCE(v_existing_po.status, 'MOBILE_DIRECT'),
        'Validé',
        'Validation Avoir ' || v_avoir_prefix || UPPER(LEFT(REPLACE(v_avoir_doc_id::text, '-', ''), 8)),
        jsonb_build_object(
            'category', p_category,
            'total_amount', v_total_return_amount,
            'settlement_mode', CASE WHEN p_apply_to_debt THEN 'debt' ELSE 'cash' END,
            'register_id', CASE WHEN p_apply_to_debt THEN NULL ELSE p_register_id END
        )
    );

    RETURN v_return_tx_id;
END;
$function$;

-- 7. Update P&L RPCs (get_profit_and_loss & get_comprehensive_financial_report)
CREATE OR REPLACE FUNCTION public.get_profit_and_loss(p_start_date date, p_end_date date)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_sales_revenue NUMERIC(15,2) := 0;
    v_sales_returns NUMERIC(15,2) := 0;
    v_inventory_gains NUMERIC(15,2) := 0;
    v_other_income NUMERIC(15,2) := 0;
    v_fifo_cogs NUMERIC(15,2) := 0;
    v_fifo_returns_cogs NUMERIC(15,2) := 0;
    v_cogs_variance NUMERIC(15,2) := 0;
    v_inventory_losses NUMERIC(15,2) := 0;
    v_supplier_return_variances NUMERIC(15,2) := 0;
    v_customer_return_fees NUMERIC(15,2) := 0;
    v_operating_expenses NUMERIC(15,2) := 0;
    v_net_sales NUMERIC(15,2);
    v_total_revenue NUMERIC(15,2);
    v_net_cogs NUMERIC(15,2);
    v_total_expenses NUMERIC(15,2);
    v_gross_profit NUMERIC(15,2);
    v_net_profit NUMERIC(15,2);
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    SELECT
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN COALESCE(total_amount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale_return' THEN COALESCE(total_amount, 0) ELSE 0 END), 0), 2)
    INTO v_sales_revenue, v_sales_returns
    FROM public.transactions
    WHERE category IN ('sale', 'sale_return')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_inventory_gains
    FROM public.transactions
    WHERE category = 'income' AND source = 'inventory'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_other_income
    FROM public.transactions
    WHERE category = 'income' AND COALESCE(source, '') NOT IN ('inventory', 'return_variance', 'cogs_variance')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_customer_return_fees
    FROM public.transactions
    WHERE category = 'income' AND source = 'return_variance'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale' THEN COALESCE(ti.fifo_actual_cogs, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale_return' THEN COALESCE(ti.fifo_actual_cogs, 0) ELSE 0 END), 0), 2)
    INTO v_fifo_cogs, v_fifo_returns_cogs
    FROM public.transaction_items ti
    JOIN public.transactions t ON ti.transaction_id = t.id
    WHERE t.category IN ('sale', 'sale_return')
      AND COALESCE(t.is_cancelled, false) = false
      AND t.created_at >= v_utc_start AND t.created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(
        CASE WHEN category = 'expense' THEN COALESCE(total_amount, 0) ELSE -COALESCE(total_amount, 0) END
    ), 0), 2)
    INTO v_cogs_variance
    FROM public.transactions
    WHERE source = 'cogs_variance'
      AND category IN ('income', 'expense')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_inventory_losses
    FROM public.transactions
    WHERE category = 'expense' AND source = 'inventory'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_supplier_return_variances
    FROM public.transactions
    WHERE category = 'expense' AND source = 'return_variance'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(ct.amount), 0), 2)
    INTO v_operating_expenses
    FROM public.cash_transactions ct
    WHERE ct.type = 'expense'
      AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
      AND NOT EXISTS (
          SELECT 1 FROM public.cash_transactions rev
          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
      );

    v_net_sales := ROUND(v_sales_revenue - v_sales_returns, 2);
    v_total_revenue := ROUND(v_net_sales + v_customer_return_fees + v_inventory_gains + v_other_income, 2);
    v_net_cogs := ROUND(v_fifo_cogs - v_fifo_returns_cogs + v_cogs_variance, 2);
    v_total_expenses := ROUND(v_inventory_losses + v_supplier_return_variances + v_operating_expenses, 2);
    v_gross_profit := ROUND(v_net_sales - v_net_cogs, 2);
    v_net_profit := ROUND(v_total_revenue - v_net_cogs - v_total_expenses, 2);

    RETURN jsonb_build_object(
        'revenue', jsonb_build_object(
            'gross_sales', v_sales_revenue,
            'sales_returns', v_sales_returns,
            'net_sales', v_net_sales,
            'customer_return_fees', v_customer_return_fees,
            'inventory_gains', v_inventory_gains,
            'other_income', v_other_income,
            'total_revenue', v_total_revenue
        ),
        'cogs', jsonb_build_object(
            'gross_cogs', v_fifo_cogs,
            'returns_cogs', v_fifo_returns_cogs,
            'cogs_variance', v_cogs_variance,
            'net_cogs', v_net_cogs
        ),
        'expenses', jsonb_build_object(
            'inventory_losses', v_inventory_losses,
            'supplier_return_variances', v_supplier_return_variances,
            'operating_expenses', v_operating_expenses,
            'total_expenses', v_total_expenses
        ),
        'summary', jsonb_build_object(
            'gross_profit', v_gross_profit,
            'net_profit', v_net_profit
        )
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_comprehensive_financial_report(p_start_date date, p_end_date date)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_sales_revenue NUMERIC(15,2) := 0;
    v_sales_returns NUMERIC(15,2) := 0;
    v_inventory_gains NUMERIC(15,2) := 0;
    v_register_surpluses NUMERIC(15,2) := 0;
    v_other_income NUMERIC(15,2) := 0;
    v_fifo_cogs NUMERIC(15,2) := 0;
    v_fifo_returns_cogs NUMERIC(15,2) := 0;
    v_cogs_variance NUMERIC(15,2) := 0;
    v_inventory_losses NUMERIC(15,2) := 0;
    v_register_shortages NUMERIC(15,2) := 0;
    v_supplier_return_variances NUMERIC(15,2) := 0;
    v_customer_return_fees NUMERIC(15,2) := 0;
    v_operating_expenses NUMERIC(15,2) := 0;
    v_net_sales NUMERIC(15,2);
    v_total_revenue NUMERIC(15,2);
    v_net_cogs NUMERIC(15,2);
    v_total_expenses NUMERIC(15,2);
    v_gross_profit NUMERIC(15,2);
    v_net_profit NUMERIC(15,2);
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
    v_open_deficits_count INT := 0;
    v_open_deficit_units NUMERIC(15,2) := 0;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    SELECT
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN COALESCE(total_amount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale_return' THEN COALESCE(total_amount, 0) ELSE 0 END), 0), 2)
    INTO v_sales_revenue, v_sales_returns
    FROM public.transactions
    WHERE category IN ('sale', 'sale_return')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_inventory_gains
    FROM public.transactions
    WHERE category = 'income' AND source = 'inventory'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(ct.amount), 0), 2)
    INTO v_register_surpluses
    FROM public.cash_transactions ct
    WHERE ct.category = 'surplus' AND ct.title LIKE 'Ajustement:%'
      AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
      AND NOT EXISTS (
          SELECT 1 FROM public.cash_transactions rev
          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
      );

    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_other_income
    FROM public.transactions
    WHERE category = 'income' AND COALESCE(source, '') NOT IN ('inventory', 'return_variance', 'cogs_variance')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_customer_return_fees
    FROM public.transactions
    WHERE category = 'income' AND source = 'return_variance'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale' THEN COALESCE(ti.fifo_actual_cogs, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale_return' THEN COALESCE(ti.fifo_actual_cogs, 0) ELSE 0 END), 0), 2)
    INTO v_fifo_cogs, v_fifo_returns_cogs
    FROM public.transaction_items ti
    JOIN public.transactions t ON ti.transaction_id = t.id
    WHERE t.category IN ('sale', 'sale_return')
      AND COALESCE(t.is_cancelled, false) = false
      AND t.created_at >= v_utc_start AND t.created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(
        CASE WHEN category = 'expense' THEN COALESCE(total_amount, 0) ELSE -COALESCE(total_amount, 0) END
    ), 0), 2)
    INTO v_cogs_variance
    FROM public.transactions
    WHERE source = 'cogs_variance'
      AND category IN ('income', 'expense')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_inventory_losses
    FROM public.transactions
    WHERE category = 'expense' AND source = 'inventory'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(ct.amount), 0), 2)
    INTO v_register_shortages
    FROM public.cash_transactions ct
    WHERE ct.category = 'expense' AND ct.title LIKE 'Ajustement:%'
      AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
      AND NOT EXISTS (
          SELECT 1 FROM public.cash_transactions rev
          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
      );

    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_supplier_return_variances
    FROM public.transactions
    WHERE category = 'expense' AND source = 'return_variance'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    SELECT ROUND(COALESCE(SUM(ct.amount), 0), 2)
    INTO v_operating_expenses
    FROM public.cash_transactions ct
    WHERE ct.type = 'expense'
      AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
      AND NOT EXISTS (
          SELECT 1 FROM public.cash_transactions rev
          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
      );

    SELECT
        COUNT(DISTINCT product_id)::INT,
        ROUND(COALESCE(SUM(ABS(remaining_quantity)), 0), 2)
    INTO v_open_deficits_count, v_open_deficit_units
    FROM public.inventory_batches
    WHERE remaining_quantity < 0;

    v_net_sales := ROUND(v_sales_revenue - v_sales_returns, 2);
    v_total_revenue := ROUND(v_net_sales + v_customer_return_fees + v_inventory_gains + v_register_surpluses + v_other_income, 2);
    v_net_cogs := ROUND(v_fifo_cogs - v_fifo_returns_cogs + v_cogs_variance, 2);
    v_total_expenses := ROUND(v_inventory_losses + v_register_shortages + v_supplier_return_variances + v_operating_expenses, 2);
    v_gross_profit := ROUND(v_net_sales - v_net_cogs, 2);
    v_net_profit := ROUND(v_total_revenue - v_net_cogs - v_total_expenses, 2);

    RETURN jsonb_build_object(
        'revenue', jsonb_build_object(
            'gross_sales', v_sales_revenue,
            'sales_returns', v_sales_returns,
            'net_sales', v_net_sales,
            'customer_return_fees', v_customer_return_fees,
            'inventory_gains', v_inventory_gains,
            'register_surpluses', v_register_surpluses,
            'other_income', v_other_income,
            'total_revenue', v_total_revenue
        ),
        'cogs', jsonb_build_object(
            'gross_cogs', v_fifo_cogs,
            'returns_cogs', v_fifo_returns_cogs,
            'cogs_variance', v_cogs_variance,
            'net_cogs', v_net_cogs
        ),
        'expenses', jsonb_build_object(
            'inventory_losses', v_inventory_losses,
            'register_shortages', v_register_shortages,
            'supplier_return_variances', v_supplier_return_variances,
            'operating_expenses', v_operating_expenses,
            'total_expenses', v_total_expenses
        ),
        'summary', jsonb_build_object(
            'gross_profit', v_gross_profit,
            'net_profit', v_net_profit,
            'open_deficits_count', v_open_deficits_count,
            'open_deficit_units', v_open_deficit_units
        )
    );
END;
$function$;

-- 8. Update get_analytics_inventory to include cogs_variance deltas cleanly
CREATE OR REPLACE FUNCTION public.get_analytics_inventory(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_brand text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_result JSONB;
    v_interval TEXT;
    v_step INTERVAL;
    v_bucket_start DATE;
    v_bucket_end DATE;
    v_local_today DATE;
    v_current_stock NUMERIC(15,2) := 0;
BEGIN
    v_local_today := (CURRENT_TIMESTAMP AT TIME ZONE 'Africa/Algiers')::DATE;
    v_interval := CASE WHEN LOWER(COALESCE(p_interval, 'day')) IN ('day', 'week', 'month', 'year')
                       THEN LOWER(p_interval) ELSE 'day' END;
    v_step := ('1 ' || v_interval)::INTERVAL;
    v_bucket_start := date_trunc(v_interval, COALESCE(p_start_date, CURRENT_DATE)::timestamp)::DATE;
    v_bucket_end := date_trunc(v_interval, COALESCE(p_end_date, CURRENT_DATE)::timestamp)::DATE;

    SELECT ROUND(COALESCE(SUM(ib.remaining_quantity * ib.unit_cost), 0), 2)
    INTO v_current_stock
    FROM public.inventory_batches ib
    LEFT JOIN public.products p ON ib.product_id = p.id
    WHERE ib.remaining_quantity > 0
      AND (p_target_brand IS NULL OR p.brand = p_target_brand);

    WITH tx_totals AS (
        SELECT
            t_1.id AS tx_id,
            COALESCE(t_1.total_amount, 0) AS tx_total,
            NULLIF((SELECT SUM(ti_1.total_price) FROM public.transaction_items ti_1 WHERE ti_1.transaction_id = t_1.id), 0) AS items_sum
        FROM public.transactions t_1
        WHERE COALESCE(t_1.is_cancelled, false) = false
          AND (
              t_1.category IN ('sale', 'purchase', 'sale_return', 'purchase_return')
              OR (t_1.category IN ('income', 'expense') AND t_1.source = 'inventory')
          )
    ),
    item_deltas AS (
        SELECT
            (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
            SUM(
                CASE
                    WHEN t.category = 'purchase' THEN COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price, 0)
                    WHEN t.category = 'sale' THEN -COALESCE(ti.fifo_actual_cogs, 0)
                    WHEN t.category = 'sale_return' THEN COALESCE(ti.fifo_actual_cogs, 0)
                    WHEN t.category = 'purchase_return' THEN -COALESCE(ti.fifo_actual_cogs, 0)
                    WHEN t.category = 'income' AND t.source = 'inventory' THEN COALESCE(ti.total_price, 0)
                    WHEN t.category = 'expense' AND t.source = 'inventory' THEN -COALESCE(ti.fifo_actual_cogs, 0)
                    ELSE 0
                END
            ) AS daily_val
        FROM public.transactions t
        JOIN tx_totals tt ON tt.tx_id = t.id
        JOIN public.transaction_items ti ON ti.transaction_id = t.id
        LEFT JOIN public.products p ON ti.product_id = p.id
        WHERE (p_target_brand IS NULL OR p.brand = p_target_brand)
          AND (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE >= COALESCE(p_start_date, v_local_today)
        GROUP BY 1
    ),
    variance_deltas AS (
        SELECT
            (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
            SUM(CASE WHEN t.category = 'expense' THEN -COALESCE(t.total_amount, 0) ELSE COALESCE(t.total_amount, 0) END) AS daily_val
        FROM public.transactions t
        WHERE COALESCE(t.is_cancelled, false) = false
          AND t.source = 'cogs_variance'
          AND p_target_brand IS NULL
          AND (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE >= COALESCE(p_start_date, v_local_today)
        GROUP BY 1
    ),
    daily_deltas AS (
        SELECT d_date, SUM(daily_val) AS daily_val
        FROM (
            SELECT d_date, daily_val FROM item_deltas
            UNION ALL
            SELECT d_date, daily_val FROM variance_deltas
        ) u
        GROUP BY d_date
    ),
    buckets AS (
        SELECT
            gs::DATE AS bucket_date,
            LEAST(((gs::DATE + v_step) - INTERVAL '1 day')::DATE, GREATEST(COALESCE(p_end_date, v_local_today), v_local_today)) AS bucket_close_date
        FROM generate_series(v_bucket_start::timestamp, v_bucket_end::timestamp, v_step) AS gs
    ),
    bucket_series AS (
        SELECT
            b.bucket_date,
            ROUND(GREATEST(0, v_current_stock - COALESCE((
                SELECT SUM(d.daily_val)
                FROM daily_deltas d
                WHERE d.d_date > b.bucket_close_date
            ), 0)), 2) AS stock_value
        FROM buckets b
    )
    SELECT jsonb_build_object(
        'summary', jsonb_build_object(
            'current_stock_value', v_current_stock,
            'total_units', COALESCE((
                SELECT ROUND(SUM(ib.remaining_quantity), 2)
                FROM public.inventory_batches ib
                LEFT JOIN public.products p ON ib.product_id = p.id
                WHERE ib.remaining_quantity > 0
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
            ), 0),
            'active_batches', COALESCE((
                SELECT COUNT(*)
                FROM public.inventory_batches ib
                LEFT JOIN public.products p ON ib.product_id = p.id
                WHERE ib.remaining_quantity > 0
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
            ), 0),
            'low_stock_count', COALESCE((
                SELECT COUNT(*)
                FROM public.products p
                WHERE COALESCE(p.is_active, true) = true
                  AND COALESCE(p.stock_actuel, 0) <= COALESCE(p.stock_minimum, 0)
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
            ), 0)
        ),
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('date', bucket_date, 'stock_value', stock_value) ORDER BY bucket_date ASC)
            FROM bucket_series
        ), '[]'::jsonb),
        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'stock_value', stock_value))
            FROM (
                SELECT
                    COALESCE(NULLIF(p.brand, ''), 'Sans Marque') AS label,
                    ROUND(SUM(ib.remaining_quantity * ib.unit_cost), 2) AS stock_value
                FROM public.inventory_batches ib
                JOIN public.products p ON ib.product_id = p.id
                WHERE ib.remaining_quantity > 0
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
                GROUP BY 1
                HAVING SUM(ib.remaining_quantity * ib.unit_cost) > 0
                ORDER BY stock_value DESC LIMIT 10
            ) donut
        ), '[]'::jsonb),
        'top_products', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'qty', qty, 'stock_value', stock_value))
            FROM (
                SELECT
                    COALESCE(NULLIF(p.name, ''), 'Produit Inconnu') AS label,
                    ROUND(SUM(ib.remaining_quantity), 2) AS qty,
                    ROUND(SUM(ib.remaining_quantity * ib.unit_cost), 2) AS stock_value
                FROM public.inventory_batches ib
                JOIN public.products p ON ib.product_id = p.id
                WHERE ib.remaining_quantity > 0
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
                GROUP BY p.id, 1
                HAVING SUM(ib.remaining_quantity * ib.unit_cost) > 0
                ORDER BY stock_value DESC LIMIT 15
            ) tp
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

-- 9. Admin-only Pending Deficit / Uncosted Products RPC
CREATE OR REPLACE FUNCTION public.get_admin_deficit_products()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID := (SELECT auth.uid());
    v_is_admin BOOLEAN := false;
    v_items JSONB := '[]'::jsonb;
    v_total_products INT := 0;
    v_total_deficit_units NUMERIC(15,2) := 0;
    v_uncosted_count INT := 0;
BEGIN
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles p
            WHERE p.id = v_caller AND p.role = 'admin'
        ) INTO v_is_admin;

        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : rapport réservé aux administrateurs.';
        END IF;
    END IF;

    WITH agg AS (
        SELECT
            ib.product_id,
            p.name AS product_name,
            COALESCE(p.reference, '') AS product_reference,
            COALESCE(p.brand, '') AS product_brand,
            COALESCE(p.stock_actuel, 0) AS stock_actuel,
            ROUND(COALESCE(p.buying_price, 0), 2) AS buying_price,
            ROUND(SUM(ABS(ib.remaining_quantity)), 2) AS deficit_qty,
            ROUND(COALESCE(SUM(ABS(ib.remaining_quantity)) FILTER (WHERE COALESCE(ib.unit_cost, 0) <= 0), 0), 2) AS uncosted_qty,
            ROUND(AVG(COALESCE(ib.unit_cost, 0)), 2) AS provisional_unit_cost,
            MIN(ib.batch_timestamp) AS earliest_deficit_at,
            COUNT(*) AS deficit_batches_count,
            MAX(ti.transaction_id::text) AS latest_tx_id
        FROM public.inventory_batches ib
        JOIN public.products p ON p.id = ib.product_id
        LEFT JOIN public.transaction_items ti ON ti.id = ib.transaction_item_id
        WHERE ib.remaining_quantity < 0
        GROUP BY ib.product_id, p.name, p.reference, p.brand, p.stock_actuel, p.buying_price
    )
    SELECT
        COUNT(*)::INT,
        ROUND(COALESCE(SUM(deficit_qty), 0), 2),
        COUNT(*) FILTER (WHERE uncosted_qty > 0 OR buying_price <= 0)::INT,
        COALESCE(jsonb_agg(
            jsonb_build_object(
                'product_id', a.product_id,
                'product_name', a.product_name,
                'product_reference', a.product_reference,
                'product_brand', a.product_brand,
                'stock_actuel', a.stock_actuel,
                'buying_price', a.buying_price,
                'deficit_qty', a.deficit_qty,
                'uncosted_qty', a.uncosted_qty,
                'provisional_unit_cost', a.provisional_unit_cost,
                'has_zero_cost', (a.uncosted_qty > 0 OR a.buying_price <= 0),
                'earliest_deficit_at', a.earliest_deficit_at,
                'deficit_batches_count', a.deficit_batches_count,
                'latest_tx_id', a.latest_tx_id,
                'latest_sale_ref', CASE
                    WHEN a.latest_tx_id IS NOT NULL THEN '#FAC-' || UPPER(LEFT(REPLACE(a.latest_tx_id, '-', ''), 8))
                    ELSE '-'
                END
            )
            ORDER BY (a.uncosted_qty > 0) DESC, a.earliest_deficit_at ASC
        ), '[]'::jsonb)
    INTO v_total_products, v_total_deficit_units, v_uncosted_count, v_items
    FROM agg a;

    RETURN jsonb_build_object(
        'total_products_count', COALESCE(v_total_products, 0),
        'total_deficit_units', COALESCE(v_total_deficit_units, 0),
        'uncosted_count', COALESCE(v_uncosted_count, 0),
        'items', v_items
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_admin_deficit_products() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_admin_deficit_products() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_admin_deficit_products() TO service_role;

-- 10. Include deficit alert counters in get_dashboard_master_kpi alerts JSON
CREATE OR REPLACE FUNCTION public.get_dashboard_master_kpi(
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_local_today DATE := (CURRENT_TIMESTAMP AT TIME ZONE 'Africa/Algiers')::DATE;
    v_start_d DATE;
    v_end_d DATE;
    v_prev_start DATE;
    v_prev_end DATE;
    v_days INT;

    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
    v_prev_utc_start TIMESTAMPTZ;
    v_prev_utc_end TIMESTAMPTZ;

    v_sales JSONB;
    v_purchases JSONB;
    v_stock NUMERIC(15,2);
    v_customer_debts NUMERIC(15,2);
    v_supplier_debts NUMERIC(15,2);
    v_expenses NUMERIC(15,2);
    v_liquidity NUMERIC(15,2);
    v_profit_report JSONB;
    v_net_profit NUMERIC(15,2);
    v_fifo_profit_report JSONB;
    v_fifo_net_profit NUMERIC(15,2);

    v_prev_sales JSONB;
    v_prev_purchases JSONB;
    v_prev_expenses NUMERIC(15,2);
    v_prev_profit_report JSONB;
    v_prev_net_profit NUMERIC(15,2);

    v_open_driver_registers INT := 0;
    v_due_collection_reminders INT := 0;
    v_low_stock_products INT := 0;
    v_out_of_stock_products INT := 0;
    v_deficit_products_count INT := 0;
    v_deficit_uncosted_count INT := 0;
BEGIN
    v_start_d := COALESCE(p_start_date, date_trunc('month', v_local_today)::DATE);
    v_end_d := COALESCE(p_end_date, v_local_today);
    IF v_end_d < v_start_d THEN v_end_d := v_start_d; END IF;

    v_days := (v_end_d - v_start_d) + 1;
    v_prev_end := (v_start_d - INTERVAL '1 day')::DATE;
    v_prev_start := (v_prev_end - ((v_days - 1) || ' days')::INTERVAL)::DATE;

    v_utc_start := v_start_d::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (v_end_d + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_prev_utc_start := v_prev_start::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_prev_utc_end := (v_prev_end + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    v_sales := public.get_sales_analytics(v_start_d, v_end_d);
    v_purchases := public.get_purchases_analytics(v_start_d, v_end_d);
    v_stock := ROUND(COALESCE((public.get_current_inventory_value())::numeric, 0), 2);
    v_customer_debts := COALESCE(public.get_total_customer_debts(), 0);
    v_supplier_debts := COALESCE(public.get_total_supplier_debts(), 0);

    SELECT ROUND(COALESCE(SUM(ct.amount), 0), 2)
    INTO v_expenses
    FROM public.cash_transactions ct
    WHERE ct.type = 'expense'
      AND ct.timestamp >= v_utc_start
      AND ct.timestamp < v_utc_end
      AND NOT EXISTS (
          SELECT 1 FROM public.cash_transactions rev
          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
      );

    SELECT ROUND(COALESCE(SUM(opening_balance), 0) + COALESCE(SUM(tx_net), 0), 2)
    INTO v_liquidity
    FROM (
        SELECT
            cr.id,
            COALESCE(cr.opening_balance, 0) AS opening_balance,
            (
                SELECT SUM(CASE WHEN ct.is_inflow THEN ct.amount ELSE -ct.amount END)
                FROM public.cash_transactions ct
                WHERE ct.register_id = cr.id
            ) AS tx_net
        FROM public.cash_registers cr
        WHERE COALESCE(cr.is_closed, false) = false
    ) reg;
    v_liquidity := COALESCE(v_liquidity, 0);

    v_profit_report := public.get_comprehensive_financial_report(v_start_d, v_end_d);
    v_net_profit := ROUND(COALESCE((v_profit_report->'summary'->>'net_profit')::numeric, 0), 2);

    v_fifo_profit_report := public.get_profit_and_loss(v_start_d, v_end_d);
    v_fifo_net_profit := ROUND(COALESCE((v_fifo_profit_report->'summary'->>'net_profit')::numeric, 0), 2);

    v_prev_sales := public.get_sales_analytics(v_prev_start, v_prev_end);
    v_prev_purchases := public.get_purchases_analytics(v_prev_start, v_prev_end);
    v_prev_profit_report := public.get_comprehensive_financial_report(v_prev_start, v_prev_end);
    v_prev_net_profit := ROUND(COALESCE((v_prev_profit_report->'summary'->>'net_profit')::numeric, 0), 2);

    SELECT ROUND(COALESCE(SUM(ct.amount), 0), 2)
    INTO v_prev_expenses
    FROM public.cash_transactions ct
    WHERE ct.type = 'expense'
      AND ct.timestamp >= v_prev_utc_start
      AND ct.timestamp < v_prev_utc_end
      AND NOT EXISTS (
          SELECT 1 FROM public.cash_transactions rev
          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
      );

    SELECT COUNT(*)::INT
    INTO v_open_driver_registers
    FROM public.cash_registers
    WHERE COALESCE(type, 'driver') != 'admin'
      AND COALESCE(is_closed, false) = false;

    SELECT COUNT(*)::INT
    INTO v_due_collection_reminders
    FROM public.collection_reminders
    WHERE status = 'pending'
      AND due_date <= v_local_today;

    SELECT
        COUNT(*) FILTER (WHERE COALESCE(stock_actuel, 0) <= COALESCE(stock_minimum, 0))::INT,
        COUNT(*) FILTER (WHERE COALESCE(stock_actuel, 0) <= 0)::INT
    INTO v_low_stock_products, v_out_of_stock_products
    FROM public.products
    WHERE COALESCE(is_active, true) = true;

    SELECT
        COUNT(DISTINCT ib.product_id)::INT,
        COUNT(DISTINCT ib.product_id) FILTER (
            WHERE COALESCE(ib.unit_cost, 0) <= 0 OR COALESCE(p.buying_price, 0) <= 0
        )::INT
    INTO v_deficit_products_count, v_deficit_uncosted_count
    FROM public.inventory_batches ib
    LEFT JOIN public.products p ON p.id = ib.product_id
    WHERE ib.remaining_quantity < 0;

    RETURN jsonb_build_object(
        'sales', v_sales,
        'purchases', v_purchases,
        'stock_value', v_stock,
        'customer_debts', v_customer_debts,
        'supplier_debts', v_supplier_debts,
        'expenses', v_expenses,
        'liquidity', v_liquidity,
        'net_profit', v_net_profit,
        'fifo_net_profit', v_fifo_net_profit,
        'previous_period', jsonb_build_object(
            'start_date', v_prev_start,
            'end_date', v_prev_end,
            'revenue', ROUND(COALESCE((v_prev_sales->>'net')::numeric, 0), 2),
            'gross_margin', ROUND(COALESCE((v_prev_sales->>'marge_brute')::numeric, 0), 2),
            'net_profit', v_prev_net_profit,
            'purchases', ROUND(COALESCE((v_prev_purchases->>'net')::numeric, 0), 2),
            'expenses', v_prev_expenses
        ),
        'alerts', jsonb_build_object(
            'open_driver_registers', v_open_driver_registers,
            'due_collection_reminders', v_due_collection_reminders,
            'low_stock_products', v_low_stock_products,
            'out_of_stock_products', v_out_of_stock_products,
            'deficit_products_count', v_deficit_products_count,
            'deficit_uncosted_count', v_deficit_uncosted_count
        )
    );
END;
$function$;

NOTIFY pgrst, 'reload schema';
