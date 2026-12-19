-- ============================================================================
-- Executive Overhaul: Factures Proforma (Clients) & Bons de Commande (Fournisseurs)
-- 1. Enforce strict type <-> party_type <-> profiles.role isolation via trigger + constraint.
-- 2. Add get_pre_orders_workspace(...) single-round-trip workspace RPC (#PRO- / #BC-).
-- 3. Add save_pre_order_atomic(...) ACID create/update RPC (never loses line items).
-- 4. Add convert_pre_order_atomic(...) ACID conversion RPC preserving global discount,
--    source, driver_id, FIFO prorating, real-time debt, and optional immediate payment.
-- 5. Separate reserved client proformas ('devis') from incoming supplier purchase orders
--    ('bon_commande') inside get_product_stock_card(...).
-- ============================================================================

CREATE INDEX IF NOT EXISTS idx_pre_orders_type_created
    ON public.pre_orders (type, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_pre_orders_party_id
    ON public.pre_orders (party_id);

CREATE INDEX IF NOT EXISTS idx_pre_order_items_pre_order_id
    ON public.pre_order_items (pre_order_id);

-- Enforce strict client/supplier isolation at DB level
CREATE OR REPLACE FUNCTION public.enforce_pre_order_party_isolation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_profile_role TEXT;
BEGIN
    IF NEW.type IN ('devis', 'avoir_client') THEN
        IF NEW.party_type IS DISTINCT FROM 'customer' THEN
            RAISE EXCEPTION 'Isolation métier violée : le document de type "%" doit être lié à un client (party_type = customer).', NEW.type;
        END IF;
    ELSIF NEW.type IN ('bon_commande', 'avoir_fournisseur') THEN
        IF NEW.party_type IS DISTINCT FROM 'supplier' THEN
            RAISE EXCEPTION 'Isolation métier violée : le document de type "%" doit être lié à un fournisseur (party_type = supplier).', NEW.type;
        END IF;
    END IF;

    SELECT role INTO v_profile_role
    FROM public.profiles
    WHERE id = NEW.party_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Tiers introuvable (%).', NEW.party_id;
    END IF;

    IF v_profile_role IS DISTINCT FROM NEW.party_type THEN
        RAISE EXCEPTION 'Isolation métier violée : le tiers sélectionné a le rôle "%" alors que "%" est requis pour ce module.', v_profile_role, NEW.party_type;
    END IF;

    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_enforce_pre_order_party_isolation ON public.pre_orders;
CREATE TRIGGER trg_enforce_pre_order_party_isolation
    BEFORE INSERT OR UPDATE OF type, party_id, party_type
    ON public.pre_orders
    FOR EACH ROW
    EXECUTE FUNCTION public.enforce_pre_order_party_isolation();

-- Add CHECK constraint without breaking if legacy anomalous rows existed first
DO $$
BEGIN
    ALTER TABLE public.pre_orders DROP CONSTRAINT IF EXISTS pre_orders_type_party_isolation_chk;
    ALTER TABLE public.pre_orders
        ADD CONSTRAINT pre_orders_type_party_isolation_chk
        CHECK (
            (type IN ('devis', 'avoir_client') AND party_type = 'customer')
            OR (type IN ('bon_commande', 'avoir_fournisseur') AND party_type = 'supplier')
        ) NOT VALID;
    BEGIN
        ALTER TABLE public.pre_orders VALIDATE CONSTRAINT pre_orders_type_party_isolation_chk;
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'pre_orders_type_party_isolation_chk left NOT VALID for legacy rows: %', SQLERRM;
    END;
END $$;

-- ============================================================================
-- Workspace RPC: Single-round-trip query for Devis (Clients) or Bons de Commande (Fournisseurs)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.get_pre_orders_workspace(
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
    v_today_dz DATE := (NOW() AT TIME ZONE 'Africa/Algiers')::DATE;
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
    v_products JSONB := '[]'::jsonb;
    v_open_registers JSONB := '[]'::jsonb;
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

    v_type := LOWER(COALESCE(BTRIM(p_type), 'devis'));
    IF v_type NOT IN ('devis', 'bon_commande') THEN
        RAISE EXCEPTION 'Type de document invalide : %. Attendu devis ou bon_commande.', v_type;
    END IF;

    v_expected_role := CASE WHEN v_type = 'devis' THEN 'customer' ELSE 'supplier' END;
    v_prefix := CASE WHEN v_type = 'devis' THEN '#PRO-' ELSE '#BC-' END;
    v_tx_prefix := CASE WHEN v_type = 'devis' THEN '#FAC-' ELSE '#ACH-' END;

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
            po.valid_until,
            po.converted_transaction_id,
            po.created_at,
            po.created_by,
            v_prefix || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8)) AS doc_ref,
            COALESCE(p.name, 'Inconnu') AS party_name,
            COALESCE(p.phone, '') AS party_phone,
            COALESCE(w.wilaya_name_latin, '') AS party_wilaya,
            ROUND(COALESCE(p.total_debt, 0), 2) AS party_debt,
            COALESCE(cb.name, 'Système') AS created_by_name,
            CASE
                WHEN po.converted_transaction_id IS NOT NULL
                    THEN v_tx_prefix || UPPER(LEFT(REPLACE(po.converted_transaction_id::text, '-', ''), 8))
                ELSE NULL
            END AS converted_doc_ref,
            ROUND(COALESCE(tx.amount_paid, 0), 2) AS converted_amount_paid,
            COALESCE(tx.is_cancelled, false) AS converted_is_cancelled,
            (
                po.valid_until IS NOT NULL
                AND (po.valid_until AT TIME ZONE 'Africa/Algiers')::DATE < v_today_dz
                AND po.status IN ('Brouillon', 'Envoyé', 'Confirmé')
            ) AS is_expired,
            COALESCE((
                SELECT COUNT(*)::INT
                FROM public.pre_order_items cnt_i
                WHERE cnt_i.pre_order_id = po.id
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
              OR ('#' || UPPER(LEFT(REPLACE(po.id::text, '-', ''), 8))) ILIKE '%' || v_search || '%'
              OR COALESCE(p.name, '') ILIKE '%' || v_search || '%'
              OR COALESCE(p.phone, '') ILIKE '%' || v_search || '%'
              OR COALESCE(po.notes, '') ILIKE '%' || v_search || '%'
              OR EXISTS (
                  SELECT 1 FROM public.pre_order_items si
                  WHERE si.pre_order_id = po.id
                    AND (
                        COALESCE(si.product_name, '') ILIKE '%' || v_search || '%'
                        OR COALESCE(si.product_reference, '') ILIKE '%' || v_search || '%'
                    )
              )
          )
    ),
    status_filtered AS (
        SELECT *
        FROM base_filtered bf
        WHERE v_status = 'Tous'
           OR (v_status = 'Expirés' AND bf.is_expired)
           OR (v_status = 'En attente' AND bf.status IN ('Brouillon', 'Envoyé', 'Confirmé'))
           OR bf.status = v_status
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
                'open_count', COUNT(*) FILTER (WHERE status IN ('Brouillon', 'Envoyé', 'Confirmé')),
                'open_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status IN ('Brouillon', 'Envoyé', 'Confirmé')), 0), 2),
                'confirmed_count', COUNT(*) FILTER (WHERE status = 'Confirmé'),
                'confirmed_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Confirmé'), 0), 2),
                'converted_count', COUNT(*) FILTER (WHERE status = 'Converti'),
                'converted_amount', ROUND(COALESCE(SUM(total_amount) FILTER (WHERE status = 'Converti'), 0), 2),
                'expired_count', COUNT(*) FILTER (WHERE is_expired),
                'cancelled_refused_count', COUNT(*) FILTER (WHERE status IN ('Refusé', 'Annulé')),
                'conversion_rate', CASE
                    WHEN COUNT(*) FILTER (WHERE status NOT IN ('Refusé', 'Annulé')) > 0 THEN
                        ROUND(
                            (COUNT(*) FILTER (WHERE status = 'Converti')::NUMERIC * 100.0)
                            / COUNT(*) FILTER (WHERE status NOT IN ('Refusé', 'Annulé')),
                            1
                        )
                    ELSE 0
                END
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
                    'valid_until', p.valid_until,
                    'converted_transaction_id', p.converted_transaction_id,
                    'created_at', p.created_at,
                    'created_by', p.created_by,
                    'doc_ref', p.doc_ref,
                    'party_name', p.party_name,
                    'party_phone', p.party_phone,
                    'party_wilaya', p.party_wilaya,
                    'party_debt', p.party_debt,
                    'created_by_name', p.created_by_name,
                    'converted_doc_ref', p.converted_doc_ref,
                    'converted_amount_paid', p.converted_amount_paid,
                    'converted_is_cancelled', p.converted_is_cancelled,
                    'is_expired', p.is_expired,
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
                                'total_price', ROUND(COALESCE(poi.total_price, 0), 2)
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
            'commune_id', p.commune_id,
            'wilaya_name', COALESCE(w.wilaya_name_latin, ''),
            'total_debt', ROUND(COALESCE(p.total_debt, 0), 2),
            'contact_name', p.contact_name,
            'rc', p.rc,
            'nif', p.nif,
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
            'id', pr.id,
            'name', pr.name,
            'reference', pr.reference,
            'barcode', pr.barcode,
            'brand', pr.brand,
            'category_id', pr.category_id,
            'category_name', COALESCE(c.name, '-'),
            'pieces_per_carton', COALESCE(pr.pieces_per_carton, 1),
            'buying_price', ROUND(COALESCE(pr.buying_price, 0), 2),
            'price_per_unit', ROUND(COALESCE(pr.price_per_unit, 0), 2),
            'price_per_carton', ROUND(COALESCE(pr.price_per_carton, 0), 2),
            'stock_actuel', COALESCE(pr.stock_actuel, 0),
            'stock_minimum', COALESCE(pr.stock_minimum, 10),
            'is_active', COALESCE(pr.is_active, true)
        )
        ORDER BY LOWER(COALESCE(pr.name, '')) ASC, pr.created_at ASC
    ), '[]'::jsonb)
    INTO v_products
    FROM public.products pr
    LEFT JOIN public.categories c ON c.id = pr.category_id
    WHERE COALESCE(pr.is_active, true) = true;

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
        'products', v_products,
        'open_registers', v_open_registers
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_pre_orders_workspace(text, text, date, date, text, uuid, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_pre_orders_workspace(text, text, date, date, text, uuid, integer, integer) TO service_role;

-- ============================================================================
-- Save RPC: Atomic create or update of pre-order + items (strictly isolated)
-- ============================================================================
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
        COALESCE(v_existing.status, 'NEW'),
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

GRANT EXECUTE ON FUNCTION public.save_pre_order_atomic(uuid, text, uuid, numeric, date, text, jsonb, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.save_pre_order_atomic(uuid, text, uuid, numeric, date, text, jsonb, text) TO service_role;

-- ============================================================================
-- Convert RPC: Atomic ACID conversion from Proforma ('devis') -> Sale
--              or Purchase Order ('bon_commande') -> Purchase
-- ============================================================================
CREATE OR REPLACE FUNCTION public.convert_pre_order_atomic(
    p_pre_order_id uuid,
    p_amount_paid numeric DEFAULT 0,
    p_payment_method text DEFAULT 'Espèces'::text,
    p_register_id uuid DEFAULT NULL::uuid,
    p_notes text DEFAULT NULL::text,
    p_allow_refused_or_cancelled boolean DEFAULT false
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

    v_po RECORD;
    v_party RECORD;
    v_expected_role TEXT;
    v_tx_category TEXT;
    v_doc_prefix TEXT;
    v_tx_prefix TEXT;
    v_tx_id UUID := gen_random_uuid();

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
    v_method TEXT;
    v_final_notes TEXT;

    v_debt_before NUMERIC(15,2);
    v_remaining_debt NUMERIC(15,2);
    v_debt_after NUMERIC(15,2);

    v_cash_register_id UUID := NULL;
    v_reg_closed BOOLEAN;
    v_reg_status TEXT;
    v_reg_balance NUMERIC(15,2);
    v_items_count INT := 0;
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

    IF p_pre_order_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant document requis.';
    END IF;

    -- Lock pre_order row first to prevent double conversion
    SELECT * INTO v_po
    FROM public.pre_orders
    WHERE id = p_pre_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Document introuvable.';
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

    -- Lock party row (Global Lock Hierarchy: profiles -> products -> cash_registers)
    SELECT id, name, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_party
    FROM public.profiles
    WHERE id = v_po.party_id
    FOR UPDATE;

    IF NOT FOUND OR v_party.role IS DISTINCT FROM v_expected_role THEN
        RAISE EXCEPTION 'Isolation métier : tiers introuvable ou rôle incohérent (% requis).', v_expected_role;
    END IF;

    -- Lock referenced products in deterministic UUID order & calculate authoritative subtotal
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
    v_debt_after := ROUND(v_debt_before + (v_net_total - v_paid), 2);

    v_method := CASE
        WHEN v_paid <= 0 THEN COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Non spécifié')
        ELSE COALESCE(NULLIF(BTRIM(COALESCE(p_payment_method, '')), ''), 'Espèces')
    END;

    -- Lock target open cash register if cash movement is required
    IF v_paid > 0 AND v_method IN ('Espèces', 'cash') THEN
        IF p_register_id IS NOT NULL THEN
            SELECT is_closed, COALESCE(status, 'open'), ROUND(COALESCE(current_balance, 0), 2)
            INTO v_reg_closed, v_reg_status, v_reg_balance
            FROM public.cash_registers
            WHERE id = p_register_id
            FOR UPDATE;

            IF NOT FOUND OR COALESCE(v_reg_closed, false) OR v_reg_status != 'open' THEN
                RAISE EXCEPTION 'La caisse sélectionnée est clôturée ou introuvable.';
            END IF;
            v_cash_register_id := p_register_id;
        ELSE
            SELECT id, ROUND(COALESCE(current_balance, 0), 2)
            INTO v_cash_register_id, v_reg_balance
            FROM public.cash_registers
            WHERE driver_id = v_actor_id AND is_closed = false AND COALESCE(status, 'open') = 'open'
            ORDER BY date DESC, created_at DESC
            LIMIT 1
            FOR UPDATE;

            IF v_cash_register_id IS NULL THEN
                SELECT id, ROUND(COALESCE(current_balance, 0), 2)
                INTO v_cash_register_id, v_reg_balance
                FROM public.cash_registers
                WHERE type = 'admin' AND is_closed = false AND COALESCE(status, 'open') = 'open'
                ORDER BY created_at ASC
                LIMIT 1
                FOR UPDATE;
            END IF;

            IF v_cash_register_id IS NULL THEN
                RAISE EXCEPTION 'Aucune caisse ouverte trouvée pour régler/encaisser en espèces.';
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

    -- Insert transaction header (preserving discount, source, driver_id)
    INSERT INTO public.transactions (
        id, category, party_id, party_type,
        total_amount, amount_paid, debt_before, debt_after,
        created_by, driver_id, source, notes, discount,
        payment_method, cash_register_id, created_at
    ) VALUES (
        v_tx_id, v_tx_category, v_po.party_id, v_expected_role,
        v_net_total, v_paid, v_debt_before, v_debt_after,
        v_actor_id, v_actor_id, v_po.type, v_final_notes, v_discount,
        v_method, v_cash_register_id, NOW()
    );

    -- Insert transaction line items (triggers FIFO sale or FIFO purchase)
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
            'payment_method', v_method,
            'register_id', v_cash_register_id
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'transaction_id', v_tx_id,
        'doc_ref', v_doc_prefix || UPPER(LEFT(REPLACE(p_pre_order_id::text, '-', ''), 8)),
        'tx_doc_ref', v_tx_prefix || UPPER(LEFT(REPLACE(v_tx_id::text, '-', ''), 8)),
        'category', v_tx_category,
        'total_amount', v_net_total,
        'discount', v_discount,
        'amount_paid', v_paid,
        'debt_before', v_debt_before,
        'debt_after', v_debt_after
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.convert_pre_order_atomic(uuid, numeric, text, uuid, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.convert_pre_order_atomic(uuid, numeric, text, uuid, text, boolean) TO service_role;

-- ============================================================================
-- Update get_product_stock_card to cleanly separate client reserved proformas ('devis')
-- from incoming supplier purchase orders ('bon_commande')
-- ============================================================================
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
    v_incoming_po_qty NUMERIC(15,2) := 0;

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

    -- 3. Pending reservations (client orders & unconverted confirmed proformas 'devis')
    --    strictly separated from incoming supplier purchase orders ('bon_commande')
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
      AND po.type = 'devis'
      AND po.status IN ('Confirmé', 'Validé')
      AND po.converted_transaction_id IS NULL;

    SELECT ROUND(COALESCE(SUM(COALESCE(poi.quantity, 0)), 0), 2)
    INTO v_incoming_po_qty
    FROM public.pre_order_items poi
    JOIN public.pre_orders po ON po.id = poi.pre_order_id
    WHERE poi.product_id = p_product_id
      AND po.type = 'bon_commande'
      AND po.status IN ('Envoyé', 'Confirmé')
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
            COALESCE(NULLIF(BTRIM(t.source), ''), t.category) AS source,
            CASE
                WHEN t.category = 'purchase' THEN '#ACH-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                WHEN t.category = 'sale' THEN '#FAC-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                WHEN t.category = 'sale_return' THEN '#AVR-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                WHEN t.category = 'purchase_return' THEN '#AVF-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                WHEN t.source = 'inventory' THEN '#AJU-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
                ELSE '#OP-' || UPPER(SUBSTRING(t.id::text FROM 1 FOR 8))
            END AS doc_ref,
            CASE
                WHEN t.category = 'purchase' THEN 'Achat'
                WHEN t.category = 'sale' THEN 'Vente'
                WHEN t.category = 'sale_return' THEN 'Avoir Client'
                WHEN t.category = 'purchase_return' THEN 'Avoir Fournisseur'
                WHEN t.category = 'income' AND t.source = 'inventory' THEN 'Ajustement (+)'
                WHEN t.category = 'expense' AND t.source = 'inventory' THEN 'Ajustement (-)'
                ELSE COALESCE(t.category, 'Mouvement')
            END AS movement_type,
            CASE
                WHEN t.category IN ('purchase', 'sale_return') OR (t.category = 'income' AND t.source = 'inventory')
                    THEN 'IN'
                ELSE 'OUT'
            END AS direction,
            COALESCE(
                NULLIF(BTRIM(p.name), ''),
                CASE WHEN t.source = 'inventory' THEN 'Ajustement Inventaire' ELSE '-' END
            ) AS party_name,
            COALESCE(NULLIF(BTRIM(d.name), ''), NULLIF(BTRIM(cb.name), ''), 'Système') AS operator_name,
            COALESCE(ti.quantity, 0)::numeric AS raw_qty,
            CASE
                WHEN t.category IN ('purchase', 'sale_return') OR (t.category = 'income' AND t.source = 'inventory')
                    THEN COALESCE(ti.quantity, 0)::numeric
                ELSE -COALESCE(ti.quantity, 0)::numeric
            END AS signed_qty,
            CASE
                WHEN COALESCE(t.is_cancelled, false) THEN 0::numeric
                WHEN t.category IN ('purchase', 'sale_return') OR (t.category = 'income' AND t.source = 'inventory')
                    THEN COALESCE(ti.quantity, 0)::numeric
                ELSE -COALESCE(ti.quantity, 0)::numeric
            END AS active_delta_qty,
            ROUND(COALESCE(ti.unit_price, 0), 2) AS unit_price,
            ROUND(COALESCE(ti.discount_percent, 0), 2) AS discount_percent,
            ROUND(COALESCE(ti.total_price, COALESCE(ti.quantity, 0) * COALESCE(ti.unit_price, 0)), 2) AS line_total,
            CASE
                WHEN t.category IN ('sale', 'sale_return') THEN ROUND(COALESCE(ti.fifo_actual_cogs, 0), 2)
                ELSE ROUND(COALESCE(ti.unit_price, 0) * COALESCE(ti.quantity, 0), 2)
            END AS fifo_cost,
            CASE
                WHEN t.category = 'sale' THEN
                    ROUND(COALESCE(ti.total_price, 0) - COALESCE(ti.fifo_actual_cogs, 0), 2)
                WHEN t.category = 'sale_return' THEN
                    ROUND(-(COALESCE(ti.total_price, 0) - COALESCE(ti.fifo_actual_cogs, 0)), 2)
                ELSE NULL::NUMERIC(15,2)
            END AS margin_amount,
            t.payment_method,
            t.notes,
            t.cancellation_reason
        FROM public.transaction_items ti
        JOIN public.transactions t ON t.id = ti.transaction_id
        LEFT JOIN public.profiles p ON p.id = t.party_id
        LEFT JOIN public.profiles d ON d.id = t.driver_id
        LEFT JOIN public.profiles cb ON cb.id = t.created_by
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
        FROM with_running wr
        WHERE (p_include_cancelled OR NOT wr.is_cancelled)
          AND (v_utc_start IS NULL OR wr.created_at >= v_utc_start)
          AND (v_utc_end IS NULL OR wr.created_at < v_utc_end)
          AND (
              v_type = 'Tous'
              OR (v_type = 'Entrées' AND wr.direction = 'IN')
              OR (v_type = 'Sorties' AND wr.direction = 'OUT')
              OR (v_type = 'Ventes' AND wr.category = 'sale')
              OR (v_type = 'Achats' AND wr.category = 'purchase')
              OR (v_type = 'Avoirs' AND wr.category IN ('sale_return', 'purchase_return'))
              OR (v_type = 'Ajustements' AND wr.source = 'inventory')
          )
          AND (
              v_search IS NULL
              OR wr.doc_ref ILIKE '%' || v_search || '%'
              OR wr.tx_id::text ILIKE '%' || v_search || '%'
              OR wr.party_name ILIKE '%' || v_search || '%'
              OR wr.operator_name ILIKE '%' || v_search || '%'
              OR COALESCE(wr.notes, '') ILIKE '%' || v_search || '%'
              OR wr.movement_type ILIKE '%' || v_search || '%'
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
                'total_in_qty', ROUND(COALESCE(SUM(raw_qty) FILTER (WHERE NOT is_cancelled AND direction = 'IN'), 0), 2),
                'in_ops_count', COUNT(*) FILTER (WHERE NOT is_cancelled AND direction = 'IN'),
                'total_out_qty', ROUND(COALESCE(SUM(raw_qty) FILTER (WHERE NOT is_cancelled AND direction = 'OUT'), 0), 2),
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
                'incoming_purchase_orders_qty', v_incoming_po_qty,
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
