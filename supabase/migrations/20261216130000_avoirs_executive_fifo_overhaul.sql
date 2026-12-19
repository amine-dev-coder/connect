-- ============================================================================
-- Executive Overhaul: Avoirs Clients (#AVR-) & Avoirs Fournisseurs (#AVF-)
-- 1. Strict Customer ('avoir_client') vs Supplier ('avoir_fournisseur') isolation.
-- 2. Exact FIFO & Deficit Absorption traceability + return_variance P&L balancing.
-- 3. Net effective unit price validation (line + header discount prorating).
-- 4. Parent invoice unpaid balance reduction on debt settlement (with safe cancel reversal).
-- 5. Cash register balance validation on cash refunds & admin register resolution.
-- 6. Automatic linked pre_orders ('Validé') header creation for Mobile returns.
-- 7. Single-round-trip RPCs: get_avoirs_workspace, save_avoir_draft_atomic,
--    get_party_returnable_history.
-- ============================================================================

-- 1. Schema & Constraint Hardening
ALTER TABLE public.pre_orders
    ADD COLUMN IF NOT EXISTS settlement_mode TEXT DEFAULT 'debt',
    ADD COLUMN IF NOT EXISTS cash_register_id UUID REFERENCES public.cash_registers(id) ON DELETE SET NULL;

ALTER TABLE public.pre_order_items
    ADD COLUMN IF NOT EXISTS original_transaction_id UUID REFERENCES public.transactions(id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS original_transaction_item_id UUID REFERENCES public.transaction_items(id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS original_transaction_number TEXT,
    ADD COLUMN IF NOT EXISTS original_transaction_date TIMESTAMPTZ;

ALTER TABLE public.inventory_batches
    ADD COLUMN IF NOT EXISTS absorbed_deficit_quantity DECIMAL(15,2) NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS public.return_deficit_absorptions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    return_batch_id UUID NOT NULL REFERENCES public.inventory_batches(id) ON DELETE CASCADE,
    deficit_batch_id UUID REFERENCES public.inventory_batches(id) ON DELETE SET NULL,
    absorbed_qty NUMERIC(15,2) NOT NULL CHECK (absorbed_qty > 0),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_return_deficit_absorptions_ret_batch
    ON public.return_deficit_absorptions (return_batch_id);

-- Ensure pre_orders CHECK constraints cover devis, bon_commande, avoir_client, avoir_fournisseur & Validé status
DO $$
DECLARE
    v_con RECORD;
BEGIN
    FOR v_con IN
        SELECT conname, pg_get_constraintdef(oid) AS def
        FROM pg_constraint
        WHERE conrelid = 'public.pre_orders'::regclass AND contype = 'c'
    LOOP
        IF v_con.conname IN ('pre_orders_type_check', 'pre_orders_status_check')
           OR v_con.def LIKE '%devis%'
           OR v_con.def LIKE '%Brouillon%' THEN
            EXECUTE format('ALTER TABLE public.pre_orders DROP CONSTRAINT IF EXISTS %I;', v_con.conname);
        END IF;
    END LOOP;
END $$;

ALTER TABLE public.pre_orders
    DROP CONSTRAINT IF EXISTS pre_orders_type_check,
    DROP CONSTRAINT IF EXISTS pre_orders_status_check,
    ADD CONSTRAINT pre_orders_type_check
        CHECK (type IN ('devis', 'bon_commande', 'avoir_client', 'avoir_fournisseur')),
    ADD CONSTRAINT pre_orders_status_check
        CHECK (status IN ('Brouillon', 'Envoyé', 'Confirmé', 'Refusé', 'Annulé', 'Converti', 'Validé'));

-- ============================================================================
-- 2. Returnable Invoices & Items Query (Cancelled Excluded, Net Discounted Price)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.get_party_returnable_history(
    p_party_id uuid,
    p_category text,
    p_search text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT;
    v_expected_role TEXT;
    v_tx_prefix TEXT;
    v_search TEXT;
    v_invoices JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
    END IF;

    IF p_category NOT IN ('sale', 'purchase') THEN
        RAISE EXCEPTION 'Catégorie invalide (%) : attendu sale ou purchase.', p_category;
    END IF;

    v_expected_role := CASE WHEN p_category = 'sale' THEN 'customer' ELSE 'supplier' END;
    v_tx_prefix := CASE WHEN p_category = 'sale' THEN '#FAC-' ELSE '#ACH-' END;
    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');

    SELECT COALESCE(jsonb_agg(inv_obj ORDER BY inv_created_at DESC), '[]'::jsonb)
    INTO v_invoices
    FROM (
        SELECT
            t.created_at AS inv_created_at,
            jsonb_build_object(
                'id', t.id,
                'doc_ref', v_tx_prefix || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8)),
                'created_at', t.created_at,
                'total_amount', ROUND(COALESCE(t.total_amount, 0), 2),
                'discount', ROUND(COALESCE(t.discount, 0), 2),
                'amount_paid', ROUND(COALESCE(t.amount_paid, 0), 2),
                'remaining_balance', ROUND(GREATEST(0, COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0)), 2),
                'items', COALESCE((
                    SELECT jsonb_agg(
                        jsonb_build_object(
                            'id', ti.id,
                            'transaction_id', ti.transaction_id,
                            'doc_ref', v_tx_prefix || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8)),
                            'transaction_date', t.created_at,
                            'product_id', ti.product_id,
                            'product_name', ti.product_name,
                            'product_brand', ti.product_brand,
                            'product_reference', ti.product_reference,
                            'quantity', ROUND(COALESCE(ti.quantity, 0), 2),
                            'returned_quantity', ROUND(COALESCE(ti.returned_quantity, 0), 2),
                            'available_qty', ROUND(GREATEST(0, COALESCE(ti.quantity, 0) - COALESCE(ti.returned_quantity, 0)), 2),
                            'gross_unit_price', ROUND(COALESCE(ti.unit_price, 0), 2),
                            'discount_percent', ROUND(COALESCE(ti.discount_percent, 0), 2),
                            'net_unit_price', ROUND(
                                CASE
                                    WHEN COALESCE(ti.quantity, 0) <= 0 THEN 0
                                    ELSE (
                                        CASE
                                            WHEN COALESCE(ti.total_price, 0) > 0 THEN ti.total_price / ti.quantity
                                            ELSE ti.unit_price * (1.0 - COALESCE(ti.discount_percent, 0) / 100.0)
                                        END
                                    ) * CASE
                                        WHEN COALESCE(t.discount, 0) > 0 AND COALESCE(lines_agg.sum_lines, 0) > 0
                                            THEN GREATEST(0, LEAST(1, (lines_agg.sum_lines - t.discount) / lines_agg.sum_lines))
                                        ELSE 1
                                    END
                                END,
                                2
                            )
                        )
                        ORDER BY ti.id ASC
                    )
                    FROM public.transaction_items ti
                    WHERE ti.transaction_id = t.id
                      AND (COALESCE(ti.quantity, 0) - COALESCE(ti.returned_quantity, 0)) > 0
                      AND (
                          v_search IS NULL
                          OR (v_tx_prefix || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
                          OR COALESCE(ti.product_name, '') ILIKE '%' || v_search || '%'
                          OR COALESCE(ti.product_reference, '') ILIKE '%' || v_search || '%'
                          OR COALESCE(ti.product_brand, '') ILIKE '%' || v_search || '%'
                          OR ti.product_id::text = v_search
                      )
                ), '[]'::jsonb)
            ) AS inv_obj
        FROM public.transactions t
        JOIN public.profiles p ON p.id = t.party_id AND p.role = v_expected_role
        LEFT JOIN LATERAL (
            SELECT COALESCE(SUM(COALESCE(li.total_price, li.quantity * li.unit_price)), 0) AS sum_lines
            FROM public.transaction_items li
            WHERE li.transaction_id = t.id
        ) lines_agg ON true
        WHERE t.party_id = p_party_id
          AND t.category = p_category
          AND COALESCE(t.is_cancelled, false) = false
          AND EXISTS (
              SELECT 1
              FROM public.transaction_items chk
              WHERE chk.transaction_id = t.id
                AND (COALESCE(chk.quantity, 0) - COALESCE(chk.returned_quantity, 0)) > 0
                AND (
                    v_search IS NULL
                    OR (v_tx_prefix || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
                    OR COALESCE(chk.product_name, '') ILIKE '%' || v_search || '%'
                    OR COALESCE(chk.product_reference, '') ILIKE '%' || v_search || '%'
                    OR COALESCE(chk.product_brand, '') ILIKE '%' || v_search || '%'
                    OR chk.product_id::text = v_search
                )
          )
    ) sub;

    RETURN jsonb_build_object('invoices', v_invoices);
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_party_returnable_history(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_party_returnable_history(uuid, text, text) TO service_role;

-- ============================================================================
-- 3. Single-Round-Trip Avoirs Workspace RPC (#AVR- / #AVF-)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.get_avoirs_workspace(
    p_type text,
    p_status text DEFAULT 'Tous'::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date,
    p_search text DEFAULT NULL::text,
    p_party_id uuid DEFAULT NULL::uuid,
    p_page integer DEFAULT 1,
    p_page_size integer DEFAULT 50
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_type TEXT;
    v_expected_role TEXT;
    v_prefix TEXT;
    v_tx_prefix TEXT;
    v_utc_start TIMESTAMPTZ := NULL;
    v_utc_end TIMESTAMPTZ := NULL;
    v_status TEXT;
    v_search TEXT;
    v_page INT;
    v_page_size INT;
    v_offset INT;

    v_summary JSONB;
    v_total_count INT := 0;
    v_tab_total_amount NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_parties JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;
        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : droits administrateur requis.';
        END IF;
    END IF;

    v_type := LOWER(COALESCE(BTRIM(p_type), 'avoir_client'));
    IF v_type NOT IN ('avoir_client', 'avoir_fournisseur') THEN
        RAISE EXCEPTION 'Type d''avoir invalide : %. Attendu avoir_client ou avoir_fournisseur.', v_type;
    END IF;

    v_expected_role := CASE WHEN v_type = 'avoir_client' THEN 'customer' ELSE 'supplier' END;
    v_prefix := CASE WHEN v_type = 'avoir_client' THEN '#AVR-' ELSE '#AVF-' END;
    v_tx_prefix := CASE WHEN v_type = 'avoir_client' THEN '#FAC-' ELSE '#ACH-' END;

    IF p_start_date IS NOT NULL THEN
        v_utc_start := p_start_date::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;
    IF p_end_date IS NOT NULL THEN
        v_utc_end := (p_end_date + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    END IF;

    v_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Tous');
    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 50), 1), 5000);
    v_offset := (v_page - 1) * v_page_size;

    WITH base_filtered AS (
        SELECT
            po.id,
            po.type,
            po.party_id,
            po.party_type,
            po.status,
            ROUND(COALESCE(po.total_amount, 0), 2) AS total_amount,
            ROUND(COALESCE(po.discount, 0), 2) AS discount,
            po.notes,
            po.converted_transaction_id,
            po.created_at,
            po.created_by,
            COALESCE(
                NULLIF(po.settlement_mode, ''),
                CASE WHEN tx.payment_method = 'cash' THEN 'cash' ELSE 'debt' END,
                'debt'
            ) AS settlement_mode,
            COALESCE(po.cash_register_id, tx.cash_register_id) AS cash_register_id,
            v_prefix || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8)) AS doc_ref,
            COALESCE(p.name, 'Inconnu') AS party_name,
            COALESCE(p.phone, '') AS party_phone,
            COALESCE(w.wilaya_name_latin, '') AS party_wilaya,
            ROUND(COALESCE(p.total_debt, 0), 2) AS party_debt,
            COALESCE(cb.name, 'Système') AS created_by_name,
            CASE
                WHEN po.status = 'Brouillon' AND po.converted_transaction_id IS NOT NULL
                    THEN v_tx_prefix || UPPER(LEFT(REPLACE(po.converted_transaction_id::text, '-', ''), 8))
                WHEN tx.parent_transaction_id IS NOT NULL
                    THEN v_tx_prefix || UPPER(LEFT(REPLACE(tx.parent_transaction_id::text, '-', ''), 8))
                WHEN EXISTS (
                    SELECT 1 FROM public.pre_order_items oi
                    WHERE oi.pre_order_id = po.id AND oi.original_transaction_id IS NOT NULL
                ) THEN 'Multiples (' || (
                    SELECT COUNT(DISTINCT oi.original_transaction_id)::text
                    FROM public.pre_order_items oi
                    WHERE oi.pre_order_id = po.id AND oi.original_transaction_id IS NOT NULL
                ) || ')'
                ELSE 'Multiples'
            END AS origin_doc_ref,
            CASE
                WHEN po.status IN ('Validé', 'Annulé') AND po.converted_transaction_id IS NOT NULL
                    THEN v_prefix || UPPER(LEFT(REPLACE(po.converted_transaction_id::text, '-', ''), 8))
                ELSE NULL
            END AS converted_doc_ref,
            COALESCE((
                SELECT COUNT(*)::INT FROM public.pre_order_items cnt_i WHERE cnt_i.pre_order_id = po.id
            ), 0) AS items_count
        FROM public.pre_orders po
        JOIN public.profiles p ON p.id = po.party_id AND p.role = v_expected_role
        LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
        LEFT JOIN public.profiles cb ON cb.id = po.created_by
        LEFT JOIN public.transactions tx ON tx.id = po.converted_transaction_id
        WHERE po.type = v_type
          AND po.party_type = v_expected_role
          AND (v_utc_start IS NULL OR po.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR po.created_at < v_utc_end)
          AND (p_party_id IS NULL OR po.party_id = p_party_id)
          AND (
              v_search IS NULL
              OR po.id::text ILIKE '%' || v_search || '%'
              OR (v_prefix || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR COALESCE(po.converted_transaction_id::text, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(po.notes, '') ILIKE '%' || v_search || '%'
              OR EXISTS (
                  SELECT 1 FROM public.pre_order_items si
                  WHERE si.pre_order_id = po.id
                    AND (
                        COALESCE(si.product_name, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(si.product_reference, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(si.original_transaction_number, '') ILIKE '%' || v_search || '%'
                    )
              )
          )
    ),
    status_filtered AS (
        SELECT *
        FROM base_filtered bf
        WHERE v_status = 'Tous' OR bf.status = v_status
    ),
    paged AS (
        SELECT *
        FROM status_filtered
        ORDER BY created_at DESC, id DESC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'total_count', COUNT(*),
                'draft_count', COUNT(*) FILTER (WHERE status = 'Brouillon'),
                'draft_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Brouillon'), 0), 2),
                'validated_count', COUNT(*) FILTER (WHERE status = 'Validé'),
                'validated_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Validé'), 0), 2),
                'debt_settled_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Validé' AND settlement_mode = 'debt'), 0), 2),
                'cash_settled_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Validé' AND settlement_mode = 'cash'), 0), 2),
                'cancelled_count', COUNT(*) FILTER (WHERE status = 'Annulé')
            )
            FROM base_filtered
        ),
        (SELECT COUNT(*) FROM status_filtered),
        ROUND(COALESCE((SELECT SUM(total_amount) FROM status_filtered), 0), 2),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'type', p.type,
                    'party_id', p.party_id,
                    'party_type', p.party_type,
                    'status', p.status,
                    'total_amount', p.total_amount,
                    'discount', p.discount,
                    'notes', p.notes,
                    'converted_transaction_id', p.converted_transaction_id,
                    'created_at', p.created_at,
                    'created_by', p.created_by,
                    'settlement_mode', p.settlement_mode,
                    'cash_register_id', p.cash_register_id,
                    'doc_ref', p.doc_ref,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'party_wilaya', p.party_wilaya,
                    'party_debt', p.party_debt,
                    'created_by_name', p.created_by_name,
                    'origin_doc_ref', p.origin_doc_ref,
                    'converted_doc_ref', p.converted_doc_ref,
                    'items_count', p.items_count,
                    'items', COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'id', poi.id,
                                'pre_order_id', poi.pre_order_id,
                                'product_id', poi.product_id,
                                'product_name', poi.product_name,
                                'product_brand', poi.product_brand,
                                'product_reference', poi.product_reference,
                                'quantity', poi.quantity,
                                'unit_price', ROUND(COALESCE(poi.unit_price, 0), 2),
                                'discount_percent', ROUND(COALESCE(poi.discount_percent, 0), 2),
                                'total_price', ROUND(COALESCE(poi.total_price, 0), 2),
                                'original_transaction_id', poi.original_transaction_id,
                                'original_transaction_item_id', poi.original_transaction_item_id,
                                'original_transaction_number', poi.original_transaction_number,
                                'original_transaction_date', poi.original_transaction_date
                            )
                            ORDER BY poi.id ASC
                        )
                        FROM public.pre_order_items poi
                        WHERE poi.pre_order_id = p.id
                    ), '[]'::jsonb)
                )
                ORDER BY p.created_at DESC, p.id DESC
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_tab_total_amount, v_items;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', p.id,
            'name', COALESCE(p.name, p.email, 'Tiers'),
            'phone', p.phone,
            'email', p.email,
            'address', p.address,
            'wilaya_id', p.wilaya_id,
            'wilaya_name', COALESCE(w.wilaya_name_latin, ''),
            'total_debt', ROUND(COALESCE(p.total_debt, 0), 2),
            'role', p.role
        )
        ORDER BY LOWER(COALESCE(p.name, '')) ASC, p.created_at ASC
    ), '[]'::jsonb)
    INTO v_parties
    FROM public.profiles p
    LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
    WHERE p.role = v_expected_role;

    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'id', cr.id,
            'type', COALESCE(cr.type, 'driver'),
            'driver_id', cr.driver_id,
            'driver_name', COALESCE(NULLIF(BTRIM(prof.name), ''), 'Système'),
            'short_label', CASE
                WHEN COALESCE(cr.type, 'driver') = 'admin' THEN 'Caisse Admin'
                ELSE 'Caisse ' || COALESCE(NULLIF(BTRIM(prof.name), ''), 'Livreur')
            END,
            'current_balance', ROUND(COALESCE(cr.current_balance, 0), 2),
            'date', cr.date
        )
        ORDER BY (CASE WHEN cr.type = 'admin' THEN 0 ELSE 1 END) ASC, cr.date DESC, cr.created_at DESC
    ), '[]'::jsonb)
    INTO v_open_registers
    FROM public.cash_registers cr
    LEFT JOIN public.profiles prof ON prof.id = cr.driver_id
    WHERE COALESCE(cr.is_closed, false) = false
      AND COALESCE(cr.status, 'open') = 'open';

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'tab_total_amount', v_tab_total_amount,
        'items', v_items,
        'parties', v_parties,
        'open_registers', v_open_registers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_avoirs_workspace(text, text, date, date, text, uuid, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_avoirs_workspace(text, text, date, date, text, uuid, integer, integer) TO service_role;

-- ============================================================================
-- 4. Atomic Draft Save RPC for Avoirs (#AVR- / #AVF-)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.save_avoir_draft_atomic(
    p_avoir_id uuid DEFAULT NULL::uuid,
    p_type text DEFAULT 'avoir_client'::text,
    p_party_id uuid DEFAULT NULL::uuid,
    p_parent_tx_id uuid DEFAULT NULL::uuid,
    p_settlement_mode text DEFAULT 'debt'::text,
    p_cash_register_id uuid DEFAULT NULL::uuid,
    p_notes text DEFAULT NULL::text,
    p_avoir_date date DEFAULT NULL::date,
    p_items jsonb DEFAULT '[]'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_actor_id UUID;
    v_type TEXT;
    v_expected_role TEXT;
    v_prefix TEXT;
    v_party RECORD;
    v_existing RECORD;
    v_doc_id UUID;
    v_mode TEXT;
    v_notes TEXT;
    v_created_ts TIMESTAMPTZ;

    v_item JSONB;
    v_orig_item RECORD;
    v_orig_tx RECORD;
    v_sum_lines NUMERIC(15,2);
    v_header_ratio NUMERIC;
    v_max_net_unit NUMERIC(15,2);
    v_qty NUMERIC(15,2);
    v_unit_price NUMERIC(15,2);
    v_line_total NUMERIC(15,2);
    v_total_amount NUMERIC(15,2) := 0;
    v_orig_item_id UUID;
    v_orig_tx_id UUID;
    v_orig_ref TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    v_type := LOWER(COALESCE(BTRIM(p_type), 'avoir_client'));
    IF v_type NOT IN ('avoir_client', 'avoir_fournisseur') THEN
        RAISE EXCEPTION 'Type d''avoir invalide (%).', v_type;
    END IF;

    v_expected_role := CASE WHEN v_type = 'avoir_client' THEN 'customer' ELSE 'supplier' END;
    v_prefix := CASE WHEN v_type = 'avoir_client' THEN '#AVR-' ELSE '#AVF-' END;

    IF p_party_id IS NULL THEN
        RAISE EXCEPTION 'Veuillez sélectionner un tiers.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'L''avoir doit contenir au moins un article à retourner.';
    END IF;

    SELECT id, name, role INTO v_party
    FROM public.profiles WHERE id = p_party_id FOR UPDATE;
    IF NOT FOUND OR v_party.role IS DISTINCT FROM v_expected_role THEN
        RAISE EXCEPTION 'Isolation métier : tiers introuvable ou rôle incompatible (% requis).', v_expected_role;
    END IF;

    v_mode := CASE WHEN LOWER(COALESCE(p_settlement_mode, 'debt')) = 'cash' THEN 'cash' ELSE 'debt' END;
    v_notes := NULLIF(BTRIM(COALESCE(p_notes, '')), '');
    v_created_ts := CASE
        WHEN p_avoir_date IS NOT NULL AND p_avoir_date != (NOW() AT TIME ZONE 'Africa/Algiers')::DATE
            THEN (p_avoir_date::TIMESTAMP + TIME '12:00:00') AT TIME ZONE 'Africa/Algiers'
        ELSE NOW()
    END;

    -- Pre-validate lines against non-cancelled original items & net discounted unit price
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_qty := ROUND(COALESCE((v_item->>'quantity')::NUMERIC, 0), 2);
        IF v_qty <= 0 OR v_qty != TRUNC(v_qty) THEN
            RAISE EXCEPTION 'Chaque quantité à retourner doit être un entier positif.';
        END IF;

        v_unit_price := ROUND(COALESCE((v_item->>'unit_price')::NUMERIC, 0), 2);
        IF v_unit_price < 0 THEN
            RAISE EXCEPTION 'Le prix unitaire de retour ne peut pas être négatif.';
        END IF;

        IF NULLIF(v_item->>'original_transaction_item_id', '') IS NOT NULL THEN
            v_orig_item_id := (v_item->>'original_transaction_item_id')::UUID;
            SELECT ti.*, t.party_id AS tx_party_id, t.category AS tx_category,
                   t.is_cancelled AS tx_is_cancelled, t.discount AS tx_discount
            INTO v_orig_item
            FROM public.transaction_items ti
            JOIN public.transactions t ON t.id = ti.transaction_id
            WHERE ti.id = v_orig_item_id;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Ligne d''origine introuvable (%).', v_orig_item_id;
            END IF;
            IF COALESCE(v_orig_item.tx_is_cancelled, false) THEN
                RAISE EXCEPTION 'Impossible de créer un avoir sur une facture annulée.';
            END IF;
            IF v_orig_item.tx_party_id IS DISTINCT FROM p_party_id THEN
                RAISE EXCEPTION 'La facture d''origine n''appartient pas au tiers sélectionné.';
            END IF;
            IF (v_qty + COALESCE(v_orig_item.returned_quantity, 0)) > COALESCE(v_orig_item.quantity, 0) THEN
                RAISE EXCEPTION 'Quantité demandée (%) supérieure au solde retournable pour "%".', v_qty, v_orig_item.product_name;
            END IF;

            SELECT COALESCE(SUM(COALESCE(li.total_price, li.quantity * li.unit_price)), 0)
            INTO v_sum_lines
            FROM public.transaction_items li WHERE li.transaction_id = v_orig_item.transaction_id;

            v_header_ratio := CASE
                WHEN COALESCE(v_orig_item.tx_discount, 0) > 0 AND v_sum_lines > 0
                    THEN GREATEST(0, LEAST(1, (v_sum_lines - v_orig_item.tx_discount) / v_sum_lines))
                ELSE 1
            END;

            v_max_net_unit := ROUND(
                (
                    CASE
                        WHEN COALESCE(v_orig_item.total_price, 0) > 0 AND v_orig_item.quantity > 0
                            THEN v_orig_item.total_price / v_orig_item.quantity
                        ELSE v_orig_item.unit_price * (1.0 - COALESCE(v_orig_item.discount_percent, 0) / 100.0)
                    END
                ) * v_header_ratio,
                2
            );

            IF v_unit_price > v_max_net_unit + 0.01 THEN
                RAISE EXCEPTION 'Le prix de retour (% DA) dépasse le prix net unitaire facturé (% DA) pour "%".',
                    v_unit_price, v_max_net_unit, v_orig_item.product_name;
            END IF;
        END IF;

        v_line_total := ROUND(v_qty * v_unit_price, 2);
        v_total_amount := ROUND(v_total_amount + v_line_total, 2);
    END LOOP;

    IF p_avoir_id IS NOT NULL THEN
        SELECT * INTO v_existing FROM public.pre_orders WHERE id = p_avoir_id FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Brouillon d''avoir introuvable.';
        END IF;
        IF v_existing.type IS DISTINCT FROM v_type THEN
            RAISE EXCEPTION 'Isolation métier : impossible de modifier ce type de document ici.';
        END IF;
        IF v_existing.status IS DISTINCT FROM 'Brouillon' THEN
            RAISE EXCEPTION 'Seul un avoir au statut Brouillon peut être modifié.';
        END IF;

        UPDATE public.pre_orders
        SET party_id = p_party_id,
            party_type = v_expected_role,
            total_amount = v_total_amount,
            converted_transaction_id = p_parent_tx_id,
            settlement_mode = v_mode,
            cash_register_id = CASE WHEN v_mode = 'cash' THEN p_cash_register_id ELSE NULL END,
            notes = v_notes
        WHERE id = p_avoir_id;

        DELETE FROM public.pre_order_items WHERE pre_order_id = p_avoir_id;
        v_doc_id := p_avoir_id;
    ELSE
        v_doc_id := gen_random_uuid();
        INSERT INTO public.pre_orders (
            id, type, party_id, party_type, status, total_amount, discount,
            notes, converted_transaction_id, settlement_mode, cash_register_id,
            created_at, created_by
        ) VALUES (
            v_doc_id, v_type, p_party_id, v_expected_role, 'Brouillon', v_total_amount, 0,
            v_notes, p_parent_tx_id, v_mode, CASE WHEN v_mode = 'cash' THEN p_cash_register_id ELSE NULL END,
            v_created_ts, v_actor_id
        );
    END IF;

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_orig_item_id := NULLIF(v_item->>'original_transaction_item_id', '')::UUID;
        v_orig_tx_id := NULLIF(v_item->>'original_transaction_id', '')::UUID;
        v_qty := ROUND((v_item->>'quantity')::NUMERIC, 2);
        v_unit_price := ROUND((v_item->>'unit_price')::NUMERIC, 2);
        v_line_total := ROUND(v_qty * v_unit_price, 2);

        IF v_orig_item_id IS NOT NULL THEN
            SELECT ti.*, t.created_at AS tx_created_at
            INTO v_orig_item
            FROM public.transaction_items ti
            JOIN public.transactions t ON t.id = ti.transaction_id
            WHERE ti.id = v_orig_item_id;

            v_orig_tx_id := v_orig_item.transaction_id;
            v_orig_ref := (CASE WHEN v_type = 'avoir_client' THEN '#FAC-' ELSE '#ACH-' END)
                          || UPPER(LEFT(REPLACE(v_orig_tx_id::text, '-', ''), 8));

            INSERT INTO public.pre_order_items (
                id, pre_order_id, product_id, product_name, product_brand, product_reference,
                quantity, unit_price, discount_percent, total_price,
                original_transaction_id, original_transaction_item_id,
                original_transaction_number, original_transaction_date
            ) VALUES (
                gen_random_uuid(), v_doc_id, v_orig_item.product_id, v_orig_item.product_name,
                v_orig_item.product_brand, v_orig_item.product_reference,
                v_qty, v_unit_price, 0, v_line_total,
                v_orig_tx_id, v_orig_item_id, v_orig_ref, v_orig_item.tx_created_at
            );
        ELSE
            INSERT INTO public.pre_order_items (
                id, pre_order_id, product_id, product_name, product_brand, product_reference,
                quantity, unit_price, discount_percent, total_price,
                original_transaction_id, original_transaction_number
            ) VALUES (
                gen_random_uuid(), v_doc_id, NULLIF(v_item->>'product_id', '')::UUID,
                COALESCE(v_item->>'product_name', 'Article'),
                v_item->>'product_brand', v_item->>'product_reference',
                v_qty, v_unit_price, 0, v_line_total,
                COALESCE(v_orig_tx_id, p_parent_tx_id),
                v_item->>'original_transaction_number'
            );
        END IF;
    END LOOP;

    RETURN jsonb_build_object(
        'success', true,
        'id', v_doc_id,
        'doc_ref', v_prefix || UPPER(LEFT(REPLACE(v_doc_id::text, '-', ''), 8)),
        'status', 'Brouillon',
        'total_amount', v_total_amount
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.save_avoir_draft_atomic(uuid, text, uuid, uuid, text, uuid, text, date, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.save_avoir_draft_atomic(uuid, text, uuid, uuid, text, uuid, text, date, jsonb) TO service_role;

-- ============================================================================
-- 5. Hardened Atomic Return Validation RPC (process_return_transaction)
--    Compatible with both 8-arg legacy Mobile calls and 10-arg Desktop calls!
-- ============================================================================
DROP FUNCTION IF EXISTS public.process_return_transaction(uuid, text, uuid, text, uuid, uuid, jsonb, boolean);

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

    -- Lock hierarchy 1: profiles (always validate strict party role isolation!)
    SELECT id, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_party_rec
    FROM public.profiles
    WHERE id = p_party_id
    FOR UPDATE;

    IF NOT FOUND OR v_party_rec.role IS DISTINCT FROM v_expected_role THEN
        RAISE EXCEPTION 'Isolation métier violée : tiers introuvable ou rôle incohérent (% requis).', v_expected_role;
    END IF;
    v_current_debt := v_party_rec.total_debt;

    -- Lock hierarchy 2: pre_orders (if validating an existing draft)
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

    -- Cash register validation BEFORE mutating stock/debt (strict balance check on sale_return!)
    IF NOT p_apply_to_debt THEN
        IF p_register_id IS NULL THEN
            RAISE EXCEPTION 'Une caisse ouverte est obligatoire pour un règlement en espèces.';
        END IF;
    END IF;

    v_final_notes := NULLIF(BTRIM(COALESCE(p_notes, v_existing_po.notes, '')), '');

    -- Insert header at 0 first; trg_update_profile_debt applies exact net delta at end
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

    -- Process lines & FIFO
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

        -- Lock original item & verify original parent transaction belongs to same party & category & is not cancelled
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

        -- Prorate header-level discount + line-level discount for authoritative net unit price cap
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

        -- FIFO Inventory & COGS Handling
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

            -- Persist exact absorbed batch links for clean deficit reversal if cancelled later
            IF v_absorbed_total > 0 THEN
                -- Note: tracking exact aggregate absorbed quantity enables safe cancel check even without matching individual closed deficits,
                -- while still recording a link row for auditability.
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

    -- Record explicit inventory-vs-credit return_variance entry on purchase_return if FIFO cost != supplier credit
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

        -- Directly reduce unpaid open balance (amount_paid) on each parent invoice cleanly
        -- while suppressing trg_update_profile_debt so total_debt is only decremented ONCE by v_return_tx_id.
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

    -- Atomically synchronize/create the linked pre_orders header so BOTH Desktop and Mobile
    -- returns appear seamlessly inside Gestion des Avoirs (Clients / Fournisseurs)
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

GRANT EXECUTE ON FUNCTION public.process_return_transaction(uuid, text, uuid, text, uuid, uuid, jsonb, boolean, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.process_return_transaction(uuid, text, uuid, text, uuid, uuid, jsonb, boolean, uuid, text) TO service_role;

-- ============================================================================
-- 6. Hardened Atomic Return Cancellation RPC (cancel_return_transaction)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.cancel_return_transaction(
    p_return_transaction_id uuid,
    p_user_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_actor_id UUID;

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
    v_settlement_log RECORD;
    v_prev_skip TEXT;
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
        RAISE EXCEPTION 'Avoir introuvable.';
    END IF;

    IF COALESCE(v_return_tx.is_cancelled, false) THEN
        RAISE EXCEPTION 'Cet avoir est déjà annulé.';
    END IF;

    IF v_return_tx.category NOT IN ('sale_return', 'purchase_return') THEN
        RAISE EXCEPTION 'Transaction de catégorie invalide (%) pour annulation d''avoir.', v_return_tx.category;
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
                -- Only block if returned shelf units were actually consumed/resold afterward
                -- (absorbed deficit units were already accounted for by absorbed_deficit_quantity!)
                IF v_batch_record.remaining_quantity < GREATEST(0, v_batch_record.original_quantity - COALESCE(v_batch_record.absorbed_deficit_quantity, 0)) THEN
                    RAISE EXCEPTION 'Impossible d''annuler cet Avoir : Les articles retournés (%) ont déjà été revendus.', v_item.product_name;
                END IF;

                -- Re-open prior deficit if this return batch had absorbed pre-existing deficit stock
                IF COALESCE(v_batch_record.absorbed_deficit_quantity, 0) > 0 THEN
                    INSERT INTO public.inventory_batches (
                        product_id, transaction_item_id, original_quantity, remaining_quantity,
                        unit_cost, batch_timestamp
                    ) VALUES (
                        v_batch_record.product_id,
                        NULL,
                        -v_batch_record.absorbed_deficit_quantity,
                        -v_batch_record.absorbed_deficit_quantity,
                        v_batch_record.unit_cost,
                        v_batch_record.batch_timestamp
                    );
                END IF;

                -- Deleting the batch fires update_inventory_batch_deltas for remaining_quantity
                DELETE FROM public.inventory_batches WHERE id = v_batch_record.id;
            END IF;

        ELSIF v_return_tx.category = 'purchase_return' THEN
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

    -- Cancel any associated supplier return_variance P&L entry
    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = v_actor_id
    WHERE parent_transaction_id = p_return_transaction_id
      AND source = 'return_variance'
      AND COALESCE(is_cancelled, false) = false;

    -- Reverse any parent invoice amount_paid allocations logged by AVOIR_SETTLEMENT
    v_prev_skip := current_setting('app.skip_debt_trigger', true);
    PERFORM set_config('app.skip_debt_trigger', 'true', true);

    FOR v_settlement_log IN
        SELECT transaction_id AS parent_tx_id,
               ROUND(COALESCE((metadata->>'allocated_amount')::NUMERIC, 0), 2) AS allocated_amount
        FROM public.transaction_logs
        WHERE action_type = 'AVOIR_SETTLEMENT'
          AND metadata->>'return_tx_id' = p_return_transaction_id::text
    LOOP
        IF v_settlement_log.parent_tx_id IS NOT NULL AND v_settlement_log.allocated_amount > 0 THEN
            UPDATE public.transactions
            SET amount_paid = GREATEST(0, ROUND(COALESCE(amount_paid, 0) - v_settlement_log.allocated_amount, 2))
            WHERE id = v_settlement_log.parent_tx_id;

            INSERT INTO public.transaction_logs (
                transaction_id, user_id, action_type, old_status, new_status, reason, metadata
            ) VALUES (
                v_settlement_log.parent_tx_id,
                v_actor_id,
                'AVOIR_SETTLEMENT_REVERSAL',
                'CREDITED_BY_AVOIR',
                'UNPAID_OR_PARTIAL',
                'Annulation imputation Avoir',
                jsonb_build_object('return_tx_id', p_return_transaction_id, 'reversed_amount', v_settlement_log.allocated_amount)
            );
        END IF;
    END LOOP;

    PERFORM set_config('app.skip_debt_trigger', COALESCE(NULLIF(v_prev_skip, ''), 'false'), true);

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

        IF v_target_register_id IS NULL AND v_actor_id IS NOT NULL THEN
            SELECT id INTO v_target_register_id
            FROM public.cash_registers
            WHERE driver_id = v_actor_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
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
            (v_return_tx.category = 'purchase_return') IS FALSE,
            'reversal',
            'reversal'
        );
    END IF;

    -- Setting is_cancelled = true fires trg_update_profile_debt ONCE (no manual profile UPDATE!).
    UPDATE public.transactions
    SET is_cancelled = true,
        cancelled_at = NOW(),
        cancelled_by = v_actor_id
    WHERE id = p_return_transaction_id;

    -- Synchronize linked pre_orders row atomically to Annulé
    UPDATE public.pre_orders
    SET status = 'Annulé'
    WHERE converted_transaction_id = p_return_transaction_id
      AND type IN ('avoir_client', 'avoir_fournisseur');

    IF v_actor_id IS NOT NULL THEN
        INSERT INTO public.transaction_logs (
            transaction_id, user_id, action_type, old_status, new_status, reason
        ) VALUES (
            p_return_transaction_id, v_actor_id, 'CANCEL_RETURN', 'VALIDATED', 'CANCELLED', 'Annulation Avoir'
        );
    END IF;

    RETURN TRUE;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.cancel_return_transaction(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_return_transaction(uuid, uuid) TO service_role;
