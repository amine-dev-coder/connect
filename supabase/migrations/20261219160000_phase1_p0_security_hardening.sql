-- ============================================================================
-- Migration: Phase 1 — P0 Database & Auth Security Hardening
-- Fixes:
--   1. Non-recursive role helpers (_caller_role, _is_admin_caller, _is_staff_caller).
--   2. Harden public.profiles: revoke anon, enforce strict SELECT/INSERT/UPDATE RLS,
--      and add BEFORE INSERT/UPDATE trigger blocking non-admin edits to role/total_debt.
--   3. Harden all remaining public views (security_invoker = true, REVOKE PUBLIC/anon).
--   4. Revoke PUBLIC/anon table privileges across public tables, enable RLS on
--      return_deficit_absorptions, wilayas, communes, and tighten transaction_items
--      & transaction_logs RLS policies.
--   5. Restore _require_admin_caller() on cancel_sale_transaction & Admin BI/legacy
--      mutator RPCs, enforce driver/admin ownership in transfer_cash_between_registers,
--      inject staff guards where missing, set search_path on all SECURITY DEFINER
--      functions, and REVOKE PUBLIC/anon EXECUTE across all non-trigger public RPCs.
-- ============================================================================

-- 1. Non-recursive SECURITY DEFINER role helpers (safe inside profiles RLS)
CREATE OR REPLACE FUNCTION public._caller_role()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
    SELECT role FROM public.profiles WHERE id = (SELECT auth.uid());
$function$;

CREATE OR REPLACE FUNCTION public._is_admin_caller()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
    SELECT COALESCE(public._caller_role() = 'admin', false);
$function$;

CREATE OR REPLACE FUNCTION public._is_staff_caller()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
    SELECT COALESCE(public._caller_role() IN ('admin', 'driver'), false);
$function$;

-- 2. Protect public.profiles against anon reads & self-promotion / debt tampering
REVOKE ALL ON TABLE public.profiles FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.profiles TO authenticated, service_role;

DROP POLICY IF EXISTS "Profiles are viewable by everyone" ON public.profiles;
DROP POLICY IF EXISTS "Users can update own profile" ON public.profiles;
DROP POLICY IF EXISTS "Users and Drivers can update profiles." ON public.profiles;
DROP POLICY IF EXISTS "Users and Drivers can insert profiles." ON public.profiles;
DROP POLICY IF EXISTS "Users view own profile or staff view profiles" ON public.profiles;
DROP POLICY IF EXISTS "Authenticated insert own or party profiles" ON public.profiles;
DROP POLICY IF EXISTS "Authenticated update own or party profiles" ON public.profiles;

CREATE POLICY "Users view own profile or staff view profiles"
    ON public.profiles FOR SELECT
    TO authenticated
    USING ((auth.uid() = id) OR public._is_staff_caller());

CREATE POLICY "Authenticated insert own or party profiles"
    ON public.profiles FOR INSERT
    TO authenticated
    WITH CHECK (
        public._is_admin_caller()
        OR (public._is_staff_caller() AND COALESCE(role, 'customer') IN ('customer', 'supplier'))
        OR (auth.uid() = id AND COALESCE(role, 'customer') = 'customer' AND COALESCE(total_debt, 0) = 0)
    );

CREATE POLICY "Authenticated update own or party profiles"
    ON public.profiles FOR UPDATE
    TO authenticated
    USING (
        public._is_admin_caller()
        OR (public._is_staff_caller() AND COALESCE(role, 'customer') IN ('customer', 'supplier'))
        OR (auth.uid() = id)
    )
    WITH CHECK (
        public._is_admin_caller()
        OR (public._is_staff_caller() AND COALESCE(role, 'customer') IN ('customer', 'supplier'))
        OR (auth.uid() = id)
    );

CREATE OR REPLACE FUNCTION public.trg_protect_profiles_sensitive_cols_fn()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $function$
BEGIN
    -- Only enforce when called directly via PostgREST JWT roles (`authenticated` / `anon`).
    -- SECURITY DEFINER RPCs/triggers run as `postgres` owner and bypass safely.
    IF current_user IN ('authenticated', 'anon') THEN
        IF TG_OP = 'INSERT' THEN
            IF NOT public._is_admin_caller() THEN
                IF NOT public._is_staff_caller() OR COALESCE(NEW.role, 'customer') NOT IN ('customer', 'supplier') THEN
                    NEW.role := 'customer';
                END IF;
                NEW.total_debt := 0;
            END IF;
        ELSIF TG_OP = 'UPDATE' THEN
            IF NOT public._is_admin_caller() THEN
                IF NEW.role IS DISTINCT FROM OLD.role THEN
                    RAISE EXCEPTION 'Accès refusé : modification du rôle interdite.';
                END IF;
                IF NEW.total_debt IS DISTINCT FROM OLD.total_debt THEN
                    RAISE EXCEPTION 'Accès refusé : modification directe du solde interdite.';
                END IF;
            END IF;
        END IF;
    END IF;
    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_protect_profiles_sensitive_cols ON public.profiles;
CREATE TRIGGER trg_protect_profiles_sensitive_cols
    BEFORE INSERT OR UPDATE ON public.profiles
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_protect_profiles_sensitive_cols_fn();

-- 3. Harden all remaining public views (security_invoker + revoke PUBLIC/anon)
ALTER VIEW public.v_daily_fifo_profit SET (security_invoker = true);
ALTER VIEW public.sheet_purchases_view SET (security_invoker = true);
ALTER VIEW public.transaction_gross_revenue SET (security_invoker = true);
ALTER VIEW public.view_expense_details SET (security_invoker = true);
ALTER VIEW public.view_open_registers_balances SET (security_invoker = true);
ALTER VIEW public.pre_orders_with_parties SET (security_invoker = true);

REVOKE ALL ON TABLE
    public.v_daily_fifo_profit,
    public.sheet_purchases_view,
    public.transaction_gross_revenue,
    public.view_expense_details,
    public.view_open_registers_balances,
    public.pre_orders_with_parties
FROM PUBLIC, anon;

GRANT SELECT ON TABLE
    public.v_daily_fifo_profit,
    public.sheet_purchases_view,
    public.transaction_gross_revenue,
    public.view_expense_details,
    public.view_open_registers_balances,
    public.pre_orders_with_parties
TO authenticated, service_role;

-- 4. Revoke blanket anon/PUBLIC grants on ALL public tables & tighten RLS
DO $$
DECLARE
    v_tbl RECORD;
BEGIN
    FOR v_tbl IN
        SELECT c.relname
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relkind IN ('r', 'p')
    LOOP
        EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon;', v_tbl.relname);
    END LOOP;
END $$;

ALTER TABLE public.return_deficit_absorptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wilayas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.communes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Admins manage return deficit absorptions" ON public.return_deficit_absorptions;
CREATE POLICY "Admins manage return deficit absorptions"
    ON public.return_deficit_absorptions FOR ALL
    TO authenticated
    USING (public._is_admin_caller())
    WITH CHECK (public._is_admin_caller());

DROP POLICY IF EXISTS "Authenticated users read wilayas" ON public.wilayas;
CREATE POLICY "Authenticated users read wilayas"
    ON public.wilayas FOR SELECT
    TO authenticated
    USING (true);

DROP POLICY IF EXISTS "Authenticated users read communes" ON public.communes;
CREATE POLICY "Authenticated users read communes"
    ON public.communes FOR SELECT
    TO authenticated
    USING (true);

-- Tighten transaction_items (drop global authenticated read)
DROP POLICY IF EXISTS "Enable read for authenticated users" ON public.transaction_items;

-- Tighten transaction_logs (admin read, staff insert own logs)
DROP POLICY IF EXISTS "Allow all for authenticated on transaction_logs" ON public.transaction_logs;
DROP POLICY IF EXISTS "Allow insert for authenticated on transaction_logs" ON public.transaction_logs;
DROP POLICY IF EXISTS "Admins can view transaction logs" ON public.transaction_logs;
DROP POLICY IF EXISTS "Staff can insert own transaction logs" ON public.transaction_logs;

CREATE POLICY "Admins can view transaction logs"
    ON public.transaction_logs FOR SELECT
    TO authenticated
    USING (public._is_admin_caller());

CREATE POLICY "Staff can insert own transaction logs"
    ON public.transaction_logs FOR INSERT
    TO authenticated
    WITH CHECK (
        public._is_staff_caller()
        AND COALESCE(user_id, auth.uid()) = auth.uid()
    );

-- 5. Harden transfer_cash_between_registers with strict caller & source ownership
CREATE OR REPLACE FUNCTION public.transfer_cash_between_registers(
    p_source_register_id uuid,
    p_destination_register_id uuid,
    p_amount numeric,
    p_description text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_clean_amount NUMERIC(15,2);
    v_source_reg RECORD;
    v_dest_reg RECORD;
    v_out_id UUID := gen_random_uuid();
    v_in_id UUID := gen_random_uuid();
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        IF NOT public._is_staff_caller() THEN
            RAISE EXCEPTION 'Accès refusé : rôle administrateur ou livreur requis.';
        END IF;
        v_is_admin := public._is_admin_caller();
    END IF;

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

    IF v_caller IS NOT NULL AND NOT v_is_admin AND v_source_reg.driver_id IS DISTINCT FROM v_caller THEN
        RAISE EXCEPTION 'Accès refusé : vous ne pouvez transférer que depuis votre propre caisse.';
    END IF;

    IF v_source_reg.is_closed OR COALESCE(v_source_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse source est clôturée.';
    END IF;

    IF v_dest_reg.is_closed OR COALESCE(v_dest_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse de destination est clôturée.';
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

-- 6. Restore _require_admin_caller() & staff guards on remaining unguarded SECURITY DEFINER RPCs
DO $$
DECLARE
    v_fn RECORD;
    v_def TEXT;
    v_patched TEXT;
    v_admin_targets TEXT[] := ARRAY[
        'cancel_sale_transaction',
        'get_profit_and_loss',
        'get_dashboard_master_kpi',
        'get_comprehensive_financial_report',
        'get_drivers_sales_overview',
        'update_customer_debt',
        'update_supplier_debt',
        'confirm_purchase_payment'
    ];
    v_staff_targets TEXT[] := ARRAY[
        '_allocate_excess_payment_fifo',
        'add_cash_transaction',
        'register_customer_payment',
        'register_supplier_payment',
        'get_active_clients_for_filters',
        'get_clients_by_products',
        'get_driver_timeframe_stats',
        'get_today_sales_details'
    ];
BEGIN
    FOR v_fn IN
        SELECT p.oid, p.proname
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.prokind = 'f'
          AND p.proname = ANY(v_admin_targets)
    LOOP
        v_def := pg_get_functiondef(v_fn.oid);
        IF v_def NOT LIKE '%_require_admin_caller%' THEN
            v_patched := regexp_replace(
                v_def,
                'BEGIN\r?\n',
                E'BEGIN\n    PERFORM public._require_admin_caller();\n',
                1, 1, 'i'
            );
            IF v_patched != v_def THEN
                EXECUTE v_patched;
            END IF;
        END IF;
    END LOOP;

    FOR v_fn IN
        SELECT p.oid, p.proname
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.prokind = 'f'
          AND p.proname = ANY(v_staff_targets)
    LOOP
        v_def := pg_get_functiondef(v_fn.oid);
        IF v_def NOT LIKE '%_is_staff_caller%' AND v_def NOT LIKE '%auth.uid%' THEN
            v_patched := regexp_replace(
                v_def,
                'BEGIN\r?\n',
                E'BEGIN\n    IF (SELECT auth.uid()) IS NOT NULL AND NOT public._is_staff_caller() THEN\n        RAISE EXCEPTION ''Accès refusé : personnel autorisé requis.'';\n    END IF;\n',
                1, 1, 'i'
            );
            IF v_patched != v_def THEN
                EXECUTE v_patched;
            END IF;
        END IF;
    END LOOP;
END $$;

-- 7. Pin search_path on ALL remaining SECURITY DEFINER functions without search_path
DO $$
DECLARE
    v_fn RECORD;
BEGIN
    FOR v_fn IN
        SELECT p.oid::regprocedure AS sig
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.prosecdef = true
          AND (p.proconfig IS NULL OR NOT (p.proconfig::text LIKE '%search_path%'))
    LOOP
        EXECUTE format('ALTER FUNCTION %s SET search_path = public, pg_temp;', v_fn.sig);
    END LOOP;
END $$;

-- 8. Revoke PUBLIC and anon EXECUTE on ALL non-trigger functions in public
DO $$
DECLARE
    v_fn RECORD;
BEGIN
    FOR v_fn IN
        SELECT p.oid::regprocedure AS sig
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        JOIN pg_type t ON t.oid = p.prorettype
        WHERE n.nspname = 'public'
          AND p.prokind = 'f'
          AND t.typname != 'trigger'
    LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon;', v_fn.sig);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated, service_role;', v_fn.sig);
    END LOOP;
END $$;
