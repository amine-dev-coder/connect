-- ============================================================================
-- Executive Overhaul: Créances Clients & Dettes Fournisseurs
-- 1. Single-round-trip RPC get_debts_workspace(...) with strict role isolation,
--    4 executive KPIs, aging (>30j / >60j), advance credits (<0), open invoices,
--    reconciliation totals, and open cash registers.
-- 2. Harden process_payment_allocation with auth.uid(), role isolation,
--    explicit p_register_id selection, and supplier cashbox balance validation.
-- 3. Extend execute_exclusive_payment & execute_supplier_exclusive_payment
--    with optional p_register_id & auth.uid() check.
-- ============================================================================

-- 1. Workspace RPC
CREATE OR REPLACE FUNCTION public.get_debts_workspace(
    p_party_type text DEFAULT 'customer'::text,
    p_filter_mode text DEFAULT 'debtors'::text,
    p_search text DEFAULT NULL::text,
    p_sort_by text DEFAULT 'debt_desc'::text,
    p_min_age_days integer DEFAULT 0,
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
    v_caller_role TEXT;
    v_party_type TEXT;
    v_invoice_cat TEXT;
    v_payment_cat TEXT;
    v_tx_prefix TEXT;
    v_filter_mode TEXT;
    v_search TEXT;
    v_sort_by TEXT;
    v_min_age INT;
    v_page INT;
    v_page_size INT;
    v_offset INT;
    v_today_dz DATE;

    v_summary JSONB;
    v_total_count BIGINT := 0;
    v_filtered_debt_sum NUMERIC(15,2) := 0;
    v_items JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
    END IF;

    v_party_type := LOWER(COALESCE(BTRIM(p_party_type), 'customer'));
    IF v_party_type NOT IN ('customer', 'supplier') THEN
        RAISE EXCEPTION 'Type de tiers invalide (%) : customer ou supplier requis.', v_party_type;
    END IF;

    v_invoice_cat := CASE WHEN v_party_type = 'customer' THEN 'sale' ELSE 'purchase' END;
    v_payment_cat := CASE WHEN v_party_type = 'customer' THEN 'customer_payment' ELSE 'supplier_payment' END;
    v_tx_prefix := CASE WHEN v_party_type = 'customer' THEN '#FAC-' ELSE '#ACH-' END;

    v_filter_mode := LOWER(COALESCE(NULLIF(BTRIM(COALESCE(p_filter_mode, '')), ''), 'debtors'));
    v_search := NULLIF(BTRIM(COALESCE(p_search, '')), '');
    v_sort_by := LOWER(COALESCE(NULLIF(BTRIM(COALESCE(p_sort_by, '')), ''), 'debt_desc'));
    v_min_age := GREATEST(COALESCE(p_min_age_days, 0), 0);
    v_page := GREATEST(COALESCE(p_page, 1), 1);
    v_page_size := LEAST(GREATEST(COALESCE(p_page_size, 50), 1), 5000);
    v_offset := (v_page - 1) * v_page_size;
    v_today_dz := (NOW() AT TIME ZONE 'Africa/Algiers')::DATE;

    WITH party_base AS (
        SELECT
            p.id,
            COALESCE(p.name, p.email, 'Tiers') AS name,
            p.phone,
            p.email,
            p.address,
            p.wilaya_id,
            COALESCE(w.wilaya_name_latin, '') AS wilaya_name,
            ROUND(COALESCE(p.total_debt, 0), 2) AS total_debt,
            p.rc,
            p.nif,
            p.contact_name,
            COALESCE(inv.open_count, 0)::INT AS open_invoices_count,
            ROUND(COALESCE(inv.open_remaining, 0), 2) AS reconciled_open_invoices_total,
            inv.oldest_unpaid_date,
            COALESCE(inv.max_age_days, 0)::INT AS max_age_days,
            ROUND(COALESCE(inv.overdue_30_amt, 0), 2) AS overdue_30_amount,
            ROUND(COALESCE(inv.overdue_60_amt, 0), 2) AS overdue_60_amount,
            pay.last_payment_date,
            ROUND(COALESCE(pay.last_payment_amount, 0), 2) AS last_payment_amount
        FROM public.profiles p
        LEFT JOIN public.wilayas w ON w.wilaya_id = p.wilaya_id
        LEFT JOIN LATERAL (
            SELECT
                COUNT(*) AS open_count,
                SUM(ROUND(t.total_amount - COALESCE(t.amount_paid, 0), 2)) AS open_remaining,
                MIN(t.created_at) AS oldest_unpaid_date,
                MAX(GREATEST(0, (v_today_dz - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE))) AS max_age_days,
                SUM(
                    CASE WHEN (v_today_dz - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE) >= 30
                         THEN ROUND(t.total_amount - COALESCE(t.amount_paid, 0), 2)
                         ELSE 0 END
                ) AS overdue_30_amt,
                SUM(
                    CASE WHEN (v_today_dz - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE) >= 60
                         THEN ROUND(t.total_amount - COALESCE(t.amount_paid, 0), 2)
                         ELSE 0 END
                ) AS overdue_60_amt
            FROM public.transactions t
            WHERE t.party_id = p.id
              AND t.category = v_invoice_cat
              AND COALESCE(t.is_cancelled, false) = false
              AND ROUND(COALESCE(t.amount_paid, 0), 2) < ROUND(COALESCE(t.total_amount, 0), 2)
        ) inv ON TRUE
        LEFT JOIN LATERAL (
            SELECT
                pt.created_at AS last_payment_date,
                pt.total_amount AS last_payment_amount
            FROM public.transactions pt
            WHERE pt.party_id = p.id
              AND pt.category = v_payment_cat
              AND COALESCE(pt.is_cancelled, false) = false
            ORDER BY pt.created_at DESC
            LIMIT 1
        ) pay ON TRUE
        WHERE p.role = v_party_type
    ),
    filtered AS (
        SELECT *
        FROM party_base pb
        WHERE (
            (v_filter_mode = 'debtors' AND pb.total_debt > 0)
            OR (v_filter_mode = 'overdue_30' AND pb.total_debt > 0 AND pb.max_age_days >= 30)
            OR (v_filter_mode = 'overdue_60' AND pb.total_debt > 0 AND pb.max_age_days >= 60)
            OR (v_filter_mode = 'credits' AND pb.total_debt < 0)
            OR (v_filter_mode = 'all' AND (pb.total_debt != 0 OR pb.open_invoices_count > 0))
        )
        AND (v_min_age = 0 OR pb.max_age_days >= v_min_age)
        AND (
            v_search IS NULL
            OR pb.name ILIKE '%' || v_search || '%'
            OR COALESCE(pb.phone, '') ILIKE '%' || v_search || '%'
            OR COALESCE(pb.wilaya_name, '') ILIKE '%' || v_search || '%'
            OR COALESCE(pb.contact_name, '') ILIKE '%' || v_search || '%'
            OR COALESCE(pb.rc, '') ILIKE '%' || v_search || '%'
            OR COALESCE(pb.nif, '') ILIKE '%' || v_search || '%'
        )
    ),
    paged AS (
        SELECT *
        FROM filtered
        ORDER BY
            CASE WHEN v_sort_by = 'debt_desc' THEN total_debt END DESC NULLS LAST,
            CASE WHEN v_sort_by = 'debt_asc' THEN total_debt END ASC NULLS LAST,
            CASE WHEN v_sort_by = 'age_desc' THEN max_age_days END DESC NULLS LAST,
            LOWER(name) ASC
        LIMIT v_page_size OFFSET v_offset
    )
    SELECT
        (
            SELECT jsonb_build_object(
                'total_receivable', ROUND(COALESCE(SUM(GREATEST(total_debt, 0)), 0), 2),
                'debtor_count', COUNT(*) FILTER (WHERE total_debt > 0),
                'open_invoices_count', COALESCE(SUM(open_invoices_count), 0),
                'open_invoices_total', ROUND(COALESCE(SUM(reconciled_open_invoices_total), 0), 2),
                'overdue_30_amount', ROUND(COALESCE(SUM(overdue_30_amount), 0), 2),
                'overdue_30_count', COUNT(*) FILTER (WHERE total_debt > 0 AND max_age_days >= 30),
                'overdue_60_amount', ROUND(COALESCE(SUM(overdue_60_amount), 0), 2),
                'advance_credit_total', ROUND(COALESCE(ABS(SUM(LEAST(total_debt, 0))), 0), 2),
                'advance_credit_count', COUNT(*) FILTER (WHERE total_debt < 0)
            )
            FROM party_base
        ),
        (SELECT COUNT(*) FROM filtered),
        ROUND(COALESCE((SELECT SUM(total_debt) FROM filtered), 0), 2),
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'id', p.id,
                    'name', p.name,
                    'phone', p.phone,
                    'email', p.email,
                    'address', p.address,
                    'wilaya_id', p.wilaya_id,
                    'wilaya_name', p.wilaya_name,
                    'total_debt', p.total_debt,
                    'rc', p.rc,
                    'nif', p.nif,
                    'contact_name', p.contact_name,
                    'open_invoices_count', p.open_invoices_count,
                    'reconciled_open_invoices_total', p.reconciled_open_invoices_total,
                    'oldest_unpaid_date', p.oldest_unpaid_date,
                    'max_age_days', p.max_age_days,
                    'last_payment_date', p.last_payment_date,
                    'last_payment_amount', p.last_payment_amount,
                    'open_invoices', COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'id', t.id,
                                'doc_ref', v_tx_prefix || UPPER(LEFT(REPLACE(t.id::text, '-', ''), 8)),
                                'created_at', t.created_at,
                                'total_amount', ROUND(COALESCE(t.total_amount, 0), 2),
                                'amount_paid', ROUND(COALESCE(t.amount_paid, 0), 2),
                                'remaining_amount', ROUND(COALESCE(t.total_amount, 0) - COALESCE(t.amount_paid, 0), 2),
                                'age_days', GREATEST(0, (v_today_dz - (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE)),
                                'driver_name', COALESCE(NULLIF(BTRIM(dr.name), ''), NULLIF(BTRIM(cb.name), ''), 'Bureau')
                            )
                            ORDER BY t.created_at ASC, t.id ASC
                        )
                        FROM public.transactions t
                        LEFT JOIN public.profiles dr ON dr.id = t.driver_id
                        LEFT JOIN public.profiles cb ON cb.id = t.created_by
                        WHERE t.party_id = p.id
                          AND t.category = v_invoice_cat
                          AND COALESCE(t.is_cancelled, false) = false
                          AND ROUND(COALESCE(t.amount_paid, 0), 2) < ROUND(COALESCE(t.total_amount, 0), 2)
                    ), '[]'::jsonb)
                )
            )
            FROM paged p
        ), '[]'::jsonb)
    INTO v_summary, v_total_count, v_filtered_debt_sum, v_items;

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
        'filtered_debt_sum', v_filtered_debt_sum,
        'items', v_items,
        'open_registers', v_open_registers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_debts_workspace(text, text, text, text, integer, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_debts_workspace(text, text, text, text, integer, integer, integer) TO service_role;

-- 2. Harden process_payment_allocation with auth.uid(), role isolation, explicit p_register_id & cash balance check
DROP FUNCTION IF EXISTS public.process_payment_allocation(uuid, text, numeric, text, text, uuid);

CREATE OR REPLACE FUNCTION public.process_payment_allocation(
    p_party_id uuid,
    p_party_type text,
    p_amount numeric,
    p_payment_method text,
    p_notes text,
    p_driver_id uuid,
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
    v_transaction_category TEXT;
    v_invoice_category TEXT;
    v_clean_amount NUMERIC(15,2);
    v_party_rec RECORD;
    v_current_debt NUMERIC(15,2);
    v_new_debt NUMERIC(15,2);
    v_remaining_amount NUMERIC(15,2);
    v_invoice RECORD;
    v_allocate_amount NUMERIC(15,2);
    v_new_amount_paid NUMERIC(15,2);
    v_old_status TEXT;
    v_new_status TEXT;
    v_transaction_id UUID := gen_random_uuid();
    v_target_register_id UUID := NULL;
    v_reg_rec RECORD;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        v_actor_id := p_driver_id;
    END IF;

    v_clean_amount := ROUND(COALESCE(p_amount, 0), 2);
    IF v_clean_amount <= 0 THEN
        RAISE EXCEPTION 'Le montant du paiement doit être supérieur à zéro.';
    END IF;

    IF p_party_id IS NULL OR v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Tiers et opérateur requis.';
    END IF;

    IF p_party_type = 'customer' THEN
        v_transaction_category := 'customer_payment';
        v_invoice_category := 'sale';
    ELSIF p_party_type = 'supplier' THEN
        v_transaction_category := 'supplier_payment';
        v_invoice_category := 'purchase';
    ELSE
        RAISE EXCEPTION 'Type de tiers invalide (customer ou supplier requis).';
    END IF;

    -- 1. Lock profile first + verify strict role isolation
    SELECT id, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_party_rec
    FROM public.profiles
    WHERE id = p_party_id
    FOR UPDATE;

    IF NOT FOUND OR v_party_rec.role IS DISTINCT FROM p_party_type THEN
        RAISE EXCEPTION 'Isolation métier : tiers introuvable ou rôle incompatible (% requis).', p_party_type;
    END IF;

    v_current_debt := v_party_rec.total_debt;
    v_remaining_amount := v_clean_amount;
    v_new_debt := ROUND(v_current_debt - v_clean_amount, 2);

    -- 2. Resolve & validate cash register BEFORE mutating invoices if cash/Espèces
    IF p_payment_method IN ('Espèces', 'cash') THEN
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
            v_target_register_id := v_reg_rec.id;
        ELSE
            SELECT id, ROUND(COALESCE(current_balance, 0), 2) AS current_balance
            INTO v_reg_rec
            FROM public.cash_registers
            WHERE driver_id = v_actor_id
              AND is_closed = false
              AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;

            IF FOUND THEN
                v_target_register_id := v_reg_rec.id;
            ELSIF v_caller_role = 'admin' THEN
                SELECT id, ROUND(COALESCE(current_balance, 0), 2) AS current_balance
                INTO v_reg_rec
                FROM public.cash_registers
                WHERE type = 'admin'
                  AND is_closed = false
                  AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
                IF FOUND THEN
                    v_target_register_id := v_reg_rec.id;
                END IF;
            END IF;
        END IF;

        IF v_target_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer ce règlement en espèces.';
        END IF;

        IF p_party_type = 'supplier' AND v_reg_rec.current_balance < v_clean_amount THEN
            RAISE EXCEPTION 'Fonds insuffisants en caisse (Solde actuel : % DA, Montant demandé : % DA).',
                v_reg_rec.current_balance, v_clean_amount;
        END IF;
    END IF;

    -- 3. FIFO invoice allocation (ignoring cancelled invoices)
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
            v_actor_id,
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

    PERFORM set_config('app.skip_debt_trigger', 'false', true);

    INSERT INTO public.transactions (
        id, category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, created_by, driver_id, cash_register_id,
        source, notes, payment_method, created_at
    ) VALUES (
        v_transaction_id, v_transaction_category, p_party_id, p_party_type,
        v_clean_amount, v_clean_amount, v_current_debt, v_new_debt,
        v_actor_id, v_actor_id, v_target_register_id,
        'manual_payment', NULLIF(BTRIM(COALESCE(p_notes, '')), ''), p_payment_method, NOW()
    );

    PERFORM set_config('app.skip_fifo_trigger', 'false', true);

    RETURN json_build_object(
        'success', true,
        'transaction_id', v_transaction_id,
        'old_debt', v_current_debt,
        'new_debt', v_new_debt,
        'amount_allocated', ROUND(v_clean_amount - v_remaining_amount, 2),
        'unallocated_credit', v_remaining_amount,
        'register_id', v_target_register_id
    );
EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.skip_debt_trigger', 'false', true);
    PERFORM set_config('app.skip_fifo_trigger', 'false', true);
    RETURN json_build_object('success', false, 'message', SQLERRM);
END;
$function$;

GRANT EXECUTE ON FUNCTION public.process_payment_allocation(uuid, text, numeric, text, text, uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.process_payment_allocation(uuid, text, numeric, text, text, uuid, uuid) TO service_role;

-- 3. Extend exclusive payment RPCs with optional p_register_id & auth.uid() guard
DROP FUNCTION IF EXISTS public.execute_exclusive_payment(uuid, numeric, text, uuid, text);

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
    v_transaction RECORD;
    v_remaining NUMERIC(15,2);
    v_new_debt NUMERIC(15,2);
    v_register_id UUID;
    v_reg_rec RECORD;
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

    IF p_payment_method IN ('Espèces', 'cash') THEN
        IF p_register_id IS NOT NULL THEN
            SELECT id, is_closed, COALESCE(status, 'open') AS status
            INTO v_reg_rec
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;
            IF NOT FOUND OR COALESCE(v_reg_rec.is_closed, false) OR v_reg_rec.status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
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
        END IF;

        IF v_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer cet encaissement en espèces.';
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
        v_actor_id,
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

GRANT EXECUTE ON FUNCTION public.execute_exclusive_payment(uuid, numeric, text, uuid, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.execute_exclusive_payment(uuid, numeric, text, uuid, text, uuid) TO service_role;

DROP FUNCTION IF EXISTS public.execute_supplier_exclusive_payment(uuid, numeric, text, uuid, text);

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
    v_transaction RECORD;
    v_remaining NUMERIC(15,2);
    v_new_debt NUMERIC(15,2);
    v_register_id UUID;
    v_register_balance NUMERIC(15,2);
    v_reg_rec RECORD;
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
        IF p_register_id IS NOT NULL THEN
            SELECT id, is_closed, COALESCE(status, 'open') AS status,
                   ROUND(COALESCE(current_balance, 0), 2) AS current_balance
            INTO v_reg_rec
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;
            IF NOT FOUND OR COALESCE(v_reg_rec.is_closed, false) OR v_reg_rec.status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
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
        END IF;

        IF v_register_id IS NULL THEN
            RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour enregistrer ce décaissement en espèces.';
        END IF;

        IF v_register_balance < v_clean_amount THEN
            RAISE EXCEPTION 'Fonds insuffisants en caisse (Solde: % DA, Demandé: % DA).', v_register_balance, v_clean_amount;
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
        v_actor_id,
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

GRANT EXECUTE ON FUNCTION public.execute_supplier_exclusive_payment(uuid, numeric, text, uuid, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.execute_supplier_exclusive_payment(uuid, numeric, text, uuid, text, uuid) TO service_role;
