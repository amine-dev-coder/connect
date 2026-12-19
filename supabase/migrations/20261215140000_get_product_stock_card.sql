-- ============================================================================
-- Product Movement & Stock Card / Traceability Ledger (Fiche de Stock)
-- Single-round-trip SKU movement ledger with exact chronological running
-- balance, FIFO batch layer breakdown, cost & margin per move, cancellation
-- safety, and pending order/pre-order reservations.
-- ============================================================================

CREATE INDEX IF NOT EXISTS idx_transaction_items_product_created
    ON public.transaction_items (product_id, created_at);

CREATE OR REPLACE FUNCTION public.get_product_stock_card(
    p_product_id uuid,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_movement_type text DEFAULT 'Tous'::text,
    p_search text DEFAULT NULL::text,
    p_include_cancelled boolean DEFAULT false,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 200
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_product RECORD;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_type TEXT;
    v_search TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;

    v_fifo_qty NUMERIC(15,2) := 0;
    v_fifo_value NUMERIC(15,2) := 0;
    v_fifo_avg_cost NUMERIC(15,2) := 0;
    v_deficit_qty NUMERIC(15,2) := 0;
    v_reserved_orders_qty NUMERIC(15,2) := 0;
    v_pending_preorders_qty NUMERIC(15,2) := 0;

    v_ledger_final_qty NUMERIC(15,2) := 0;
    v_untracked_base_qty NUMERIC(15,2) := 0;
    v_opening_qty NUMERIC(15,2) := 0;
    v_closing_qty NUMERIC(15,2) := 0;

    v_summary JSONB;
    v_total_count INT := 0;
    v_movements JSONB := '[]'::jsonb;
    v_fifo_batches JSONB := '[]'::jsonb;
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

    IF p_product_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant produit requis.';
    END IF;

    SELECT
        p.id,
        p.name,
        p.reference,
        p.barcode,
        p.brand,
        p.category_id,
        COALESCE(c.name, '-') AS category_name,
        COALESCE(p.pieces_per_carton, 1) AS pieces_per_carton,
        ROUND(COALESCE(p.buying_price, 0), 2) AS buying_price,
        ROUND(COALESCE(p.price_per_unit, 0), 2) AS price_per_unit,
        ROUND(COALESCE(p.price_per_carton, 0), 2) AS price_per_carton,
        COALESCE(p.stock_actuel, 0) AS stock_actuel,
        COALESCE(p.stock_minimum, 10) AS stock_minimum,
        COALESCE(p.is_active, true) AS is_active
    INTO v_product
    FROM public.products p
    LEFT JOIN public.categories c ON c.id = p.category_id
    WHERE p.id = p_product_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Produit introuvable (%).', p_product_id;
    END IF;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    v_type := COALESCE(NULLIF(BTRIM(COALESCE(p_movement_type, '')), ''), 'Tous');
    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 200), 1), 5000);
    v_offset := (v_page - 1) * v_page_size;

    -- 1. FIFO batch summary metrics
    SELECT
        ROUND(COALESCE(SUM(ib.remaining_quantity) FILTER (WHERE ib.remaining_quantity > 0), 0), 2),
        ROUND(COALESCE(SUM(ib.remaining_quantity * ib.unit_cost) FILTER (WHERE ib.remaining_quantity > 0), 0), 2),
        ROUND(COALESCE(SUM(ABS(ib.remaining_quantity)) FILTER (WHERE ib.remaining_quantity < 0), 0), 2)
    INTO v_fifo_qty, v_fifo_value, v_deficit_qty
    FROM public.inventory_batches ib
    WHERE ib.product_id = p_product_id;

    v_fifo_avg_cost := CASE
        WHEN v_fifo_qty > 0 THEN ROUND(v_fifo_value / v_fifo_qty, 2)
        ELSE v_product.buying_price
    END;

    -- 2. FIFO batch layer breakdown (active, deficit, depleted)
    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'batch_id', ib.id,
            'batch_timestamp', ib.batch_timestamp,
            'source_tx_id', t.id,
            'source_ref', CASE
                WHEN t.id IS NULL THEN '#LOT-' || UPPER(SUBSTRING(ib.id::text FROM 1 FOR 8))
                WHEN t.category = 'purchase' THEN '#ACH-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                WHEN t.category = 'sale_return' THEN '#AVR-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                WHEN t.category = 'sale' THEN '#FAC-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                WHEN t.source = 'inventory' THEN '#AJU-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                ELSE '#OP-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
            END,
            'source_type', CASE
                WHEN t.id IS NULL THEN 'Stock Initial / Lot Système'
                WHEN t.category = 'purchase' THEN 'Achat Fournisseur'
                WHEN t.category = 'sale_return' THEN 'Avoir Client'
                WHEN t.category = 'sale' THEN 'Déficit Vente'
                WHEN t.source = 'inventory' THEN 'Ajustement Stock'
                ELSE COALESCE(t.category, 'Autre')
            END,
            'party_name', COALESCE(
                NULLIF(BTRIM(p.name), ''),
                CASE WHEN t.source = 'inventory' THEN 'Système / Inventaire' ELSE '-' END
            ),
            'original_quantity', ROUND(COALESCE(ib.original_quantity, 0), 2),
            'remaining_quantity', ROUND(COALESCE(ib.remaining_quantity, 0), 2),
            'consumed_quantity', ROUND(GREATEST(0, COALESCE(ib.original_quantity, 0) - COALESCE(ib.remaining_quantity, 0)), 2),
            'unit_cost', ROUND(COALESCE(ib.unit_cost, 0), 2),
            'remaining_value', ROUND(COALESCE(ib.remaining_quantity, 0) * COALESCE(ib.unit_cost, 0), 2),
            'is_deficit', (COALESCE(ib.remaining_quantity, 0) < 0),
            'is_depleted', (COALESCE(ib.remaining_quantity, 0) = 0)
        )
        ORDER BY
            CASE WHEN ib.remaining_quantity < 0 THEN 0 WHEN ib.remaining_quantity > 0 THEN 1 ELSE 2 END ASC,
            ib.batch_timestamp ASC,
            ib.created_at ASC
    ), '[]'::jsonb)
    INTO v_fifo_batches
    FROM public.inventory_batches ib
    LEFT JOIN public.transaction_items ti ON ti.id = ib.transaction_item_id
    LEFT JOIN public.transactions t ON t.id = ti.transaction_id
    LEFT JOIN public.profiles p ON p.id = t.party_id
    WHERE ib.product_id = p_product_id;

    -- 3. Pending reservations (orders & unconverted confirmed pre_orders)
    SELECT ROUND(COALESCE(SUM(COALESCE((elem->>'quantity')::NUMERIC, 0)), 0), 2)
    INTO v_reserved_orders_qty
    FROM public.orders o,
         LATERAL jsonb_array_elements(
             CASE WHEN o.items IS NOT NULL AND jsonb_typeof(o.items) = 'array' THEN o.items ELSE '[]'::jsonb END
         ) elem
    WHERE o.status IN ('pending', 'confirmed', 'delivering')
      AND (elem->>'product_id') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
      AND (elem->>'product_id')::UUID = p_product_id;

    SELECT ROUND(COALESCE(SUM(COALESCE(poi.quantity, 0)), 0), 2)
    INTO v_pending_preorders_qty
    FROM public.pre_order_items poi
    JOIN public.pre_orders po ON po.id = poi.pre_order_id
    WHERE poi.product_id = p_product_id
      AND po.type IN ('bon_commande', 'devis')
      AND po.status IN ('Confirmé', 'Validé')
      AND po.converted_transaction_id IS NULL;

    -- 4. Full active ledger cumulative balance for reconciliation with products.stock_actuel
    SELECT ROUND(COALESCE(SUM(
        CASE
            WHEN COALESCE(t.is_cancelled, false) THEN 0::numeric
            WHEN t.category IN ('purchase', 'sale_return') OR (t.category = 'income' AND t.source = 'inventory')
                THEN COALESCE(ti.quantity, 0)::numeric
            WHEN t.category IN ('sale', 'purchase_return') OR (t.category = 'expense' AND t.source = 'inventory')
                THEN -COALESCE(ti.quantity, 0)::numeric
            ELSE 0::numeric
        END
    ), 0), 2)
    INTO v_ledger_final_qty
    FROM public.transaction_items ti
    JOIN public.transactions t ON t.id = ti.transaction_id
    WHERE ti.product_id = p_product_id
      AND (
          t.category IN ('purchase', 'sale', 'sale_return', 'purchase_return')
          OR (t.category IN ('income', 'expense') AND t.source = 'inventory')
      );

    v_untracked_base_qty := ROUND(v_product.stock_actuel::numeric - v_ledger_final_qty, 2);

    -- Period opening & closing physical quantities (before type/search filtering)
    IF v_utc_start IS NOT NULL THEN
        SELECT ROUND(v_untracked_base_qty + COALESCE(SUM(
            CASE
                WHEN COALESCE(t.is_cancelled, false) THEN 0::numeric
                WHEN t.category IN ('purchase', 'sale_return') OR (t.category = 'income' AND t.source = 'inventory')
                    THEN COALESCE(ti.quantity, 0)::numeric
                WHEN t.category IN ('sale', 'purchase_return') OR (t.category = 'expense' AND t.source = 'inventory')
                    THEN -COALESCE(ti.quantity, 0)::numeric
                ELSE 0::numeric
            END
        ), 0), 2)
        INTO v_opening_qty
        FROM public.transaction_items ti
        JOIN public.transactions t ON t.id = ti.transaction_id
        WHERE ti.product_id = p_product_id
          AND t.created_at < v_utc_start
          AND (
              t.category IN ('purchase', 'sale', 'sale_return', 'purchase_return')
              OR (t.category IN ('income', 'expense') AND t.source = 'inventory')
          );
    ELSE
        v_opening_qty := v_untracked_base_qty;
    END IF;

    IF v_utc_end IS NOT NULL THEN
        SELECT ROUND(v_untracked_base_qty + COALESCE(SUM(
            CASE
                WHEN COALESCE(t.is_cancelled, false) THEN 0::numeric
                WHEN t.category IN ('purchase', 'sale_return') OR (t.category = 'income' AND t.source = 'inventory')
                    THEN COALESCE(ti.quantity, 0)::numeric
                WHEN t.category IN ('sale', 'purchase_return') OR (t.category = 'expense' AND t.source = 'inventory')
                    THEN -COALESCE(ti.quantity, 0)::numeric
                ELSE 0::numeric
            END
        ), 0), 2)
        INTO v_closing_qty
        FROM public.transaction_items ti
        JOIN public.transactions t ON t.id = ti.transaction_id
        WHERE ti.product_id = p_product_id
          AND t.created_at < v_utc_end
          AND (
              t.category IN ('purchase', 'sale', 'sale_return', 'purchase_return')
              OR (t.category IN ('income', 'expense') AND t.source = 'inventory')
          );
    ELSE
        v_closing_qty := ROUND(v_product.stock_actuel::numeric, 2);
    END IF;

    -- 5. Full chronological movement ledger -> compute true running balance -> filter -> paginate
    WITH chronological AS (
        SELECT
            ti.id AS item_id,
            t.id AS tx_id,
            t.created_at,
            COALESCE(t.is_cancelled, false) AS is_cancelled,
            t.category,
            t.source,
            t.party_type,
            t.payment_method,
            t.notes,
            t.cancellation_reason,
            CASE
                WHEN t.category = 'sale' THEN '#FAC-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                WHEN t.category = 'purchase' THEN '#ACH-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                WHEN t.category IN ('sale_return', 'purchase_return') THEN '#AVR-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                WHEN t.category IN ('income', 'expense') AND t.source = 'inventory' THEN '#AJU-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                ELSE '#OP-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
            END AS doc_ref,
            CASE
                WHEN t.category = 'purchase' THEN 'Achat'
                WHEN t.category = 'sale' THEN 'Vente'
                WHEN t.category = 'sale_return' THEN 'Avoir Client'
                WHEN t.category = 'purchase_return' THEN 'Avoir Fournisseur'
                WHEN t.category = 'income' AND t.source = 'inventory' THEN 'Ajustement (+)'
                WHEN t.category = 'expense' AND t.source = 'inventory' THEN 'Ajustement (-)'
                ELSE COALESCE(t.category, 'Autre')
            END AS movement_type,
            CASE
                WHEN t.category IN ('purchase', 'sale_return') OR (t.category = 'income' AND t.source = 'inventory') THEN 'IN'
                ELSE 'OUT'
            END AS direction,
            ROUND(COALESCE(ti.quantity, 0)::numeric, 2) AS raw_qty,
            ROUND(
                CASE
                    WHEN t.category IN ('purchase', 'sale_return') OR (t.category = 'income' AND t.source = 'inventory')
                        THEN COALESCE(ti.quantity, 0)::numeric
                    ELSE -COALESCE(ti.quantity, 0)::numeric
                END
            , 2) AS signed_qty,
            ROUND(
                CASE
                    WHEN COALESCE(t.is_cancelled, false) THEN 0::numeric
                    WHEN t.category IN ('purchase', 'sale_return') OR (t.category = 'income' AND t.source = 'inventory')
                        THEN COALESCE(ti.quantity, 0)::numeric
                    ELSE -COALESCE(ti.quantity, 0)::numeric
                END
            , 2) AS active_delta_qty,
            CASE
                WHEN t.category IN ('income', 'expense') AND t.source = 'inventory' THEN 'Système / Inventaire'
                ELSE COALESCE(
                    NULLIF(BTRIM(party.name), ''),
                    CASE WHEN t.party_type = 'supplier' THEN 'Fournisseur' ELSE 'Client' END
                )
            END AS party_name,
            COALESCE(NULLIF(BTRIM(drv.name), ''), NULLIF(BTRIM(crt.name), ''), 'Système') AS operator_name,
            ROUND(COALESCE(ti.unit_price, 0), 2) AS unit_price,
            ROUND(COALESCE(ti.discount_percent, 0), 2) AS discount_percent,
            ROUND(COALESCE(ti.total_price, 0), 2) AS line_total,
            ROUND(
                CASE
                    WHEN t.category = 'purchase' THEN
                        COALESCE(NULLIF(ib_agg.batch_total_cost, 0), ti.total_price, 0)
                    WHEN t.category = 'income' AND t.source = 'inventory' THEN
                        COALESCE(NULLIF(ib_agg.batch_total_cost, 0), ti.total_price, 0)
                    WHEN t.category IN ('sale', 'purchase_return', 'expense') THEN
                        COALESCE(ti.fifo_actual_cogs, ic_agg.consumed_cost, ti.total_price, 0)
                    WHEN t.category = 'sale_return' THEN
                        COALESCE(ti.fifo_actual_cogs, ib_agg.batch_total_cost, 0)
                    ELSE 0
                END
            , 2) AS fifo_cost,
            ROUND(
                CASE
                    WHEN t.category = 'sale' THEN
                        COALESCE(ti.total_price, 0) - COALESCE(ti.fifo_actual_cogs, ic_agg.consumed_cost, 0)
                    WHEN t.category = 'sale_return' THEN
                        -(COALESCE(ti.total_price, 0) - COALESCE(ti.fifo_actual_cogs, ib_agg.batch_total_cost, 0))
                    ELSE NULL
                END
            , 2) AS margin_amount
        FROM public.transaction_items ti
        JOIN public.transactions t ON t.id = ti.transaction_id
        LEFT JOIN public.profiles party ON party.id = t.party_id
        LEFT JOIN public.profiles drv ON drv.id = t.driver_id
        LEFT JOIN public.profiles crt ON crt.id = t.created_by
        LEFT JOIN LATERAL (
            SELECT
                ROUND(COALESCE(SUM(ib.original_quantity * ib.unit_cost), 0), 2) AS batch_total_cost
            FROM public.inventory_batches ib
            WHERE ib.transaction_item_id = ti.id
        ) ib_agg ON true
        LEFT JOIN LATERAL (
            SELECT
                ROUND(COALESCE(SUM(ic.quantity_consumed * ic.unit_cost), 0), 2) AS consumed_cost
            FROM public.inventory_consumptions ic
            WHERE ic.transaction_item_id = ti.id
        ) ic_agg ON true
        WHERE ti.product_id = p_product_id
          AND (
              t.category IN ('purchase', 'sale', 'sale_return', 'purchase_return')
              OR (t.category IN ('income', 'expense') AND t.source = 'inventory')
          )
    ),
    with_running AS (
        SELECT
            c.*,
            ROUND(
                v_untracked_base_qty + SUM(c.active_delta_qty) OVER (
                    ORDER BY c.created_at ASC, c.tx_id ASC, c.item_id ASC
                    ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
                ),
                2
            ) AS running_balance
        FROM chronological c
    ),
    filtered AS (
        SELECT *
        FROM with_running w
        WHERE (v_utc_start IS NULL OR w.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR w.created_at < v_utc_end)
          AND (p_include_cancelled OR NOT w.is_cancelled)
          AND (
              v_type = 'Tous'
              OR (v_type = 'Achats' AND w.category = 'purchase')
              OR (v_type = 'Ventes' AND w.category = 'sale')
              OR (v_type = 'Avoirs' AND w.category IN ('sale_return', 'purchase_return'))
              OR (v_type = 'Avoirs Clients' AND w.category = 'sale_return')
              OR (v_type = 'Avoirs Fournisseurs' AND w.category = 'purchase_return')
              OR (v_type = 'Ajustements' AND w.source = 'inventory')
          )
          AND (
              v_search IS NULL
              OR COALESCE(w.doc_ref, '') ILIKE '%' || v_search || '%'
              OR COALESCE(w.party_name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(w.operator_name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(w.notes, '') ILIKE '%' || v_search || '%'
              OR COALESCE(w.movement_type, '') ILIKE '%' || v_search || '%'
          )
    ),
    paged AS (
        SELECT *
        FROM filtered
        ORDER BY created_at DESC, tx_id DESC, item_id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'opening_qty', v_opening_qty,
                'closing_qty', v_closing_qty,
                'untracked_initial_diff', v_untracked_base_qty,
                'total_in_qty', ROUND(COALESCE(SUM(CASE WHEN NOT is_cancelled AND direction = 'IN' THEN raw_qty ELSE 0 END), 0), 2),
                'in_ops_count', COUNT(*) FILTER (WHERE NOT is_cancelled AND direction = 'IN'),
                'total_out_qty', ROUND(COALESCE(SUM(CASE WHEN NOT is_cancelled AND direction = 'OUT' THEN raw_qty ELSE 0 END), 0), 2),
                'out_ops_count', COUNT(*) FILTER (WHERE NOT is_cancelled AND direction = 'OUT'),
                'net_variation_qty', ROUND(COALESCE(SUM(active_delta_qty), 0), 2),
                'cancelled_count', (
                    SELECT COUNT(*)
                    FROM with_running wr
                    WHERE (v_utc_start IS NULL OR wr.created_at >= v_utc_start)
                      AND (v_utc_end IS NULL OR wr.created_at < v_utc_end)
                      AND wr.is_cancelled
                ),
                'sales_revenue_total', ROUND(COALESCE(SUM(
                    CASE
                        WHEN NOT is_cancelled AND category = 'sale' THEN line_total
                        WHEN NOT is_cancelled AND category = 'sale_return' THEN -line_total
                        ELSE 0
                    END
                ), 0), 2),
                'sales_fifo_cost_total', ROUND(COALESCE(SUM(
                    CASE
                        WHEN NOT is_cancelled AND category = 'sale' THEN fifo_cost
                        WHEN NOT is_cancelled AND category = 'sale_return' THEN -fifo_cost
                        ELSE 0
                    END
                ), 0), 2),
                'sales_margin_total', ROUND(COALESCE(SUM(
                    CASE
                        WHEN NOT is_cancelled AND margin_amount IS NOT NULL THEN margin_amount
                        ELSE 0
                    END
                ), 0), 2),
                'fifo_qty', v_fifo_qty,
                'fifo_value', v_fifo_value,
                'fifo_avg_cost', v_fifo_avg_cost,
                'deficit_qty', v_deficit_qty,
                'reserved_orders_qty', v_reserved_orders_qty,
                'pending_preorders_qty', v_pending_preorders_qty,
                'total_reserved_qty', ROUND(v_reserved_orders_qty + v_pending_preorders_qty, 2)
            )
            FROM filtered
        ),
        (SELECT COUNT(*) FROM filtered),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'item_id', p.item_id,
                    'tx_id', p.tx_id,
                    'created_at', p.created_at,
                    'is_cancelled', p.is_cancelled,
                    'category', p.category,
                    'source', p.source,
                    'doc_ref', p.doc_ref,
                    'movement_type', p.movement_type,
                    'direction', p.direction,
                    'party_name', p.party_name,
                    'operator_name', p.operator_name,
                    'raw_qty', p.raw_qty,
                    'signed_qty', p.signed_qty,
                    'active_delta_qty', p.active_delta_qty,
                    'unit_price', p.unit_price,
                    'discount_percent', p.discount_percent,
                    'line_total', p.line_total,
                    'fifo_cost', p.fifo_cost,
                    'margin_amount', p.margin_amount,
                    'running_balance', p.running_balance,
                    'payment_method', p.payment_method,
                    'notes', p.notes,
                    'cancellation_reason', p.cancellation_reason
                )
                ORDER BY p.created_at DESC, p.tx_id DESC, p.item_id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_movements;

    RETURN jsonb_build_object(
        'product', jsonb_build_object(
            'id', v_product.id,
            'name', v_product.name,
            'reference', v_product.reference,
            'barcode', v_product.barcode,
            'brand', v_product.brand,
            'category_id', v_product.category_id,
            'category_name', v_product.category_name,
            'pieces_per_carton', v_product.pieces_per_carton,
            'buying_price', v_product.buying_price,
            'price_per_unit', v_product.price_per_unit,
            'price_per_carton', v_product.price_per_carton,
            'stock_actuel', v_product.stock_actuel,
            'stock_minimum', v_product.stock_minimum,
            'is_active', v_product.is_active
        ),
        'summary', v_summary,
        'total_count', v_total_count,
        'movements', v_movements,
        'fifo_batches', v_fifo_batches
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_product_stock_card(uuid, date, date, text, text, boolean, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_product_stock_card(uuid, date, date, text, text, boolean, integer, integer) TO service_role;
