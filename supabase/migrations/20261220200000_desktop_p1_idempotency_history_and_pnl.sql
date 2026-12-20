-- ============================================================================
-- Desktop ERP Phase 2 (P1): Idempotency, History Workspace Regressions,
--   order_delivery Mapping, P&L Parity, and Scoped Pre-Order Logs RPC
-- ============================================================================

-- 1. execute_supplier_exclusive_payment (+ p_client_request_id + is_active)
DROP FUNCTION IF EXISTS public.execute_supplier_exclusive_payment(uuid, numeric, text, uuid, text, uuid);
CREATE OR REPLACE FUNCTION public.execute_supplier_exclusive_payment(
    p_transaction_id uuid,
    p_amount numeric,
    p_payment_method text,
    p_user_id uuid,
    p_reason text DEFAULT 'Non spécifié'::text,
    p_register_id uuid DEFAULT NULL::uuid,
    p_client_request_id text DEFAULT NULL::text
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
    v_req_id TEXT := NULLIF(BTRIM(COALESCE(p_client_request_id, '')), '');
    v_existing_tx RECORD;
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
        SELECT role INTO v_caller_role
        FROM public.profiles
        WHERE id = v_caller
          AND COALESCE(is_active, true) = true;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        v_actor_id := p_user_id;
    END IF;

    IF v_req_id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtext('sup_pe:' || v_req_id));
        SELECT id, ROUND(COALESCE(debt_after, 0), 2) AS debt_after
        INTO v_existing_tx
        FROM public.transactions
        WHERE client_request_id = v_req_id
        LIMIT 1;

        IF FOUND THEN
            RETURN json_build_object(
                'success', true,
                'idempotent_replay', true,
                'transaction_id', v_existing_tx.id,
                'new_debt', v_existing_tx.debt_after,
                'message', 'Paiement exclusif fournisseur déjà appliqué.'
            );
        END IF;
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

    INSERT INTO public.transactions (
        id, category, party_id, party_type, total_amount, amount_paid,
        debt_before, debt_after, created_by, driver_id, cash_register_id,
        parent_transaction_id, source, notes, payment_method, client_request_id, created_at
    ) VALUES (
        v_payment_tx_id, 'supplier_payment', v_transaction.party_id,
        COALESCE(v_transaction.party_type, 'supplier'),
        v_clean_amount, v_clean_amount, v_current_debt, v_new_debt,
        v_actor_id, v_actor_id, v_register_id,
        p_transaction_id, 'exclusive_payment', v_notes, v_payment_method, v_req_id, NOW()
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

REVOKE ALL ON FUNCTION public.execute_supplier_exclusive_payment(uuid, numeric, text, uuid, text, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.execute_supplier_exclusive_payment(uuid, numeric, text, uuid, text, uuid, text) TO authenticated, service_role;

-- 2. convert_pre_order_atomic (+ p_client_request_id + replay excess lookup + is_active)
DROP FUNCTION IF EXISTS public.convert_pre_order_atomic(uuid, numeric, text, uuid, text, boolean);
CREATE OR REPLACE FUNCTION public.convert_pre_order_atomic(
    p_pre_order_id uuid,
    p_amount_paid numeric DEFAULT 0,
    p_payment_method text DEFAULT 'Espèces'::text,
    p_register_id uuid DEFAULT NULL::uuid,
    p_notes text DEFAULT NULL::text,
    p_allow_refused_or_cancelled boolean DEFAULT false,
    p_client_request_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT;
    v_actor_id UUID;
    v_req_id TEXT := NULLIF(BTRIM(COALESCE(p_client_request_id, '')), '');
    v_existing_tx RECORD;
    v_existing_excess_id UUID := NULL;
    v_existing_excess_paid NUMERIC(15,2) := 0;
    v_existing_doc_prefix TEXT;
    v_existing_tx_prefix TEXT;
    v_existing_pay_cat TEXT;
    v_po RECORD;
    v_party RECORD;
    v_expected_role TEXT;
    v_tx_category TEXT;
    v_doc_prefix TEXT;
    v_tx_prefix TEXT;
    v_tx_id UUID := gen_random_uuid();
    v_tx_doc_ref TEXT;

    v_item RECORD;
    v_prod RECORD;
    v_qty INT;
    v_unit_price NUMERIC(15,2);
    v_disc_pct NUMERIC(15,2);
    v_line_total NUMERIC(15,2);

    v_subtotal NUMERIC(15,2) := 0;
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_paid NUMERIC(15,2);
    v_invoice_paid NUMERIC(15,2);
    v_excess_paid NUMERIC(15,2);
    v_method TEXT;
    v_final_notes TEXT;

    v_debt_before NUMERIC(15,2);
    v_remaining_debt NUMERIC(15,2);
    v_invoice_debt_after NUMERIC(15,2);
    v_final_debt_after NUMERIC(15,2);
    v_excess_tx_id UUID := NULL;

    v_cash_register_id UUID := NULL;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
    v_reg_balance NUMERIC(15,2);
    v_reg_driver UUID;
    v_items_count INT := 0;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role
        FROM public.profiles
        WHERE id = v_caller
          AND COALESCE(is_active, true) = true;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    IF v_req_id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtext('po_conv:' || v_req_id));
        SELECT * INTO v_existing_tx
        FROM public.transactions
        WHERE client_request_id = v_req_id
        LIMIT 1;
        IF FOUND THEN
            v_existing_doc_prefix := CASE WHEN v_existing_tx.category = 'sale' THEN '#PRO-' ELSE '#BC-' END;
            v_existing_tx_prefix := CASE WHEN v_existing_tx.category = 'sale' THEN '#FAC-' ELSE '#ACH-' END;
            v_existing_pay_cat := CASE WHEN v_existing_tx.category = 'sale' THEN 'customer_payment' ELSE 'supplier_payment' END;

            SELECT t_ex.id, ROUND(COALESCE(t_ex.total_amount, 0), 2)
            INTO v_existing_excess_id, v_existing_excess_paid
            FROM public.transactions t_ex
            WHERE t_ex.party_id = v_existing_tx.party_id
              AND t_ex.category = v_existing_pay_cat
              AND t_ex.source = 'manual_payment'
              AND COALESCE(t_ex.is_cancelled, false) = false
              AND t_ex.notes = 'Règlement excédent lors de ' || v_existing_tx_prefix || UPPER(LEFT(REPLACE(v_existing_tx.id::text, '-', ''), 8)) || ' (imputation FIFO)'
            ORDER BY t_ex.created_at DESC
            LIMIT 1;

            v_existing_excess_paid := COALESCE(v_existing_excess_paid, 0);

            RETURN jsonb_build_object(
                'success', true,
                'idempotent_replay', true,
                'transaction_id', v_existing_tx.id,
                'doc_ref', v_existing_doc_prefix || UPPER(LEFT(REPLACE(COALESCE(p_pre_order_id, v_existing_tx.id)::text, '-', ''), 8)),
                'tx_doc_ref', v_existing_tx_prefix || UPPER(LEFT(REPLACE(v_existing_tx.id::text, '-', ''), 8)),
                'category', v_existing_tx.category,
                'total_amount', ROUND(COALESCE(v_existing_tx.total_amount, 0), 2),
                'discount', ROUND(COALESCE(v_existing_tx.discount, 0), 2),
                'amount_paid', ROUND(COALESCE(v_existing_tx.amount_paid, 0) + v_existing_excess_paid, 2),
                'invoice_amount_paid', ROUND(COALESCE(v_existing_tx.amount_paid, 0), 2),
                'excess_fifo_paid', v_existing_excess_paid,
                'excess_payment_id', v_existing_excess_id,
                'debt_before', ROUND(COALESCE(v_existing_tx.debt_before, 0), 2),
                'debt_after', ROUND(COALESCE(v_existing_tx.debt_after, 0) - v_existing_excess_paid, 2)
            );
        END IF;
    END IF;

    IF p_pre_order_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant document requis.';
    END IF;

    SELECT * INTO v_po
    FROM public.pre_orders
    WHERE id = p_pre_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Document introuvable.';
    END IF;

    IF v_caller IS NOT NULL AND v_caller_role IS DISTINCT FROM 'admin' THEN
        IF NOT public.can_user_access_pre_order(v_po.type, v_po.created_by, v_po.visible_to_drivers, 'UPDATE') THEN
            RAISE EXCEPTION 'Accès refusé : vous ne pouvez convertir que vos propres documents.';
        END IF;
    END IF;

    IF v_po.type NOT IN ('devis', 'bon_commande') THEN
        RAISE EXCEPTION 'Ce module ne convertit que des Factures Proforma ou Bons de Commande (reçu: %).', v_po.type;
    END IF;

    IF v_po.status = 'Converti' OR v_po.converted_transaction_id IS NOT NULL THEN
        RAISE EXCEPTION 'Ce document a déjà été converti.';
    END IF;

    IF v_po.status IN ('Refusé', 'Annulé') AND NOT COALESCE(p_allow_refused_or_cancelled, false) THEN
        RAISE EXCEPTION 'Document au statut "%" : confirmation explicite requise avant conversion.', v_po.status;
    END IF;

    v_expected_role := CASE WHEN v_po.type = 'devis' THEN 'customer' ELSE 'supplier' END;
    v_tx_category := CASE WHEN v_po.type = 'devis' THEN 'sale' ELSE 'purchase' END;
    v_doc_prefix := CASE WHEN v_po.type = 'devis' THEN '#PRO-' ELSE '#BC-' END;
    v_tx_prefix := CASE WHEN v_po.type = 'devis' THEN '#FAC-' ELSE '#ACH-' END;

    SELECT id, name, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_party
    FROM public.profiles
    WHERE id = v_po.party_id
    FOR UPDATE;

    IF NOT FOUND OR v_party.role IS DISTINCT FROM v_expected_role THEN
        RAISE EXCEPTION 'Isolation métier : tiers introuvable ou rôle incohérent (% requis).', v_expected_role;
    END IF;

    PERFORM 1
    FROM public.products p
    WHERE p.id IN (
        SELECT DISTINCT poi.product_id
        FROM public.pre_order_items poi
        WHERE poi.pre_order_id = p_pre_order_id
          AND poi.product_id IS NOT NULL
    )
    ORDER BY p.id ASC
    FOR UPDATE;

    FOR v_item IN
        SELECT *
        FROM public.pre_order_items
        WHERE pre_order_id = p_pre_order_id
        ORDER BY id ASC
    LOOP
        v_items_count := v_items_count + 1;
        IF v_item.product_id IS NULL THEN
            RAISE EXCEPTION 'Ligne "%" sans produit lié : impossible de convertir.', COALESCE(v_item.product_name, '');
        END IF;

        v_qty := ROUND(COALESCE(v_item.quantity, 0))::INT;
        IF v_qty <= 0 THEN
            RAISE EXCEPTION 'Quantité invalide pour "%".', COALESCE(v_item.product_name, '');
        END IF;

        v_unit_price := ROUND(COALESCE(v_item.unit_price, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE(v_item.discount_percent, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);
        v_subtotal := ROUND(v_subtotal + v_line_total, 2);
    END LOOP;

    IF v_items_count = 0 THEN
        RAISE EXCEPTION 'Impossible de convertir un document vide (aucun article).';
    END IF;

    v_discount := ROUND(GREATEST(0, LEAST(COALESCE(v_po.discount, 0), v_subtotal)), 2);
    v_net_total := ROUND(GREATEST(0, v_subtotal - v_discount), 2);

    v_paid := ROUND(COALESCE(p_amount_paid, 0), 2);
    IF v_paid < 0 THEN
        RAISE EXCEPTION 'Le montant payé ne peut pas être négatif.';
    END IF;

    v_debt_before := v_party.total_debt;
    v_remaining_debt := ROUND(v_debt_before + v_net_total, 2);
    IF v_paid > v_remaining_debt THEN
        RAISE EXCEPTION 'Le montant payé (% DA) dépasse le solde total dû (% DA).', v_paid, v_remaining_debt;
    END IF;

    v_invoice_paid := ROUND(LEAST(v_paid, v_net_total), 2);
    v_excess_paid := ROUND(GREATEST(0, v_paid - v_invoice_paid), 2);
    v_invoice_debt_after := ROUND(v_debt_before + (v_net_total - v_invoice_paid), 2);
    v_final_debt_after := ROUND(v_debt_before + (v_net_total - v_paid), 2);
    v_tx_doc_ref := v_tx_prefix || UPPER(LEFT(REPLACE(v_tx_id::text, '-', ''), 8));

    v_method := CASE
        WHEN v_paid <= 0 THEN COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Non spécifié')
        ELSE COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Espèces')
    END;

    IF v_paid > 0 AND v_method IN ('Espèces', 'cash') THEN
        IF p_register_id IS NOT NULL THEN
            SELECT is_closed, COALESCE(status, 'open'), ROUND(COALESCE(current_balance, 0), 2), driver_id
            INTO v_reg_closed, v_reg_status, v_reg_balance, v_reg_driver
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_closed, false) OR v_reg_status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            IF v_caller_role = 'driver' AND v_reg_driver IS DISTINCT FROM v_actor_id THEN
                RAISE EXCEPTION 'Un livreur ne peut encaisser ou décaisser que sur sa propre caisse ouverte.';
            END IF;
            v_cash_register_id := p_register_id;
        ELSE
            IF v_caller_role = 'driver' THEN
                SELECT id, ROUND(COALESCE(current_balance, 0), 2)
                INTO v_cash_register_id, v_reg_balance
                FROM public.cash_registers
                WHERE driver_id = v_actor_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY date DESC, created_at DESC
                LIMIT 1
                FOR UPDATE;

                IF v_cash_register_id IS NULL THEN
                    RAISE EXCEPTION 'Aucune caisse livreur ouverte trouvée. Veuillez ouvrir votre caisse pour régler/encaisser en espèces (ou saisissez 0 DA pour un règlement à crédit).';
                END IF;
            ELSE
                SELECT id, ROUND(COALESCE(current_balance, 0), 2)
                INTO v_cash_register_id, v_reg_balance
                FROM public.cash_registers
                WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;

                IF v_cash_register_id IS NULL THEN
                    RAISE EXCEPTION 'Aucune caisse Admin ouverte trouvée pour régler/encaisser en espèces.';
                END IF;
            END IF;
        END IF;

        IF v_tx_category = 'purchase' AND COALESCE(v_reg_balance, 0) < v_paid THEN
            RAISE EXCEPTION 'Fonds insuffisants dans la caisse sélectionnée (Solde actuel : % DA, Montant demandé : % DA).', v_reg_balance, v_paid;
        END IF;
    END IF;

    v_final_notes := CONCAT_WS(
        E'\n',
        'Converti depuis ' || v_doc_prefix || UPPER(LEFT(REPLACE(v_po.id::text, '-', ''), 8)),
        NULLIF(BTRIM(COALESCE(p_notes, '')), ''),
        NULLIF(BTRIM(COALESCE(v_po.notes, '')), '')
    );

    INSERT INTO public.transactions (
        id, category, party_id, party_type,
        total_amount, amount_paid, debt_before, debt_after,
        created_by, driver_id, source, notes, discount,
        payment_method, cash_register_id, client_request_id, created_at
    ) VALUES (
        v_tx_id, v_tx_category, v_po.party_id, v_expected_role,
        v_net_total, v_invoice_paid, v_debt_before, v_invoice_debt_after,
        v_actor_id, v_actor_id, v_po.type, v_final_notes, v_discount,
        v_method, v_cash_register_id, v_req_id, NOW()
    );

    FOR v_item IN
        SELECT *
        FROM public.pre_order_items
        WHERE pre_order_id = p_pre_order_id
        ORDER BY id ASC
    LOOP
        SELECT id, name, brand, reference
        INTO v_prod
        FROM public.products
        WHERE id = v_item.product_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Produit introuvable (%).', v_item.product_id;
        END IF;

        v_qty := ROUND(COALESCE(v_item.quantity, 0))::INT;
        v_unit_price := ROUND(COALESCE(v_item.unit_price, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE(v_item.discount_percent, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);

        INSERT INTO public.transaction_items (
            id, transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, discount_percent, total_price, created_at
        ) VALUES (
            gen_random_uuid(),
            v_tx_id,
            v_prod.id,
            v_prod.name,
            v_prod.brand,
            v_prod.reference,
            v_qty,
            v_unit_price,
            v_disc_pct,
            v_line_total,
            NOW()
        );
    END LOOP;

    UPDATE public.pre_orders
    SET status = 'Converti',
        converted_transaction_id = v_tx_id,
        total_amount = v_net_total,
        discount = v_discount
    WHERE id = p_pre_order_id;

    IF v_excess_paid > 0 THEN
        v_excess_tx_id := public._allocate_excess_payment_fifo(
            v_po.party_id, v_expected_role, v_excess_paid, v_method, v_actor_id,
            v_cash_register_id, v_tx_id, v_tx_doc_ref
        );
    END IF;

    INSERT INTO public.transaction_logs (
        transaction_id, pre_order_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_tx_id,
        p_pre_order_id,
        v_actor_id,
        CASE WHEN v_po.type = 'devis' THEN 'CONVERTED_TO_SALE' ELSE 'CONVERTED_TO_PURCHASE' END,
        v_po.status,
        'Converti',
        'Conversion atomique ' || v_doc_prefix || UPPER(LEFT(REPLACE(v_po.id::text, '-', ''), 8)),
        jsonb_build_object(
            'tx_category', v_tx_category,
            'total_amount', v_net_total,
            'discount', v_discount,
            'amount_paid', v_paid,
            'invoice_amount_paid', v_invoice_paid,
            'excess_fifo_paid', v_excess_paid,
            'excess_payment_id', v_excess_tx_id,
            'payment_method', v_method,
            'register_id', v_cash_register_id
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'doc_ref', v_doc_prefix || UPPER(LEFT(REPLACE(p_pre_order_id::text, '-', ''), 8)),
        'tx_doc_ref', v_tx_doc_ref,
        'category', v_tx_category,
        'total_amount', v_net_total,
        'discount', v_discount,
        'amount_paid', v_paid,
        'invoice_amount_paid', v_invoice_paid,
        'excess_fifo_paid', v_excess_paid,
        'excess_payment_id', v_excess_tx_id,
        'debt_before', v_debt_before,
        'debt_after', v_final_debt_after
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.convert_pre_order_atomic(uuid, numeric, text, uuid, text, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.convert_pre_order_atomic(uuid, numeric, text, uuid, text, boolean, text) TO authenticated, service_role;

-- 3. process_sale_transaction: preserve excess_fifo_paid & excess_payment_id on idempotent replay
CREATE OR REPLACE FUNCTION public.process_sale_transaction(
    p_customer_id uuid,
    p_items jsonb,
    p_discount numeric DEFAULT 0,
    p_amount_paid numeric DEFAULT 0,
    p_payment_method text DEFAULT 'Espèces'::text,
    p_notes text DEFAULT NULL::text,
    p_register_id uuid DEFAULT NULL::uuid,
    p_source text DEFAULT 'desktop_sale'::text,
    p_client_request_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_caller_role TEXT := 'admin';
    v_is_admin BOOLEAN := true;
    v_actor_id UUID;
    v_req_id TEXT := NULLIF(BTRIM(COALESCE(p_client_request_id, '')), '');
    v_existing_tx RECORD;
    v_existing_cogs NUMERIC(15,2) := 0;
    v_existing_excess_id UUID := NULL;
    v_existing_excess_paid NUMERIC(15,2) := 0;

    v_tx_id UUID := gen_random_uuid();
    v_doc_ref TEXT;
    v_customer RECORD;
    v_method TEXT;
    v_source TEXT;
    v_notes TEXT;

    v_item JSONB;
    v_prod RECORD;
    v_prod_id UUID;
    v_qty INT;
    v_unit_price NUMERIC(15,2);
    v_disc_pct NUMERIC(15,2);
    v_line_total NUMERIC(15,2);
    v_item_cogs NUMERIC(15,2);

    v_subtotal NUMERIC(15,2) := 0;
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_paid NUMERIC(15,2);
    v_invoice_paid NUMERIC(15,2);
    v_excess_paid NUMERIC(15,2);
    v_debt_before NUMERIC(15,2);
    v_remaining_debt NUMERIC(15,2);
    v_invoice_debt_after NUMERIC(15,2);
    v_final_debt_after NUMERIC(15,2);
    v_excess_tx_id UUID := NULL;
    v_total_cogs NUMERIC(15,2) := 0;

    v_cash_register_id UUID := NULL;
    v_reg_driver_id UUID;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role
        FROM public.profiles
        WHERE id = v_caller
          AND COALESCE(is_active, true) = true;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    IF v_req_id IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtext('tx_req:' || v_req_id));
        SELECT * INTO v_existing_tx
        FROM public.transactions
        WHERE client_request_id = v_req_id
        LIMIT 1;
        IF FOUND THEN
            SELECT ROUND(COALESCE(SUM(COALESCE(fifo_actual_cogs, 0)), 0), 2)
            INTO v_existing_cogs
            FROM public.transaction_items
            WHERE transaction_id = v_existing_tx.id;

            SELECT t_ex.id, ROUND(COALESCE(t_ex.total_amount, 0), 2)
            INTO v_existing_excess_id, v_existing_excess_paid
            FROM public.transactions t_ex
            WHERE t_ex.party_id = v_existing_tx.party_id
              AND t_ex.category = 'customer_payment'
              AND t_ex.source = 'manual_payment'
              AND COALESCE(t_ex.is_cancelled, false) = false
              AND t_ex.notes = 'Règlement excédent lors de #FAC-' || UPPER(SUBSTRING(v_existing_tx.id::text FROM 1 FOR 8)) || ' (imputation FIFO)'
            ORDER BY t_ex.created_at DESC
            LIMIT 1;

            v_existing_excess_paid := COALESCE(v_existing_excess_paid, 0);

            RETURN jsonb_build_object(
                'success', true,
                'idempotent_replay', true,
                'transaction_id', v_existing_tx.id,
                'doc_ref', '#FAC-' || UPPER(SUBSTRING(v_existing_tx.id::text FROM 1 FOR 8)),
                'subtotal', ROUND(COALESCE(v_existing_tx.total_amount, 0) + COALESCE(v_existing_tx.discount, 0), 2),
                'discount', ROUND(COALESCE(v_existing_tx.discount, 0), 2),
                'total_amount', ROUND(COALESCE(v_existing_tx.total_amount, 0), 2),
                'amount_paid', ROUND(COALESCE(v_existing_tx.amount_paid, 0) + v_existing_excess_paid, 2),
                'invoice_amount_paid', ROUND(COALESCE(v_existing_tx.amount_paid, 0), 2),
                'excess_fifo_paid', v_existing_excess_paid,
                'excess_payment_id', v_existing_excess_id,
                'debt_before', ROUND(COALESCE(v_existing_tx.debt_before, 0), 2),
                'debt_after', ROUND(COALESCE(v_existing_tx.debt_after, 0) - v_existing_excess_paid, 2),
                'total_fifo_cogs', CASE WHEN v_is_admin THEN v_existing_cogs ELSE 0 END,
                'estimated_margin', CASE WHEN v_is_admin THEN ROUND(COALESCE(v_existing_tx.total_amount, 0) - v_existing_cogs, 2) ELSE 0 END
            );
        END IF;
    END IF;

    IF p_customer_id IS NULL THEN
        RAISE EXCEPTION 'Client obligatoire pour enregistrer une vente.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Le panier ne peut pas être vide.';
    END IF;

    v_method := COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Espèces');
    v_source := COALESCE(NULLIF(BTRIM(COALESCE(p_source, '')), ''), 'desktop_sale');
    v_notes := NULLIF(BTRIM(COALESCE(p_notes, '')), '');

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        IF NULLIF(v_item->>'product_id', '') IS NULL THEN
            RAISE EXCEPTION 'Article invalide dans le panier (product_id manquant).';
        END IF;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        IF v_qty <= 0 THEN
            RAISE EXCEPTION 'La quantité de chaque article doit être supérieure à zéro.';
        END IF;

        v_unit_price := ROUND(COALESCE((v_item->>'unit_price')::NUMERIC, 0), 2);
        IF v_unit_price < 0 THEN
            RAISE EXCEPTION 'Le prix unitaire ne peut pas être négatif.';
        END IF;

        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);
        v_subtotal := ROUND(v_subtotal + v_line_total, 2);
    END LOOP;

    v_discount := ROUND(COALESCE(p_discount, 0), 2);
    IF v_discount < 0 OR v_discount > v_subtotal THEN
        RAISE EXCEPTION 'La remise globale (% DA) doit être comprise entre 0 et le sous-total (% DA).', v_discount, v_subtotal;
    END IF;

    v_net_total := ROUND(GREATEST(0, v_subtotal - v_discount), 2);
    v_paid := ROUND(COALESCE(p_amount_paid, 0), 2);
    IF v_paid < 0 THEN
        RAISE EXCEPTION 'Le montant payé ne peut pas être négatif.';
    END IF;

    SELECT id, name, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_customer
    FROM public.profiles
    WHERE id = p_customer_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Client introuvable.';
    END IF;
    IF v_customer.role != 'customer' THEN
        RAISE EXCEPTION 'Le profil sélectionné n''est pas un client.';
    END IF;

    v_debt_before := v_customer.total_debt;
    v_remaining_debt := ROUND(v_debt_before + v_net_total, 2);
    IF v_paid > v_remaining_debt THEN
        RAISE EXCEPTION 'Le montant payé (% DA) dépasse le solde total dû (% DA).', v_paid, v_remaining_debt;
    END IF;

    v_invoice_paid := ROUND(LEAST(v_paid, v_net_total), 2);
    v_excess_paid := ROUND(GREATEST(0, v_paid - v_invoice_paid), 2);
    v_invoice_debt_after := ROUND(v_debt_before + (v_net_total - v_invoice_paid), 2);
    v_final_debt_after := ROUND(v_debt_before + (v_net_total - v_paid), 2);
    v_doc_ref := '#FAC-' || UPPER(SUBSTRING(v_tx_id::text FROM 1 FOR 8));

    PERFORM 1
    FROM public.products p
    WHERE p.id IN (
        SELECT DISTINCT (el->>'product_id')::UUID
        FROM jsonb_array_elements(p_items) el
    )
    ORDER BY p.id ASC
    FOR UPDATE;

    IF v_method IN ('Espèces', 'cash') AND v_paid > 0 THEN
        IF p_register_id IS NOT NULL THEN
            SELECT driver_id, is_closed, COALESCE(status, 'open')
            INTO v_reg_driver_id, v_reg_closed, v_reg_status
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_closed, false) OR v_reg_status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            IF NOT v_is_admin AND v_reg_driver_id IS DISTINCT FROM v_actor_id THEN
                RAISE EXCEPTION 'Un vendeur/livreur ne peut encaisser que dans sa propre caisse ouverte.';
            END IF;
            v_cash_register_id := p_register_id;
        ELSE
            SELECT id INTO v_cash_register_id
            FROM public.cash_registers
            WHERE driver_id = v_actor_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;

            IF v_cash_register_id IS NULL AND v_is_admin THEN
                SELECT id INTO v_cash_register_id
                FROM public.cash_registers
                WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;

            IF v_cash_register_id IS NULL THEN
                RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour encaisser les espèces.';
            END IF;
        END IF;
    END IF;

    INSERT INTO public.transactions (
        id, category, party_id, party_type,
        total_amount, amount_paid, debt_before, debt_after,
        created_by, driver_id, source, notes, discount,
        payment_method, cash_register_id, client_request_id, created_at
    ) VALUES (
        v_tx_id, 'sale', p_customer_id, 'customer',
        v_net_total, v_invoice_paid, v_debt_before, v_invoice_debt_after,
        v_actor_id, v_actor_id, v_source, v_notes, v_discount,
        v_method, v_cash_register_id, v_req_id, NOW()
    );

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := (v_item->>'product_id')::UUID;
        SELECT id, name, brand, reference INTO v_prod FROM public.products WHERE id = v_prod_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Produit introuvable (%).', v_prod_id;
        END IF;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        v_unit_price := ROUND(COALESCE((v_item->>'unit_price')::NUMERIC, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);

        INSERT INTO public.transaction_items (
            id, transaction_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, discount_percent, total_price, created_at
        ) VALUES (
            gen_random_uuid(),
            v_tx_id,
            v_prod_id,
            v_prod.name,
            v_prod.brand,
            v_prod.reference,
            v_qty,
            v_unit_price,
            v_disc_pct,
            v_line_total,
            NOW()
        )
        RETURNING COALESCE(fifo_actual_cogs, 0) INTO v_item_cogs;

        v_total_cogs := ROUND(v_total_cogs + COALESCE(v_item_cogs, 0), 2);
    END LOOP;

    IF v_excess_paid > 0 THEN
        v_excess_tx_id := public._allocate_excess_payment_fifo(
            p_customer_id, 'customer', v_excess_paid, v_method, v_actor_id,
            v_cash_register_id, v_tx_id, v_doc_ref
        );
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'doc_ref', v_doc_ref,
        'subtotal', v_subtotal,
        'discount', v_discount,
        'total_amount', v_net_total,
        'amount_paid', v_paid,
        'invoice_amount_paid', v_invoice_paid,
        'excess_fifo_paid', v_excess_paid,
        'excess_payment_id', v_excess_tx_id,
        'debt_before', v_debt_before,
        'debt_after', v_final_debt_after,
        'total_fifo_cogs', CASE WHEN v_is_admin THEN v_total_cogs ELSE 0 END,
        'estimated_margin', CASE WHEN v_is_admin THEN ROUND(v_net_total - v_total_cogs, 2) ELSE 0 END
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.process_sale_transaction(uuid, jsonb, numeric, numeric, text, text, uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.process_sale_transaction(uuid, jsonb, numeric, numeric, text, text, uuid, text, text) TO authenticated, service_role;

-- 4. Restore 'Paiement Exclusif (PE)', parent_doc_ref, and 'order_delivery' in get_sales_history_workspace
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
    v_caller_role TEXT := 'admin';
    v_is_admin BOOLEAN := true;
    v_effective_driver_id UUID;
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
        SELECT role INTO v_caller_role
        FROM public.profiles
        WHERE id = v_caller
          AND COALESCE(is_active, true) = true;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
    END IF;

    v_effective_driver_id := CASE WHEN v_is_admin THEN p_driver_id ELSE v_caller END;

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
          AND (
              (v_is_admin AND (v_effective_driver_id IS NULL OR t.driver_id = v_effective_driver_id))
              OR (NOT v_is_admin AND (t.driver_id = v_caller OR t.created_by = v_caller))
          )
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
              OR (v_source = 'Facture Proforma' AND LOWER(COALESCE(t.source, '')) IN ('devis', 'proforma'))
              OR (v_source = 'Commande Mobile' AND LOWER(COALESCE(t.source, '')) IN ('order', 'mobile_order', 'order_delivery'))
              OR (v_source = 'Encaissement Manuel' AND LOWER(COALESCE(t.source, '')) = 'manual_payment')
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
                                'fifo_actual_cogs', CASE WHEN v_is_admin THEN ROUND(COALESCE(ti.fifo_actual_cogs, 0), 2) ELSE 0 END,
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
    WHERE (
        v_is_admin
        AND dr.role IN ('driver', 'admin')
        AND (
            dr.role = 'driver'
            OR EXISTS (
                SELECT 1 FROM public.transactions t_d
                WHERE t_d.driver_id = dr.id
                  AND t_d.category IN ('sale', 'sale_return', 'customer_payment')
            )
        )
    )
    OR (NOT v_is_admin AND dr.id = v_caller);

    RETURN jsonb_build_object(
        'summary', v_summary,
        'total_count', v_total_count,
        'tab_total_amount', v_tab_total_amount,
        'items', v_items,
        'drivers', v_drivers
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_sales_history_workspace(text, date, date, text, text, text, text, uuid, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_sales_history_workspace(text, date, date, text, text, text, text, uuid, integer, integer) TO authenticated, service_role;

-- 5. Restore 'Paiement Exclusif (PE)' and parent_doc_ref in get_purchase_history_workspace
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
    v_caller_role TEXT := 'admin';
    v_is_admin BOOLEAN := true;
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
        SELECT role INTO v_caller_role
        FROM public.profiles
        WHERE id = v_caller
          AND COALESCE(is_active, true) = true;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : droits vendeur ou administrateur requis.';
        END IF;
        v_is_admin := (v_caller_role = 'admin');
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
          AND (v_is_admin OR t.driver_id = v_caller OR t.created_by = v_caller)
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
                                'fifo_actual_cogs', CASE WHEN v_is_admin THEN ROUND(COALESCE(ti.fifo_actual_cogs, 0), 2) ELSE 0 END,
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

REVOKE ALL ON FUNCTION public.get_purchase_history_workspace(text, date, date, text, text, text, text, uuid, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_purchase_history_workspace(text, date, date, text, text, text, text, uuid, integer, integer) TO authenticated, service_role;

-- 6. Align get_profit_and_loss with get_comprehensive_financial_report
--    (include register_surpluses & register_shortages; keep _require_admin_caller)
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
BEGIN
    PERFORM public._require_admin_caller();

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
            'net_profit', v_net_profit
        )
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.get_profit_and_loss(date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_profit_and_loss(date, date) TO authenticated, service_role;

-- 7. Scoped SECURITY DEFINER RPC for Devis / Bons de Commande transaction_logs (Driver-safe)
CREATE OR REPLACE FUNCTION public.get_pre_order_logs(
    p_pre_order_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_po RECORD;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL AND NOT public._is_staff_caller() THEN
        RAISE EXCEPTION 'Accès refusé : personnel autorisé requis.';
    END IF;

    IF p_pre_order_id IS NULL THEN
        RETURN '[]'::jsonb;
    END IF;

    SELECT id, type, created_by, visible_to_drivers, converted_transaction_id
    INTO v_po
    FROM public.pre_orders
    WHERE id = p_pre_order_id;

    IF NOT FOUND THEN
        RETURN '[]'::jsonb;
    END IF;

    IF v_caller IS NOT NULL
       AND NOT public.can_user_access_pre_order(v_po.type, v_po.created_by, v_po.visible_to_drivers, 'SELECT') THEN
        RAISE EXCEPTION 'Accès refusé : document non autorisé.';
    END IF;

    RETURN COALESCE((
        SELECT jsonb_agg(
            jsonb_build_object(
                'id', tl.id,
                'transaction_id', tl.transaction_id,
                'pre_order_id', tl.pre_order_id,
                'user_id', tl.user_id,
                'action_type', tl.action_type,
                'old_status', tl.old_status,
                'new_status', tl.new_status,
                'reason', tl.reason,
                'created_at', tl.created_at,
                'user_name', COALESCE(NULLIF(BTRIM(p.name), ''), p.email, 'Système'),
                'user_role', COALESCE(p.role, '')
            )
            ORDER BY tl.created_at DESC
        )
        FROM public.transaction_logs tl
        LEFT JOIN public.profiles p ON p.id = tl.user_id
        WHERE tl.pre_order_id = p_pre_order_id
           OR (v_po.converted_transaction_id IS NOT NULL AND tl.transaction_id = v_po.converted_transaction_id)
    ), '[]'::jsonb);
END;
$function$;

REVOKE ALL ON FUNCTION public.get_pre_order_logs(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_pre_order_logs(uuid) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
