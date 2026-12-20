-- ============================================================================
-- Customer Mode Phase 2 (P0/P1):
-- 1. Filter deactivated drivers from new-order notifications
-- 2. Customer-scoped SELECT RLS on transactions & transaction_items (protecting fifo_actual_cogs)
-- 3. Persist wilaya_id & commune_id from signup metadata in handle_new_auth_user()
-- ============================================================================

-- 1. Exclude deactivated drivers (is_active = false) from new customer order pushes
CREATE OR REPLACE FUNCTION public.notify_drivers_on_new_order_fn()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_customer_name TEXT;
    v_driver RECORD;
    v_has_fn BOOLEAN := false;
    v_title TEXT;
    v_body TEXT;
    v_payload JSONB;
BEGIN
    IF COALESCE(NEW.status, '') <> 'pending' THEN
        RETURN NEW;
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'send_notification'
    ) INTO v_has_fn;

    IF NOT v_has_fn THEN
        RETURN NEW;
    END IF;

    SELECT COALESCE(NULLIF(TRIM(p.name), ''), 'Client')
    INTO v_customer_name
    FROM public.profiles p
    WHERE p.id = NEW.customer_id;

    v_customer_name := COALESCE(v_customer_name, 'Client');
    v_title := 'Nouvelle commande client';
    v_body := v_customer_name || ' — ' || ROUND(COALESCE(NEW.total_amount, 0), 2)::TEXT || ' DA';
    v_payload := jsonb_build_object(
        'order_id', NEW.id,
        'customer_id', NEW.customer_id,
        'type', 'new_customer_order'
    );

    FOR v_driver IN
        SELECT p.id
        FROM public.profiles p
        WHERE p.role = 'driver'
          AND COALESCE(p.is_active, true) = true
          AND (NEW.driver_id IS NULL OR p.id = NEW.driver_id)
    LOOP
        BEGIN
            PERFORM public.send_notification(
                user_id := v_driver.id,
                title   := v_title,
                body    := v_body,
                data    := v_payload
            );
        EXCEPTION WHEN OTHERS THEN
            RAISE WARNING 'notify_drivers_on_new_order_fn failed for driver %: %', v_driver.id, SQLERRM;
        END;
    END LOOP;

    RETURN NEW;
END;
$function$;

-- 2. Customer-scoped read RLS on transactions & transaction_items
-- Strictly restrict customer reads to their own sale, sale_return, and customer_payment rows,
-- and protect internal FIFO COGS (fifo_actual_cogs) from direct column reads.
DROP POLICY IF EXISTS "Customers can view own transactions" ON public.transactions;
CREATE POLICY "Customers can view own transactions"
    ON public.transactions
    FOR SELECT
    TO authenticated
    USING (
        party_id = (SELECT auth.uid())
        AND category IN ('sale', 'sale_return', 'customer_payment')
    );

DROP POLICY IF EXISTS "Customers can view items for own transactions" ON public.transaction_items;
CREATE POLICY "Customers can view items for own transactions"
    ON public.transaction_items
    FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1
            FROM public.transactions t
            WHERE t.id = transaction_items.transaction_id
              AND t.party_id = (SELECT auth.uid())
              AND t.category IN ('sale', 'sale_return', 'customer_payment')
        )
    );

REVOKE ALL ON public.transaction_items FROM PUBLIC, anon;
REVOKE SELECT ON public.transaction_items FROM authenticated;
GRANT INSERT, UPDATE, DELETE ON public.transaction_items TO authenticated;
GRANT SELECT (
    id,
    transaction_id,
    product_id,
    product_name,
    quantity,
    unit_price,
    total_price,
    discount_percent,
    product_brand,
    product_reference,
    created_at,
    returned_quantity,
    original_transaction_id,
    original_transaction_item_id
) ON public.transaction_items TO authenticated;

-- 3. Persist wilaya_id and commune_id on signup via handle_new_auth_user()
CREATE OR REPLACE FUNCTION public.handle_new_auth_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_email TEXT;
    v_name TEXT;
    v_phone TEXT;
    v_address TEXT;
    v_role TEXT;
    v_wilaya_id INTEGER;
    v_commune_id INTEGER;
BEGIN
    v_email := COALESCE(
        NULLIF(TRIM(NEW.email), ''),
        NULLIF(TRIM(NEW.raw_user_meta_data->>'email'), ''),
        ''
    );

    v_name := COALESCE(
        NULLIF(TRIM(NEW.raw_user_meta_data->>'full_name'), ''),
        NULLIF(TRIM(NEW.raw_user_meta_data->>'name'), ''),
        NULLIF(split_part(v_email, '@', 1), ''),
        NULLIF(TRIM(NEW.raw_user_meta_data->>'phone'), ''),
        NULLIF(TRIM(NEW.phone), ''),
        'Utilisateur'
    );

    v_phone := COALESCE(
        NULLIF(TRIM(NEW.raw_user_meta_data->>'phone'), ''),
        NULLIF(TRIM(NEW.phone), '')
    );

    v_address := NULLIF(TRIM(NEW.raw_user_meta_data->>'address'), '');

    v_wilaya_id := CASE
        WHEN NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data->>'wilaya_id', '')), '') ~ '^[0-9]+$'
        THEN (TRIM(NEW.raw_user_meta_data->>'wilaya_id'))::INTEGER
        ELSE NULL
    END;

    v_commune_id := CASE
        WHEN NULLIF(TRIM(COALESCE(NEW.raw_user_meta_data->>'commune_id', '')), '') ~ '^[0-9]+$'
        THEN (TRIM(NEW.raw_user_meta_data->>'commune_id'))::INTEGER
        ELSE NULL
    END;

    -- Prevent self-escalation via client-editable raw_user_meta_data:
    -- honor role only if explicitly stamped in server-only raw_app_meta_data,
    -- otherwise default to 'customer'.
    v_role := COALESCE(
        NULLIF(TRIM(NEW.raw_app_meta_data->>'role'), ''),
        'customer'
    );
    IF v_role NOT IN ('customer', 'driver', 'admin', 'supplier') THEN
        v_role := 'customer';
    END IF;

    INSERT INTO public.profiles (
        id, name, email, phone, address, wilaya_id, commune_id, role, created_at
    ) VALUES (
        NEW.id,
        v_name,
        v_email,
        v_phone,
        v_address,
        v_wilaya_id,
        v_commune_id,
        v_role,
        NOW()
    )
    ON CONFLICT (id) DO UPDATE
    SET email      = COALESCE(NULLIF(EXCLUDED.email, ''), public.profiles.email),
        name       = COALESCE(NULLIF(TRIM(EXCLUDED.name), ''), public.profiles.name),
        phone      = COALESCE(EXCLUDED.phone, public.profiles.phone),
        address    = COALESCE(EXCLUDED.address, public.profiles.address),
        wilaya_id  = COALESCE(EXCLUDED.wilaya_id, public.profiles.wilaya_id),
        commune_id = COALESCE(EXCLUDED.commune_id, public.profiles.commune_id);

    RETURN NEW;
END;
$function$;
