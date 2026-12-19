-- Fix: avoid reading v_existing.status when p_pre_order_id IS NULL (unassigned RECORD error 55000)
CREATE OR REPLACE FUNCTION public.save_pre_order_atomic(
    p_pre_order_id uuid DEFAULT NULL::uuid,
    p_type text DEFAULT 'devis'::text,
    p_party_id uuid DEFAULT NULL::uuid,
    p_discount numeric DEFAULT 0,
    p_valid_until date DEFAULT NULL::date,
    p_notes text DEFAULT NULL::text,
    p_items jsonb DEFAULT '[]'::jsonb,
    p_status text DEFAULT NULL::text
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
    v_type TEXT;
    v_expected_role TEXT;
    v_prefix TEXT;

    v_party RECORD;
    v_existing RECORD;
    v_doc_id UUID;
    v_old_status TEXT := 'NEW';
    v_final_status TEXT;
    v_valid_ts TIMESTAMPTZ := NULL;
    v_notes TEXT;

    v_item JSONB;
    v_prod RECORD;
    v_prod_id UUID;
    v_qty INT;
    v_unit_price NUMERIC(15,2);
    v_disc_pct NUMERIC(15,2);
    v_line_total NUMERIC(15,2);

    v_subtotal NUMERIC(15,2) := 0;
    v_discount NUMERIC(15,2);
    v_net_total NUMERIC(15,2);
    v_action TEXT;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT role INTO v_caller_role FROM public.profiles WHERE id = v_caller;
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('admin', 'driver') THEN
            RAISE EXCEPTION 'Accès refusé : utilisateur non autorisé.';
        END IF;
        v_actor_id := v_caller;
    ELSE
        SELECT id INTO v_actor_id FROM public.profiles WHERE role = 'admin' ORDER BY created_at ASC LIMIT 1;
    END IF;

    v_type := LOWER(COALESCE(BTRIM(p_type), 'devis'));
    IF v_type NOT IN ('devis', 'bon_commande') THEN
        RAISE EXCEPTION 'Type invalide (%) : attendu devis ou bon_commande.', v_type;
    END IF;

    v_expected_role := CASE WHEN v_type = 'devis' THEN 'customer' ELSE 'supplier' END;
    v_prefix := CASE WHEN v_type = 'devis' THEN '#PRO-' ELSE '#BC-' END;

    IF p_party_id IS NULL THEN
        RAISE EXCEPTION 'Veuillez sélectionner un %.', CASE WHEN v_type = 'devis' THEN 'client' ELSE 'fournisseur' END;
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Le document doit contenir au moins un article.';
    END IF;

    -- Lock and verify target party role strictly matches module
    SELECT id, name, role
    INTO v_party
    FROM public.profiles
    WHERE id = p_party_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Tiers introuvable.';
    END IF;
    IF v_party.role IS DISTINCT FROM v_expected_role THEN
        RAISE EXCEPTION 'Isolation métier : le profil "%" (%) ne correspond pas à ce module (% requis).',
            COALESCE(v_party.name, ''), v_party.role, v_expected_role;
    END IF;

    -- Pre-validate lines and compute totals
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        IF NULLIF(v_item->>'product_id', '') IS NULL THEN
            RAISE EXCEPTION 'Ligne invalide : product_id manquant.';
        END IF;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        IF v_qty <= 0 THEN
            RAISE EXCEPTION 'La quantité de chaque article doit être un entier positif.';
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
    v_notes := NULLIF(BTRIM(COALESCE(p_notes, '')), '');

    IF p_valid_until IS NOT NULL THEN
        v_valid_ts := (p_valid_until::TIMESTAMP AT TIME ZONE 'Africa/Algiers');
    END IF;

    IF p_pre_order_id IS NOT NULL THEN
        SELECT * INTO v_existing
        FROM public.pre_orders
        WHERE id = p_pre_order_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Document introuvable pour mise à jour.';
        END IF;
        IF v_existing.type IS DISTINCT FROM v_type THEN
            RAISE EXCEPTION 'Isolation métier : impossible de modifier un document "%" depuis ce module "%".', v_existing.type, v_type;
        END IF;
        IF v_existing.status = 'Converti' OR v_existing.converted_transaction_id IS NOT NULL THEN
            RAISE EXCEPTION 'Un document déjà converti ne peut pas être modifié directement. Utilisez Retour en Brouillon.';
        END IF;

        v_old_status := COALESCE(v_existing.status, 'Brouillon');
        v_final_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), v_existing.status, 'Brouillon');
        IF v_final_status NOT IN ('Brouillon', 'Envoyé', 'Confirmé', 'Refusé', 'Annulé') THEN
            RAISE EXCEPTION 'Statut non autorisé lors de l''édition : %.', v_final_status;
        END IF;

        UPDATE public.pre_orders
        SET party_id = p_party_id,
            party_type = v_expected_role,
            status = v_final_status,
            total_amount = v_net_total,
            discount = v_discount,
            notes = v_notes,
            valid_until = v_valid_ts
        WHERE id = p_pre_order_id;

        DELETE FROM public.pre_order_items
        WHERE pre_order_id = p_pre_order_id;

        v_doc_id := p_pre_order_id;
        v_action := 'UPDATED';
    ELSE
        v_doc_id := gen_random_uuid();
        v_old_status := 'NEW';
        v_final_status := COALESCE(NULLIF(BTRIM(COALESCE(p_status, '')), ''), 'Brouillon');
        IF v_final_status NOT IN ('Brouillon', 'Envoyé', 'Confirmé') THEN
            v_final_status := 'Brouillon';
        END IF;

        INSERT INTO public.pre_orders (
            id, type, party_id, party_type, status,
            total_amount, discount, notes, valid_until,
            created_at, created_by
        ) VALUES (
            v_doc_id, v_type, p_party_id, v_expected_role, v_final_status,
            v_net_total, v_discount, v_notes, v_valid_ts,
            NOW(), v_actor_id
        );

        v_action := 'CREATED';
    END IF;

    -- Re-insert authoritative product line items
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := (v_item->>'product_id')::UUID;
        SELECT id, name, brand, reference
        INTO v_prod
        FROM public.products
        WHERE id = v_prod_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Produit introuvable (%).', v_prod_id;
        END IF;

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0)::INT;
        v_unit_price := ROUND(COALESCE((v_item->>'unit_price')::NUMERIC, 0), 2);
        v_disc_pct := ROUND(GREATEST(0, LEAST(COALESCE((v_item->>'discount_percent')::NUMERIC, 0), 100)), 2);
        v_line_total := ROUND(v_qty * v_unit_price * (1.0 - v_disc_pct / 100.0), 2);

        INSERT INTO public.pre_order_items (
            id, pre_order_id, product_id, product_name, product_brand, product_reference,
            quantity, unit_price, discount_percent, total_price
        ) VALUES (
            gen_random_uuid(),
            v_doc_id,
            v_prod_id,
            v_prod.name,
            v_prod.brand,
            v_prod.reference,
            v_qty,
            v_unit_price,
            v_disc_pct,
            v_line_total
        );
    END LOOP;

    INSERT INTO public.transaction_logs (
        pre_order_id, user_id, action_type, old_status, new_status, reason, metadata
    ) VALUES (
        v_doc_id,
        v_actor_id,
        v_action,
        v_old_status,
        v_final_status,
        'Enregistrement document ' || v_type,
        jsonb_build_object('total_amount', v_net_total, 'discount', v_discount, 'items_count', jsonb_array_length(p_items))
    );

    RETURN jsonb_build_object(
        'success', true,
        'id', v_doc_id,
        'doc_ref', v_prefix || UPPER(LEFT(REPLACE(v_doc_id::text, '-', ''), 8)),
        'type', v_type,
        'status', v_final_status,
        'total_amount', v_net_total,
        'discount', v_discount
    );
END;
$function$;
