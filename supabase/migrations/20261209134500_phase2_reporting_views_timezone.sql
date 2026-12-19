-- ============================================================================
-- PHASE 2: REPORTING, VIEWS, COGS & TIMEZONE STANDARDIZATION MIGRATION
-- Target Project: gbwychrfkqseribdffzl (CONNECT / StoreFlow ERP)
-- Mode: Read-Model & Analytics Unification (Idempotent DDL)
--
-- Standards Enforced:
--   1. Revenue Basis: Uses transactions.total_amount (net) and
--      total_amount + COALESCE(discount, 0) (gross) — eliminates 200%
--      double-counting when credit invoices are paid later.
--   2. Cancellation Integrity: Excludes COALESCE(is_cancelled, false) = true
--      across every view, P&L, KPI, BI chart, and driver report.
--   3. Returns & Expenses Accuracy: Properly negates sale_return COGS and
--      purchase_return costs; reads operating expenses from cash_transactions
--      (excluding reversed expenses); fixes double discount deduction.
--   4. Timezone Standardization: Uses single (ts AT TIME ZONE 'Africa/Algiers')
--      conversions and TIMESTAMPTZ boundaries (eliminating the -1h UTC-1 shift).
--   5. Precision: Enforces ROUND(..., 2) across all monetary aggregations.
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. SQL VIEWS (preserving exact column signatures & ordering)
-- ----------------------------------------------------------------------------

CREATE OR REPLACE VIEW public.sheet_purchases_view AS
SELECT t.id AS purchase_id,
       t.created_at AS purchase_date,
       pr.name AS product_name,
       pr.reference,
       pr.brand,
       ti.quantity,
       ti.unit_price AS prix_unitaire,
       ti.total_price,
       s.name AS supplier_name,
       prof.name AS driver_name
FROM public.transaction_items ti
JOIN public.transactions t ON ti.transaction_id = t.id
JOIN public.products pr ON ti.product_id = pr.id
LEFT JOIN public.profiles s ON t.party_id = s.id
LEFT JOIN public.profiles prof ON t.driver_id = prof.id
WHERE t.category = 'purchase'::text
  AND COALESCE(t.is_cancelled, false) = false;

CREATE OR REPLACE VIEW public.transaction_gross_revenue AS
SELECT id,
       category,
       party_id,
       party_type,
       total_amount,
       amount_paid,
       debt_before,
       debt_after,
       created_by,
       driver_id,
       source,
       notes,
       discount,
       order_id,
       payment_method,
       created_at,
       parent_transaction_id,
       CASE
           WHEN COALESCE(is_cancelled, false) THEN 0::numeric
           WHEN category = 'sale'::text THEN ROUND(COALESCE(total_amount, 0) + COALESCE(discount, 0), 2)
           WHEN category = 'sale_return'::text THEN -ROUND(COALESCE(total_amount, 0), 2)
           ELSE 0::numeric
       END AS gross_revenue
FROM public.transactions t
WHERE category = ANY (ARRAY['sale'::text, 'sale_return'::text])
  AND COALESCE(is_cancelled, false) = false;

-- Keeps cancelled rows visible for archive/history screens (via is_cancelled flag),
-- while zeroing gross_revenue and net_revenue when is_cancelled = true and using
-- total_amount instead of (debt_after - debt_before) + amount_paid.
CREATE OR REPLACE VIEW public.transactions_with_parties AS
SELECT t.id,
       t.category,
       t.party_id,
       t.party_type,
       t.total_amount,
       t.amount_paid,
       t.debt_before,
       t.debt_after,
       t.created_by,
       t.driver_id,
       t.source,
       t.notes,
       t.discount,
       t.order_id,
       t.payment_method,
       t.created_at,
       t.parent_transaction_id,
       t.is_cancelled,
       t.cancelled_at,
       t.cancelled_by,
       t.cancellation_reason,
       t.expense_category_id,
       t.cash_register_id,
       COALESCE((
           SELECT SUM((ti.quantity)::numeric * ti.unit_price)
           FROM public.transaction_items ti
           WHERE ti.transaction_id = t.id
       ), 0::numeric) AS gross_line_total,
       COALESCE(p.name, s.name) AS party_name,
       COALESCE(p.phone, s.phone) AS party_phone,
       CASE
           WHEN COALESCE(t.is_cancelled, false) THEN 0::numeric
           WHEN t.category = 'sale'::text THEN ROUND(COALESCE(t.total_amount, 0) + COALESCE(t.discount, 0), 2)
           WHEN t.category = 'sale_return'::text THEN -ROUND(COALESCE(t.total_amount, 0), 2)
           ELSE COALESCE(t.total_amount, 0)
       END AS gross_revenue,
       CASE
           WHEN COALESCE(t.is_cancelled, false) THEN 0::numeric
           WHEN t.category = 'sale'::text THEN ROUND(COALESCE(t.total_amount, 0), 2)
           WHEN t.category = 'sale_return'::text THEN -ROUND(COALESCE(t.total_amount, 0), 2)
           ELSE COALESCE(t.total_amount, 0)
       END AS net_revenue
FROM public.transactions t
LEFT JOIN public.profiles p ON t.party_id = p.id AND t.party_type = 'customer'::text
LEFT JOIN public.profiles s ON t.party_id = s.id AND t.party_type = 'supplier'::text AND s.role = 'supplier'::text;

CREATE OR REPLACE VIEW public.v_daily_fifo_profit AS
WITH transactiontotals AS (
    SELECT t_1.id AS transaction_id,
           COALESCE(t_1.total_amount, 0) AS actual_revenue,
           COALESCE((
               SELECT SUM(transaction_items.total_price)
               FROM public.transaction_items
               WHERE transaction_items.transaction_id = t_1.id
           ), 0::numeric) AS gross_line_total,
           (
               SELECT COUNT(*)
               FROM public.transaction_items
               WHERE transaction_items.transaction_id = t_1.id
           ) AS item_count
    FROM public.transactions t_1
    WHERE t_1.category = ANY (ARRAY['sale'::text, 'sale_return'::text])
      AND COALESCE(t_1.is_cancelled, false) = false
)
SELECT DATE(t.created_at AT TIME ZONE 'Africa/Algiers') AS sale_date,
       t.created_by AS driver_id,
       ti.product_brand,
       ROUND(SUM(
           CASE
               WHEN t.category = 'sale'::text THEN
                   COALESCE(
                       ti.total_price * (tt.actual_revenue / NULLIF(tt.gross_line_total, 0::numeric)),
                       tt.actual_revenue / (GREATEST(tt.item_count, 1::bigint))::numeric
                   ) - COALESCE(ti.fifo_actual_cogs, 0::numeric)
               WHEN t.category = 'sale_return'::text THEN
                   -(
                       COALESCE(
                           ti.total_price * (tt.actual_revenue / NULLIF(tt.gross_line_total, 0::numeric)),
                           tt.actual_revenue / (GREATEST(tt.item_count, 1::bigint))::numeric
                       ) - COALESCE(ti.fifo_actual_cogs, 0::numeric)
                   )
               ELSE 0::numeric
           END
       ), 2) AS daily_profit,
       SUM(
           CASE
               WHEN ti.id IS NULL THEN 0
               WHEN t.category = 'sale'::text THEN 1
               WHEN t.category = 'sale_return'::text THEN -1
               ELSE 0
           END
       ) AS items_counted
FROM public.transactions t
LEFT JOIN public.transaction_items ti ON ti.transaction_id = t.id
JOIN transactiontotals tt ON t.id = tt.transaction_id
WHERE t.category = ANY (ARRAY['sale'::text, 'sale_return'::text])
  AND COALESCE(t.is_cancelled, false) = false
GROUP BY DATE(t.created_at AT TIME ZONE 'Africa/Algiers'), t.created_by, ti.product_brand;


-- ----------------------------------------------------------------------------
-- 2. PROFIT & LOSS AND EXECUTIVE KPI REPORTS
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.get_profit_and_loss(p_start_date date, p_end_date date)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_sales_revenue NUMERIC(15,2) := 0;
    v_sales_returns NUMERIC(15,2) := 0;
    v_inventory_gains NUMERIC(15,2) := 0;
    v_other_income NUMERIC(15,2) := 0;
    v_fifo_cogs NUMERIC(15,2) := 0;
    v_fifo_returns_cogs NUMERIC(15,2) := 0;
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

    -- 1A. Net Sales & Returns (excludes cancelled rows; no credit-payment double-counting)
    SELECT
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN COALESCE(total_amount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale_return' THEN COALESCE(total_amount, 0) ELSE 0 END), 0), 2)
    INTO v_sales_revenue, v_sales_returns
    FROM public.transactions
    WHERE category IN ('sale', 'sale_return')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start
      AND created_at < v_utc_end;

    -- 1B. Inventory Gains
    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_inventory_gains
    FROM public.transactions
    WHERE category = 'income' AND source = 'inventory'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    -- 1C. Other Income
    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_other_income
    FROM public.transactions
    WHERE category = 'income' AND COALESCE(source, '') NOT IN ('inventory', 'return_variance')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    -- 1D. Customer Return Fees (kept separate; NOT added to sales_returns)
    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_customer_return_fees
    FROM public.transactions
    WHERE category = 'income' AND source = 'return_variance'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    -- 2. COGS (FIFO)
    SELECT
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale' THEN COALESCE(ti.fifo_actual_cogs, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale_return' THEN COALESCE(ti.fifo_actual_cogs, 0) ELSE 0 END), 0), 2)
    INTO v_fifo_cogs, v_fifo_returns_cogs
    FROM public.transaction_items ti
    JOIN public.transactions t ON ti.transaction_id = t.id
    WHERE t.category IN ('sale', 'sale_return')
      AND COALESCE(t.is_cancelled, false) = false
      AND t.created_at >= v_utc_start AND t.created_at < v_utc_end;

    -- 3A. Inventory Losses
    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_inventory_losses
    FROM public.transactions
    WHERE category = 'expense' AND source = 'inventory'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    -- 3B. Supplier Return Variances
    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_supplier_return_variances
    FROM public.transactions
    WHERE category = 'expense' AND source = 'return_variance'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    -- 3C. Operating Expenses (exclude reversed cash expense rows)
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
    v_net_cogs := ROUND(v_fifo_cogs - v_fifo_returns_cogs, 2);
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
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_sales_revenue NUMERIC(15,2) := 0;
    v_sales_returns NUMERIC(15,2) := 0;
    v_inventory_gains NUMERIC(15,2) := 0;
    v_register_surpluses NUMERIC(15,2) := 0;
    v_other_income NUMERIC(15,2) := 0;
    v_fifo_cogs NUMERIC(15,2) := 0;
    v_fifo_returns_cogs NUMERIC(15,2) := 0;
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
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    -- 1A. Sales Revenue & Returns
    SELECT
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN COALESCE(total_amount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale_return' THEN COALESCE(total_amount, 0) ELSE 0 END), 0), 2)
    INTO v_sales_revenue, v_sales_returns
    FROM public.transactions
    WHERE category IN ('sale', 'sale_return')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    -- 1B. Inventory Gains
    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_inventory_gains
    FROM public.transactions
    WHERE category = 'income' AND source = 'inventory'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    -- 1C. Register Surpluses
    SELECT ROUND(COALESCE(SUM(ct.amount), 0), 2)
    INTO v_register_surpluses
    FROM public.cash_transactions ct
    WHERE ct.category = 'surplus' AND ct.title LIKE 'Ajustement:%'
      AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
      AND NOT EXISTS (
          SELECT 1 FROM public.cash_transactions rev
          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
      );

    -- 1D. Other Income
    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_other_income
    FROM public.transactions
    WHERE category = 'income' AND COALESCE(source, '') NOT IN ('inventory', 'return_variance')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    -- 1E. Customer Return Fees (kept separate; NOT added to v_sales_returns)
    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_customer_return_fees
    FROM public.transactions
    WHERE category = 'income' AND source = 'return_variance'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    -- 2. COGS (FIFO)
    SELECT
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale' THEN COALESCE(ti.fifo_actual_cogs, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN t.category = 'sale_return' THEN COALESCE(ti.fifo_actual_cogs, 0) ELSE 0 END), 0), 2)
    INTO v_fifo_cogs, v_fifo_returns_cogs
    FROM public.transaction_items ti
    JOIN public.transactions t ON ti.transaction_id = t.id
    WHERE t.category IN ('sale', 'sale_return')
      AND COALESCE(t.is_cancelled, false) = false
      AND t.created_at >= v_utc_start AND t.created_at < v_utc_end;

    -- 3A. Inventory Losses
    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_inventory_losses
    FROM public.transactions
    WHERE category = 'expense' AND source = 'inventory'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    -- 3B. Register Shortages
    SELECT ROUND(COALESCE(SUM(ct.amount), 0), 2)
    INTO v_register_shortages
    FROM public.cash_transactions ct
    WHERE ct.category = 'expense' AND ct.title LIKE 'Ajustement:%'
      AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
      AND NOT EXISTS (
          SELECT 1 FROM public.cash_transactions rev
          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
      );

    -- 3C. Supplier Return Variances
    SELECT ROUND(COALESCE(SUM(total_amount), 0), 2)
    INTO v_supplier_return_variances
    FROM public.transactions
    WHERE category = 'expense' AND source = 'return_variance'
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    -- 3D. Operating Expenses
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
    v_net_cogs := ROUND(v_fifo_cogs - v_fifo_returns_cogs, 2);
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

CREATE OR REPLACE FUNCTION public.get_sales_analytics(
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_brut NUMERIC(15,2) := 0;
    v_remises NUMERIC(15,2) := 0;
    v_retours NUMERIC(15,2) := 0;
    v_net NUMERIC(15,2) := 0;
    v_encaisse NUMERIC(15,2) := 0;
    v_credit NUMERIC(15,2) := 0;
    v_cogs NUMERIC(15,2) := 0;
    v_marge_brute NUMERIC(15,2) := 0;
    v_nb_factures INT := 0;
    v_panier_moyen NUMERIC(15,2) := 0;
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    SELECT
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN COALESCE(total_amount, 0) + COALESCE(discount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN COALESCE(discount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale_return' THEN COALESCE(total_amount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN COALESCE(total_amount, 0) WHEN category = 'sale_return' THEN -COALESCE(total_amount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'sale' THEN COALESCE(amount_paid, 0) WHEN category = 'sale_return' THEN -COALESCE(amount_paid, 0) ELSE 0 END), 0), 2),
        COUNT(CASE WHEN category = 'sale' THEN 1 END)
    INTO v_brut, v_remises, v_retours, v_net, v_encaisse, v_nb_factures
    FROM public.transactions
    WHERE category IN ('sale', 'sale_return')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    v_credit := ROUND(v_net - v_encaisse, 2);

    -- Subtract returned COGS on sale_return instead of adding it!
    SELECT ROUND(COALESCE(SUM(
        CASE
            WHEN t.category = 'sale' THEN COALESCE(ti.fifo_actual_cogs, 0)
            WHEN t.category = 'sale_return' THEN -COALESCE(ti.fifo_actual_cogs, 0)
            ELSE 0
        END
    ), 0), 2)
    INTO v_cogs
    FROM public.transaction_items ti
    JOIN public.transactions t ON t.id = ti.transaction_id
    WHERE t.category IN ('sale', 'sale_return')
      AND COALESCE(t.is_cancelled, false) = false
      AND t.created_at >= v_utc_start AND t.created_at < v_utc_end;

    v_marge_brute := ROUND(v_net - v_cogs, 2);
    IF v_nb_factures > 0 THEN
        v_panier_moyen := ROUND(v_net / v_nb_factures, 2);
    END IF;

    RETURN jsonb_build_object(
        'brut', v_brut,
        'remises', v_remises,
        'retours', v_retours,
        'net', v_net,
        'encaisse', v_encaisse,
        'credit', v_credit,
        'marge_brute', v_marge_brute,
        'nb_factures', v_nb_factures,
        'panier_moyen', v_panier_moyen
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_purchases_analytics(
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_brut NUMERIC(15,2) := 0;
    v_remises NUMERIC(15,2) := 0;
    v_retours NUMERIC(15,2) := 0;
    v_net NUMERIC(15,2) := 0;
    v_paye NUMERIC(15,2) := 0;
    v_reste_a_payer NUMERIC(15,2) := 0;
    v_nb_factures INT := 0;
    v_panier_moyen NUMERIC(15,2) := 0;
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    SELECT
        ROUND(COALESCE(SUM(CASE WHEN category = 'purchase' THEN COALESCE(total_amount, 0) + COALESCE(discount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'purchase' THEN COALESCE(discount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'purchase_return' THEN COALESCE(total_amount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'purchase' THEN COALESCE(total_amount, 0) WHEN category = 'purchase_return' THEN -COALESCE(total_amount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'purchase' THEN COALESCE(amount_paid, 0) WHEN category = 'purchase_return' THEN -COALESCE(amount_paid, 0) ELSE 0 END), 0), 2),
        COUNT(CASE WHEN category = 'purchase' THEN 1 END)
    INTO v_brut, v_remises, v_retours, v_net, v_paye, v_nb_factures
    FROM public.transactions
    WHERE category IN ('purchase', 'purchase_return')
      AND COALESCE(is_cancelled, false) = false
      AND created_at >= v_utc_start AND created_at < v_utc_end;

    IF v_nb_factures > 0 THEN
        v_panier_moyen := ROUND(v_net / v_nb_factures, 2);
    END IF;
    v_reste_a_payer := ROUND(v_net - v_paye, 2);

    RETURN jsonb_build_object(
        'brut', v_brut,
        'remises', v_remises,
        'retours', v_retours,
        'net', v_net,
        'paye', v_paye,
        'reste_a_payer', v_reste_a_payer,
        'nb_factures', v_nb_factures,
        'panier_moyen', v_panier_moyen
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_total_purchases(
    p_start_date timestamp with time zone DEFAULT NULL::timestamp with time zone,
    p_end_date timestamp with time zone DEFAULT NULL::timestamp with time zone
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_gross_purchases NUMERIC(15,2) := 0;
    v_net_purchases NUMERIC(15,2) := 0;
BEGIN
    -- total_amount is already net of discount; gross = total_amount + discount;
    -- net subtracts purchase_return and excludes cancelled rows.
    SELECT
        ROUND(COALESCE(SUM(CASE WHEN category = 'purchase' THEN COALESCE(total_amount, 0) + COALESCE(discount, 0) ELSE 0 END), 0), 2),
        ROUND(COALESCE(SUM(CASE WHEN category = 'purchase' THEN COALESCE(total_amount, 0) WHEN category = 'purchase_return' THEN -COALESCE(total_amount, 0) ELSE 0 END), 0), 2)
    INTO v_gross_purchases, v_net_purchases
    FROM public.transactions
    WHERE category IN ('purchase', 'purchase_return')
      AND COALESCE(is_cancelled, false) = false
      AND (p_start_date IS NULL OR created_at >= p_start_date)
      AND (p_end_date IS NULL OR created_at <= p_end_date);

    RETURN json_build_object(
        'gross_purchases', v_gross_purchases,
        'net_purchases', v_net_purchases
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_total_expenses(
    start_date timestamp with time zone DEFAULT NULL::timestamp with time zone,
    end_date timestamp with time zone DEFAULT NULL::timestamp with time zone
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    total NUMERIC(15,2);
BEGIN
    SELECT ROUND(COALESCE(SUM(ct.amount), 0), 2)
    INTO total
    FROM public.cash_transactions ct
    WHERE ct.type = 'expense'
      AND ct.amount > 0
      AND (start_date IS NULL OR ct.timestamp >= start_date)
      AND (end_date IS NULL OR ct.timestamp <= end_date)
      AND NOT EXISTS (
          SELECT 1 FROM public.cash_transactions rev
          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
      );

    RETURN total;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_total_customer_debts()
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
BEGIN
    RETURN ROUND(COALESCE((
        SELECT SUM(GREATEST(COALESCE(total_debt, 0), 0))
        FROM public.profiles
        WHERE role = 'customer'
    ), 0), 2);
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_total_supplier_debts()
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
BEGIN
    RETURN ROUND(COALESCE((
        SELECT SUM(GREATEST(COALESCE(total_debt, 0), 0))
        FROM public.profiles
        WHERE role = 'supplier'
    ), 0), 2);
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_total_liquidity()
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_total NUMERIC(15,2);
BEGIN
    SELECT ROUND(COALESCE(SUM(CASE WHEN is_inflow THEN amount ELSE -amount END), 0), 2)
    INTO v_total
    FROM public.cash_transactions;

    RETURN v_total;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_dashboard_master_kpi(
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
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
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    v_sales := public.get_sales_analytics(p_start_date, p_end_date);
    v_purchases := public.get_purchases_analytics(p_start_date, p_end_date);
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

    v_liquidity := COALESCE((public.get_total_liquidity())::numeric, 0);
    v_profit_report := public.get_comprehensive_financial_report(p_start_date, p_end_date);
    v_net_profit := ROUND(COALESCE((v_profit_report->'summary'->>'net_profit')::numeric, 0), 2);

    v_fifo_profit_report := public.get_fifo_profit(p_date_range := 'custom', p_start_date := p_start_date, p_end_date := p_end_date);
    v_fifo_net_profit := ROUND(COALESCE((v_fifo_profit_report->>'total_gross_profit')::numeric, 0), 2);

    RETURN jsonb_build_object(
        'sales', v_sales,
        'purchases', v_purchases,
        'stock_value', v_stock,
        'customer_debts', v_customer_debts,
        'supplier_debts', v_supplier_debts,
        'expenses', v_expenses,
        'liquidity', v_liquidity,
        'net_profit', v_net_profit,
        'fifo_net_profit', v_fifo_net_profit
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_monthly_kpi_history(p_year integer)
RETURNS TABLE(month_num integer, revenue numeric, net_profit numeric)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    i INT;
    v_start_date DATE;
    v_end_date DATE;
    v_report_json JSONB;
BEGIN
    FOR i IN 1..12 LOOP
        v_start_date := make_date(p_year, i, 1);
        v_end_date := (v_start_date + interval '1 month' - interval '1 day')::DATE;
        v_report_json := public.get_comprehensive_financial_report(v_start_date, v_end_date);

        month_num := i;
        revenue := ROUND(COALESCE((v_report_json->'revenue'->>'net_sales')::NUMERIC, 0.00), 2);
        net_profit := ROUND(COALESCE((v_report_json->'summary'->>'net_profit')::NUMERIC, 0.00), 2);

        RETURN NEXT;
    END LOOP;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_fifo_profit(
    p_date_range text DEFAULT 'all'::text,
    p_seller_id uuid DEFAULT NULL::uuid,
    p_product_brand text DEFAULT NULL::text,
    p_start_date date DEFAULT NULL::date,
    p_end_date date DEFAULT NULL::date
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_start_date DATE;
    v_end_date DATE;
    v_local_tz TEXT := 'Africa/Algiers';
    v_local_today DATE := (CURRENT_TIMESTAMP AT TIME ZONE v_local_tz)::DATE;
    v_total_profit NUMERIC := 0;
    v_items_counted BIGINT := 0;
    v_last_refreshed TIMESTAMPTZ := CURRENT_TIMESTAMP;
    v_breakdown JSON;
BEGIN
    IF p_date_range = 'today' THEN
        v_start_date := v_local_today;
        v_end_date := v_local_today;
    ELSIF p_date_range = 'week' THEN
        v_start_date := v_local_today - (EXTRACT(DOW FROM CURRENT_TIMESTAMP AT TIME ZONE v_local_tz)::int + 1) % 7;
        v_end_date := v_local_today;
    ELSIF p_date_range = 'month' THEN
        v_start_date := date_trunc('month', CURRENT_TIMESTAMP AT TIME ZONE v_local_tz)::DATE;
        v_end_date := v_local_today;
    ELSIF p_date_range = 'custom' THEN
        v_start_date := COALESCE(p_start_date, '2000-01-01'::DATE);
        v_end_date := COALESCE(p_end_date, '2100-01-01'::DATE);
    ELSE
        v_start_date := '2000-01-01'::DATE;
        v_end_date := '2100-01-01'::DATE;
    END IF;

    SELECT
        COALESCE(SUM(daily_profit), 0),
        COALESCE(SUM(items_counted), 0)
    INTO v_total_profit, v_items_counted
    FROM public.v_daily_fifo_profit
    WHERE sale_date >= v_start_date AND sale_date <= v_end_date
      AND (p_seller_id IS NULL OR driver_id = p_seller_id)
      AND (p_product_brand IS NULL OR product_brand = p_product_brand);

    SELECT COALESCE(json_agg(
        json_build_object(
            'driver_id', sub.driver_id,
            'driver_name', COALESCE(p.name, 'Inconnu'),
            'profit', ROUND(sub.driver_profit, 2)
        )
    ), '[]'::JSON)
    INTO v_breakdown
    FROM (
        SELECT driver_id, SUM(daily_profit) AS driver_profit
        FROM public.v_daily_fifo_profit
        WHERE sale_date >= v_start_date AND sale_date <= v_end_date
          AND (p_seller_id IS NULL OR driver_id = p_seller_id)
          AND (p_product_brand IS NULL OR product_brand = p_product_brand)
        GROUP BY driver_id
    ) sub
    LEFT JOIN public.profiles p ON p.id = sub.driver_id;

    RETURN json_build_object(
        'total_gross_profit', ROUND(v_total_profit, 2),
        'period', v_start_date::TEXT || ' to ' || v_end_date::TEXT,
        'filters_applied', json_build_object(
            'date_range', p_date_range,
            'seller_id', p_seller_id,
            'product_brand', p_product_brand
        ),
        'breakdown', v_breakdown,
        'metadata', json_build_object(
            'items_counted', v_items_counted,
            'last_refreshed_at', v_last_refreshed
        )
    );
END;
$function$;


-- ----------------------------------------------------------------------------
-- 3. DRIVER REPORTS & INVENTORY VALUATION FUNCTIONS
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.get_drivers_sales_overview(p_local_today date)
RETURNS TABLE(
    driver_id uuid,
    driver_name text,
    daily_sales_volume numeric,
    daily_net_sales_volume numeric,
    lifetime_sales_volume numeric,
    lifetime_net_sales_volume numeric
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
BEGIN
    RETURN QUERY
    SELECT
        p.id AS driver_id,
        p.name AS driver_name,
        ROUND(COALESCE(SUM(
            CASE
                WHEN t.category = 'sale' AND (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE = p_local_today
                    THEN COALESCE(t.total_amount, 0) + COALESCE(t.discount, 0)
                ELSE 0
            END
        ), 0), 2)::NUMERIC AS daily_sales_volume,
        ROUND(COALESCE(SUM(
            CASE
                WHEN t.category = 'sale' AND (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE = p_local_today
                    THEN COALESCE(t.total_amount, 0)
                WHEN t.category = 'sale_return' AND (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE = p_local_today
                    THEN -COALESCE(t.total_amount, 0)
                ELSE 0
            END
        ), 0), 2)::NUMERIC AS daily_net_sales_volume,
        ROUND(COALESCE(SUM(
            CASE
                WHEN t.category = 'sale' THEN COALESCE(t.total_amount, 0) + COALESCE(t.discount, 0)
                ELSE 0
            END
        ), 0), 2)::NUMERIC AS lifetime_sales_volume,
        ROUND(COALESCE(SUM(
            CASE
                WHEN t.category = 'sale' THEN COALESCE(t.total_amount, 0)
                WHEN t.category = 'sale_return' THEN -COALESCE(t.total_amount, 0)
                ELSE 0
            END
        ), 0), 2)::NUMERIC AS lifetime_net_sales_volume
    FROM public.profiles p
    LEFT JOIN public.transactions t
      ON t.created_by = p.id
     AND t.category IN ('sale', 'sale_return')
     AND COALESCE(t.is_cancelled, false) = false
    WHERE p.role IN ('driver', 'admin')
    GROUP BY p.id, p.name
    ORDER BY lifetime_sales_volume DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_driver_timeframe_stats(
    p_driver_id uuid,
    p_timeframe text,
    p_local_now timestamp with time zone
)
RETURNS TABLE(total_sales_value numeric, order_count bigint, average_order_value numeric)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_start_date TIMESTAMPTZ;
    v_local_tz TEXT := 'Africa/Algiers';
    v_sale_count BIGINT;
BEGIN
    IF p_timeframe = 'daily' THEN
        v_start_date := date_trunc('day', p_local_now AT TIME ZONE v_local_tz) AT TIME ZONE v_local_tz;
    ELSIF p_timeframe = 'weekly' THEN
        v_start_date := date_trunc('day', p_local_now AT TIME ZONE v_local_tz) AT TIME ZONE v_local_tz
                        - ((EXTRACT(DOW FROM p_local_now AT TIME ZONE v_local_tz)::int + 1) % 7) * INTERVAL '1 day';
    ELSIF p_timeframe = 'monthly' THEN
        v_start_date := date_trunc('month', p_local_now AT TIME ZONE v_local_tz) AT TIME ZONE v_local_tz;
    ELSE
        RAISE EXCEPTION 'Invalid timeframe: %', p_timeframe;
    END IF;

    RETURN QUERY
    SELECT
        ROUND(COALESCE(SUM(tgr.gross_revenue), 0), 2)::NUMERIC AS total_sales_value,
        COUNT(*) FILTER (WHERE tgr.category = 'sale')::BIGINT AS order_count,
        CASE
            WHEN COUNT(*) FILTER (WHERE tgr.category = 'sale') > 0
                THEN ROUND(SUM(tgr.gross_revenue) / COUNT(*) FILTER (WHERE tgr.category = 'sale'), 2)::NUMERIC
            ELSE 0::NUMERIC
        END AS average_order_value
    FROM public.transaction_gross_revenue tgr
    WHERE (tgr.created_by = p_driver_id OR tgr.driver_id = p_driver_id)
      AND tgr.created_at >= v_start_date
      AND tgr.created_at <= p_local_now;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_today_sales_details(
    p_driver_id uuid,
    p_target_date date
)
RETURNS TABLE(
    id uuid,
    type text,
    reference text,
    customer_name text,
    total_amount numeric,
    amount_paid numeric,
    remaining_debt numeric,
    created_at timestamp with time zone
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
BEGIN
    RETURN QUERY
    SELECT
        tgr.id,
        tgr.category AS type,
        LEFT(tgr.id::TEXT, 8) AS reference,
        COALESCE(p.name, 'Client Inconnu') AS customer_name,
        ROUND(tgr.gross_revenue, 2)::NUMERIC AS total_amount,
        ROUND(COALESCE(tgr.amount_paid, 0), 2)::NUMERIC AS amount_paid,
        ROUND(COALESCE(tgr.debt_after, 0), 2)::NUMERIC AS remaining_debt,
        tgr.created_at
    FROM public.transaction_gross_revenue tgr
    LEFT JOIN public.profiles p ON tgr.party_id = p.id AND tgr.party_type = 'customer'
    WHERE (tgr.created_by = p_driver_id OR tgr.driver_id = p_driver_id)
      AND (tgr.created_at AT TIME ZONE 'Africa/Algiers')::DATE = p_target_date
    ORDER BY tgr.created_at DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_current_inventory_value()
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
BEGIN
    RETURN ROUND(COALESCE(
        (SELECT SUM(remaining_quantity * unit_cost)
         FROM public.inventory_batches
         WHERE remaining_quantity > 0), 0
    ), 2);
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_inventory_30_day_trend()
RETURNS TABLE(snapshot_date date, total_value numeric)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_start_date DATE := (NOW() AT TIME ZONE 'Africa/Algiers')::DATE - 30;
    v_end_date DATE := (NOW() AT TIME ZONE 'Africa/Algiers')::DATE;
    d DATE;
BEGIN
    FOR d IN SELECT generate_series(v_start_date, v_end_date, '1 day'::interval)::DATE LOOP
        snapshot_date := d;
        total_value := public.get_inventory_value_at_date(d);
        RETURN NEXT;
    END LOOP;
END;
$function$;


-- ----------------------------------------------------------------------------
-- 4. BI DASHBOARD, SPLIT BI, 360 BI & ANALYTICS TAB RPCs
-- ----------------------------------------------------------------------------

-- Drop ambiguous 5-arg overload so 7-arg version with defaults resolves cleanly
DROP FUNCTION IF EXISTS public.get_split_bi_analytics(date, date, uuid, text, text);

CREATE OR REPLACE FUNCTION public.get_split_bi_analytics(
    p_start_date date,
    p_end_date date,
    p_customer_id uuid DEFAULT NULL::uuid,
    p_brand text DEFAULT NULL::text,
    p_product_id uuid DEFAULT NULL::uuid,
    p_interval text DEFAULT 'day'::text,
    p_group_by text DEFAULT 'brand'::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
    v_line_chart JSONB;
    v_donut_chart JSONB;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    -- 1. LINE CHART DATA (prorates header discount across lines, excludes cancelled)
    WITH tx_totals AS (
        SELECT t_1.id AS tx_id,
               COALESCE(t_1.total_amount, 0) AS tx_total,
               NULLIF((SELECT SUM(ti_1.total_price) FROM public.transaction_items ti_1 WHERE ti_1.transaction_id = t_1.id), 0) AS items_sum
        FROM public.transactions t_1
        WHERE t_1.category IN ('sale', 'sale_return')
          AND COALESCE(t_1.is_cancelled, false) = false
          AND t_1.created_at >= v_utc_start AND t_1.created_at < v_utc_end
    ),
    scoped_lines AS (
        SELECT
            (date_trunc(p_interval, t.created_at AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
            t.category,
            COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price) AS net_line_rev,
            COALESCE(ti.fifo_actual_cogs, 0) AS line_cogs
        FROM public.transactions t
        JOIN tx_totals tt ON tt.tx_id = t.id
        JOIN public.transaction_items ti ON ti.transaction_id = t.id
        LEFT JOIN public.products p ON ti.product_id = p.id
        WHERE (p_customer_id IS NULL OR t.party_id = p_customer_id)
          AND (p_brand IS NULL OR p.brand = p_brand OR ti.product_brand = p_brand)
          AND (p_product_id IS NULL OR p.id = p_product_id OR ti.product_id = p_product_id)
    )
    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'date', daily.d_date,
            'revenue', daily.revenue,
            'profit', daily.profit
        )
    ), '[]'::jsonb)
    INTO v_line_chart
    FROM (
        SELECT
            d_date,
            ROUND(SUM(CASE WHEN category = 'sale' THEN net_line_rev ELSE -ABS(net_line_rev) END), 2) AS revenue,
            ROUND(SUM(CASE WHEN category = 'sale' THEN (net_line_rev - line_cogs) ELSE -(ABS(net_line_rev) - line_cogs) END), 2) AS profit
        FROM scoped_lines
        GROUP BY d_date
        ORDER BY d_date ASC
    ) daily;

    -- 2. DONUT CHART DATA (honors ALL filter parameters across all 3 group_by modes)
    WITH tx_totals AS (
        SELECT t_1.id AS tx_id,
               COALESCE(t_1.total_amount, 0) AS tx_total,
               NULLIF((SELECT SUM(ti_1.total_price) FROM public.transaction_items ti_1 WHERE ti_1.transaction_id = t_1.id), 0) AS items_sum
        FROM public.transactions t_1
        WHERE t_1.category IN ('sale', 'sale_return')
          AND COALESCE(t_1.is_cancelled, false) = false
          AND t_1.created_at >= v_utc_start AND t_1.created_at < v_utc_end
    ),
    scoped_donut AS (
        SELECT
            CASE p_group_by
                WHEN 'product' THEN COALESCE(NULLIF(p.name, ''), NULLIF(ti.product_name, ''), 'Produit Inconnu')
                WHEN 'customer' THEN COALESCE(NULLIF(pr.name, ''), 'Client Inconnu')
                ELSE COALESCE(NULLIF(p.brand, ''), NULLIF(ti.product_brand, ''), 'Marque Inconnue')
            END AS label,
            t.category,
            COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price) AS net_line_rev,
            COALESCE(ti.fifo_actual_cogs, 0) AS line_cogs
        FROM public.transactions t
        JOIN tx_totals tt ON tt.tx_id = t.id
        JOIN public.transaction_items ti ON ti.transaction_id = t.id
        LEFT JOIN public.products p ON ti.product_id = p.id
        LEFT JOIN public.profiles pr ON t.party_id = pr.id
        WHERE (p_customer_id IS NULL OR t.party_id = p_customer_id)
          AND (p_brand IS NULL OR p.brand = p_brand OR ti.product_brand = p_brand)
          AND (p_product_id IS NULL OR p.id = p_product_id OR ti.product_id = p_product_id)
    )
    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'label', donut.label,
            'revenue', donut.revenue,
            'profit', donut.profit
        )
    ), '[]'::jsonb)
    INTO v_donut_chart
    FROM (
        SELECT
            label,
            ROUND(SUM(CASE WHEN category = 'sale' THEN net_line_rev ELSE -ABS(net_line_rev) END), 2) AS revenue,
            ROUND(SUM(CASE WHEN category = 'sale' THEN (net_line_rev - line_cogs) ELSE -(ABS(net_line_rev) - line_cogs) END), 2) AS profit
        FROM scoped_donut
        GROUP BY label
        ORDER BY revenue DESC
        LIMIT 10
    ) donut;

    RETURN jsonb_build_object(
        'line_chart', v_line_chart,
        'donut_chart', v_donut_chart
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_dashboard_analytics(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_client_ids uuid[] DEFAULT NULL::uuid[],
    p_target_product_ids uuid[] DEFAULT NULL::uuid[],
    p_target_brands text[] DEFAULT NULL::text[],
    p_donut_grouping text DEFAULT 'Marque'::text,
    p_target_wilayas integer[] DEFAULT NULL::integer[],
    p_target_communes integer[] DEFAULT NULL::integer[]
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
    v_sales JSONB;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    WITH tx_totals AS (
        SELECT t_1.id AS tx_id,
               COALESCE(t_1.total_amount, 0) AS tx_total,
               NULLIF((SELECT SUM(ti_1.total_price) FROM public.transaction_items ti_1 WHERE ti_1.transaction_id = t_1.id), 0) AS items_sum
        FROM public.transactions t_1
        WHERE t_1.category IN ('sale', 'sale_return')
          AND COALESCE(t_1.is_cancelled, false) = false
          AND t_1.created_at >= v_utc_start AND t_1.created_at < v_utc_end
    ),
    base_sales AS (
        SELECT
            t.id AS tx_id,
            t.created_at,
            t.category,
            t.party_id,
            ti.product_id,
            ti.product_name,
            COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price) AS net_line_rev,
            COALESCE(ti.fifo_actual_cogs, 0) AS line_cogs,
            p.name AS prod_name,
            p.brand AS prod_brand,
            c.name AS cat_name,
            pr.name AS party_name,
            pr.wilaya_id,
            pr.commune_id,
            w.wilaya_name_latin,
            cm.commune_name_latin
        FROM public.transactions t
        JOIN tx_totals tt ON tt.tx_id = t.id
        JOIN public.transaction_items ti ON ti.transaction_id = t.id
        LEFT JOIN public.products p ON ti.product_id = p.id
        LEFT JOIN public.profiles pr ON t.party_id = pr.id
        LEFT JOIN public.categories c ON p.category_id = c.id
        LEFT JOIN public.wilayas w ON pr.wilaya_id = w.wilaya_id
        LEFT JOIN public.communes cm ON pr.commune_id = cm.commune_id
        WHERE (p_target_client_ids IS NULL OR t.party_id = ANY(p_target_client_ids))
          AND (p_target_product_ids IS NULL OR ti.product_id = ANY(p_target_product_ids))
          AND (p_target_brands IS NULL OR p.brand = ANY(p_target_brands))
          AND (p_target_wilayas IS NULL OR pr.wilaya_id = ANY(p_target_wilayas))
          AND (p_target_communes IS NULL OR pr.commune_id = ANY(p_target_communes))
    )
    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('date', d_date, 'revenue', revenue, 'profit', profit, 'expenses', expenses))
            FROM (
                SELECT
                    d_date,
                    ROUND(SUM(revenue), 2) AS revenue,
                    ROUND(SUM(profit), 2) AS profit,
                    ROUND(SUM(expenses), 2) AS expenses
                FROM (
                    SELECT
                        (date_trunc(p_interval, bs.created_at AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
                        SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END) AS revenue,
                        SUM(CASE WHEN bs.category = 'sale' THEN (bs.net_line_rev - bs.line_cogs) ELSE -(ABS(bs.net_line_rev) - bs.line_cogs) END) AS profit,
                        0::numeric AS expenses
                    FROM base_sales bs
                    GROUP BY 1

                    UNION ALL

                    SELECT
                        (date_trunc(p_interval, ct.timestamp AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
                        0::numeric AS revenue,
                        0::numeric AS profit,
                        SUM(ct.amount) AS expenses
                    FROM public.cash_transactions ct
                    WHERE ct.type = 'expense'
                      AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
                      AND NOT EXISTS (
                          SELECT 1 FROM public.cash_transactions rev
                          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
                      )
                    GROUP BY 1
                ) sub
                GROUP BY 1 ORDER BY 1 ASC
            ) line
        ), '[]'::jsonb),

        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue))
            FROM (
                SELECT
                    CASE p_donut_grouping
                        WHEN 'Produit' THEN COALESCE(NULLIF(bs.prod_name, ''), NULLIF(bs.product_name, ''), 'Produit Inconnu')
                        WHEN 'Client' THEN COALESCE(NULLIF(bs.party_name, ''), 'Client Inconnu')
                        WHEN 'Catégorie' THEN COALESCE(NULLIF(bs.cat_name, ''), 'Catégorie Inconnue')
                        WHEN 'Wilaya' THEN COALESCE(NULLIF(bs.wilaya_name_latin, ''), 'Wilaya Inconnue')
                        WHEN 'Commune' THEN COALESCE(NULLIF(bs.commune_name_latin, ''), 'Commune Inconnue')
                        ELSE COALESCE(NULLIF(bs.prod_brand, ''), 'Marque Inconnue')
                    END AS label,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END), 2) AS revenue
                FROM base_sales bs
                GROUP BY 1 ORDER BY 2 DESC LIMIT 10
            ) donut
        ), '[]'::jsonb),

        'best_days_by_weekday', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue, 'sales_count', sales_count))
            FROM (
                SELECT
                    trim(to_char(bs.created_at AT TIME ZONE 'Africa/Algiers', 'Day')) AS label,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END), 2) AS revenue,
                    COUNT(DISTINCT bs.tx_id) FILTER (WHERE bs.category = 'sale') AS sales_count
                FROM base_sales bs
                GROUP BY 1 ORDER BY 2 DESC
            ) wd
        ), '[]'::jsonb),

        'best_days_by_date', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue, 'sales_count', sales_count))
            FROM (
                SELECT
                    to_char((bs.created_at AT TIME ZONE 'Africa/Algiers')::DATE, 'DD/MM/YYYY') AS label,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END), 2) AS revenue,
                    COUNT(DISTINCT bs.tx_id) FILTER (WHERE bs.category = 'sale') AS sales_count
                FROM base_sales bs
                GROUP BY 1 ORDER BY 2 DESC LIMIT 10
            ) dt
        ), '[]'::jsonb),

        'top_products', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue, 'profit', profit))
            FROM (
                SELECT
                    COALESCE(NULLIF(bs.product_name, ''), NULLIF(bs.prod_name, ''), 'Produit Inconnu') AS label,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END), 2) AS revenue,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN (bs.net_line_rev - bs.line_cogs) ELSE -(ABS(bs.net_line_rev) - bs.line_cogs) END), 2) AS profit
                FROM base_sales bs
                GROUP BY 1 ORDER BY 2 DESC LIMIT 10
            ) tp
        ), '[]'::jsonb),

        'top_clients', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue))
            FROM (
                SELECT
                    COALESCE(NULLIF(bs.party_name, ''), 'Client Inconnu') AS label,
                    ROUND(SUM(CASE WHEN bs.category = 'sale' THEN bs.net_line_rev ELSE -ABS(bs.net_line_rev) END), 2) AS revenue
                FROM base_sales bs
                GROUP BY 1 ORDER BY 2 DESC LIMIT 10
            ) tc
        ), '[]'::jsonb)
    ) INTO v_sales;

    RETURN v_sales;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_analytics_sales(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_client_id uuid DEFAULT NULL::uuid,
    p_target_product_id uuid DEFAULT NULL::uuid,
    p_target_brand text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
    v_sales JSONB;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    WITH tx_totals AS (
        SELECT t_1.id AS tx_id,
               COALESCE(t_1.total_amount, 0) AS tx_total,
               NULLIF((SELECT SUM(ti_1.total_price) FROM public.transaction_items ti_1 WHERE ti_1.transaction_id = t_1.id), 0) AS items_sum
        FROM public.transactions t_1
        WHERE t_1.category IN ('sale', 'sale_return')
          AND COALESCE(t_1.is_cancelled, false) = false
          AND t_1.created_at >= v_utc_start AND t_1.created_at < v_utc_end
    ),
    scoped AS (
        SELECT
            (date_trunc(p_interval, t.created_at AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
            t.category,
            COALESCE(NULLIF(p.brand, ''), NULLIF(ti.product_brand, ''), 'Marque Inconnue') AS brand_label,
            COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price) AS net_line_rev,
            COALESCE(ti.fifo_actual_cogs, 0) AS line_cogs
        FROM public.transactions t
        JOIN tx_totals tt ON tt.tx_id = t.id
        JOIN public.transaction_items ti ON ti.transaction_id = t.id
        LEFT JOIN public.products p ON ti.product_id = p.id
        WHERE (p_target_client_id IS NULL OR t.party_id = p_target_client_id)
          AND (p_target_product_id IS NULL OR ti.product_id = p_target_product_id)
          AND (p_target_brand IS NULL OR p.brand = p_target_brand OR ti.product_brand = p_target_brand)
    )
    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('date', d_date, 'revenue', revenue, 'profit', profit))
            FROM (
                SELECT
                    d_date,
                    ROUND(SUM(CASE WHEN category = 'sale' THEN net_line_rev ELSE -ABS(net_line_rev) END), 2) AS revenue,
                    ROUND(SUM(CASE WHEN category = 'sale' THEN (net_line_rev - line_cogs) ELSE -(ABS(net_line_rev) - line_cogs) END), 2) AS profit
                FROM scoped
                GROUP BY 1 ORDER BY 1 ASC
            ) line
        ), '[]'::jsonb),

        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue))
            FROM (
                SELECT
                    brand_label AS label,
                    ROUND(SUM(CASE WHEN category = 'sale' THEN net_line_rev ELSE -ABS(net_line_rev) END), 2) AS revenue
                FROM scoped
                GROUP BY 1 ORDER BY 2 DESC LIMIT 10
            ) donut
        ), '[]'::jsonb)
    ) INTO v_sales;

    RETURN v_sales;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_analytics_sales_donut(
    p_start_date date,
    p_end_date date,
    p_group_by text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
    result json;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    IF p_group_by = 'Marque' THEN
        WITH tx_totals AS (
            SELECT t_1.id AS tx_id, COALESCE(t_1.total_amount, 0) AS tx_total,
                   NULLIF((SELECT SUM(ti_1.total_price) FROM public.transaction_items ti_1 WHERE ti_1.transaction_id = t_1.id), 0) AS items_sum
            FROM public.transactions t_1
            WHERE t_1.category IN ('sale', 'sale_return')
              AND COALESCE(t_1.is_cancelled, false) = false
              AND t_1.created_at >= v_utc_start AND t_1.created_at < v_utc_end
        ),
        RankedData AS (
            SELECT
                COALESCE(NULLIF(ti.product_brand, ''), 'Inconnu') AS label,
                ROUND(SUM(CASE WHEN t.category = 'sale' THEN COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price) ELSE -ABS(ti.total_price) END), 2) AS revenue
            FROM public.transaction_items ti
            JOIN public.transactions t ON ti.transaction_id = t.id
            JOIN tx_totals tt ON tt.tx_id = t.id
            GROUP BY 1
            HAVING SUM(CASE WHEN t.category = 'sale' THEN COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price) ELSE -ABS(ti.total_price) END) > 0
        ),
        TopN AS (SELECT label, revenue FROM RankedData ORDER BY revenue DESC LIMIT 4),
        Others AS (SELECT 'Autres' AS label, ROUND(SUM(revenue), 2) AS revenue FROM RankedData WHERE label NOT IN (SELECT label FROM TopN))
        SELECT json_agg(t) INTO result FROM (
            SELECT * FROM TopN
            UNION ALL
            SELECT * FROM Others WHERE revenue IS NOT NULL AND revenue > 0
            ORDER BY revenue DESC
        ) t;

    ELSIF p_group_by = 'Catégorie' THEN
        WITH tx_totals AS (
            SELECT t_1.id AS tx_id, COALESCE(t_1.total_amount, 0) AS tx_total,
                   NULLIF((SELECT SUM(ti_1.total_price) FROM public.transaction_items ti_1 WHERE ti_1.transaction_id = t_1.id), 0) AS items_sum
            FROM public.transactions t_1
            WHERE t_1.category IN ('sale', 'sale_return')
              AND COALESCE(t_1.is_cancelled, false) = false
              AND t_1.created_at >= v_utc_start AND t_1.created_at < v_utc_end
        ),
        RankedData AS (
            SELECT
                COALESCE(NULLIF(c.name, ''), 'Inconnue') AS label,
                ROUND(SUM(CASE WHEN t.category = 'sale' THEN COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price) ELSE -ABS(ti.total_price) END), 2) AS revenue
            FROM public.transaction_items ti
            JOIN public.transactions t ON ti.transaction_id = t.id
            JOIN tx_totals tt ON tt.tx_id = t.id
            LEFT JOIN public.products p ON ti.product_id = p.id
            LEFT JOIN public.categories c ON p.category_id = c.id
            GROUP BY 1
            HAVING SUM(CASE WHEN t.category = 'sale' THEN COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price) ELSE -ABS(ti.total_price) END) > 0
        ),
        TopN AS (SELECT label, revenue FROM RankedData ORDER BY revenue DESC LIMIT 4),
        Others AS (SELECT 'Autres' AS label, ROUND(SUM(revenue), 2) AS revenue FROM RankedData WHERE label NOT IN (SELECT label FROM TopN))
        SELECT json_agg(t) INTO result FROM (
            SELECT * FROM TopN
            UNION ALL
            SELECT * FROM Others WHERE revenue IS NOT NULL AND revenue > 0
            ORDER BY revenue DESC
        ) t;

    ELSIF p_group_by = 'Client' THEN
        WITH RankedData AS (
            SELECT
                COALESCE(NULLIF(pr.name, ''), 'Client Anonyme') AS label,
                ROUND(SUM(CASE WHEN t.category = 'sale' THEN COALESCE(t.total_amount, 0) ELSE -COALESCE(t.total_amount, 0) END), 2) AS revenue
            FROM public.transactions t
            LEFT JOIN public.profiles pr ON t.party_id = pr.id
            WHERE t.category IN ('sale', 'sale_return')
              AND COALESCE(t.is_cancelled, false) = false
              AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
            GROUP BY 1
            HAVING SUM(CASE WHEN t.category = 'sale' THEN COALESCE(t.total_amount, 0) ELSE -COALESCE(t.total_amount, 0) END) > 0
        ),
        TopN AS (SELECT label, revenue FROM RankedData ORDER BY revenue DESC LIMIT 4),
        Others AS (SELECT 'Autres' AS label, ROUND(SUM(revenue), 2) AS revenue FROM RankedData WHERE label NOT IN (SELECT label FROM TopN))
        SELECT json_agg(t) INTO result FROM (
            SELECT * FROM TopN
            UNION ALL
            SELECT * FROM Others WHERE revenue IS NOT NULL AND revenue > 0
            ORDER BY revenue DESC
        ) t;
    ELSE
        result := '[]'::json;
    END IF;

    RETURN COALESCE(result, '[]'::json);
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_analytics_purchases(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_supplier_id uuid DEFAULT NULL::uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_result JSONB;
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('date', d_date, 'purchase_cost', purchase_cost, 'expense_cost', expense_cost))
            FROM (
                SELECT
                    d_date,
                    ROUND(SUM(purchase_cost), 2) AS purchase_cost,
                    ROUND(SUM(expense_cost), 2) AS expense_cost
                FROM (
                    SELECT
                        (date_trunc(p_interval, t.created_at AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
                        SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) WHEN t.category = 'purchase_return' THEN -COALESCE(t.total_amount, 0) ELSE 0 END) AS purchase_cost,
                        0::numeric AS expense_cost
                    FROM public.transactions t
                    WHERE t.category IN ('purchase', 'purchase_return')
                      AND COALESCE(t.is_cancelled, false) = false
                      AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
                      AND (p_target_supplier_id IS NULL OR t.party_id = p_target_supplier_id)
                    GROUP BY 1

                    UNION ALL

                    SELECT
                        (date_trunc(p_interval, ct.timestamp AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
                        0::numeric AS purchase_cost,
                        SUM(ct.amount) AS expense_cost
                    FROM public.cash_transactions ct
                    WHERE ct.type = 'expense'
                      AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
                      AND (p_target_supplier_id IS NULL)
                      AND NOT EXISTS (
                          SELECT 1 FROM public.cash_transactions rev
                          WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
                      )
                    GROUP BY 1
                ) sub
                GROUP BY 1 ORDER BY 1 ASC
            ) line
        ), '[]'::jsonb),

        'donut_suppliers', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'cost', cost))
            FROM (
                SELECT
                    COALESCE(NULLIF(pr.name, ''), 'Fournisseur Inconnu') AS label,
                    ROUND(SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) ELSE -COALESCE(t.total_amount, 0) END), 2) AS cost
                FROM public.transactions t
                LEFT JOIN public.profiles pr ON t.party_id = pr.id
                WHERE t.category IN ('purchase', 'purchase_return')
                  AND COALESCE(t.is_cancelled, false) = false
                  AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
                  AND (p_target_supplier_id IS NULL OR t.party_id = p_target_supplier_id)
                GROUP BY 1
                HAVING SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) ELSE -COALESCE(t.total_amount, 0) END) > 0
                ORDER BY 2 DESC LIMIT 10
            ) donut1
        ), '[]'::jsonb),

        'donut_expenses', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'cost', cost))
            FROM (
                SELECT
                    COALESCE(ec.name, 'Divers') AS label,
                    ROUND(SUM(ct.amount), 2) AS cost
                FROM public.cash_transactions ct
                LEFT JOIN public.expense_categories ec ON ct.expense_category_id = ec.id
                WHERE ct.type = 'expense'
                  AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
                  AND (p_target_supplier_id IS NULL)
                  AND NOT EXISTS (
                      SELECT 1 FROM public.cash_transactions rev
                      WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
                  )
                GROUP BY 1 ORDER BY 2 DESC LIMIT 10
            ) donut2
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_analytics_expenses(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_result JSONB;
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('date', d_date, 'expense_cost', expense_cost))
            FROM (
                SELECT
                    (date_trunc(p_interval, ct.timestamp AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
                    ROUND(SUM(ct.amount), 2) AS expense_cost
                FROM public.cash_transactions ct
                WHERE ct.type = 'expense'
                  AND ct.timestamp >= v_utc_start
                  AND ct.timestamp < v_utc_end
                  AND NOT EXISTS (
                      SELECT 1 FROM public.cash_transactions rev
                      WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
                  )
                GROUP BY 1 ORDER BY 1 ASC
            ) line
        ), '[]'::jsonb),

        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'cost', cost))
            FROM (
                SELECT
                    COALESCE(ec.name, 'Divers') AS label,
                    ROUND(SUM(ct.amount), 2) AS cost
                FROM public.cash_transactions ct
                LEFT JOIN public.expense_categories ec ON ct.expense_category_id = ec.id
                WHERE ct.type = 'expense'
                  AND ct.timestamp >= v_utc_start
                  AND ct.timestamp < v_utc_end
                  AND NOT EXISTS (
                      SELECT 1 FROM public.cash_transactions rev
                      WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
                  )
                GROUP BY 1 ORDER BY 2 DESC LIMIT 10
            ) donut
        ), '[]'::jsonb),

        'top_expenses', COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'Id', sub.id,
                    'Amount', sub.amount,
                    'Title', sub.title,
                    'Timestamp', sub.timestamp,
                    'ExpenseCategoryName', COALESCE(sub.name, 'Divers')
                )
            )
            FROM (
                SELECT ct.id, ROUND(ct.amount, 2) AS amount, ct.title, ct.timestamp, ec.name
                FROM public.cash_transactions ct
                LEFT JOIN public.expense_categories ec ON ct.expense_category_id = ec.id
                WHERE ct.type = 'expense'
                  AND ct.timestamp >= v_utc_start
                  AND ct.timestamp < v_utc_end
                  AND NOT EXISTS (
                      SELECT 1 FROM public.cash_transactions rev
                      WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
                  )
                ORDER BY ct.amount DESC
                LIMIT 15
            ) sub
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_analytics_inventory(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_brand text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_result JSONB;
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            WITH recursive_dates AS (
                SELECT generate_series(p_start_date::timestamp, p_end_date::timestamp, '1 day'::interval)::date AS d_date
            ),
            daily_deltas AS (
                SELECT
                    (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
                    SUM(
                        CASE
                            WHEN t.category = 'purchase' THEN COALESCE(ti.total_price, 0)
                            WHEN t.category = 'sale' THEN -COALESCE(ti.fifo_actual_cogs, 0)
                            WHEN t.category = 'sale_return' THEN COALESCE(ti.fifo_actual_cogs, 0)
                            WHEN t.category = 'purchase_return' THEN -COALESCE(ti.fifo_actual_cogs, 0)
                            WHEN t.category = 'income' AND t.source = 'inventory' THEN COALESCE(ti.total_price, 0)
                            WHEN t.category = 'expense' AND t.source = 'inventory' THEN -COALESCE(ti.fifo_actual_cogs, 0)
                            ELSE 0
                        END
                    ) AS daily_val
                FROM public.transactions t
                JOIN public.transaction_items ti ON ti.transaction_id = t.id
                LEFT JOIN public.products p ON ti.product_id = p.id
                WHERE COALESCE(t.is_cancelled, false) = false
                  AND (
                      t.category IN ('sale', 'purchase', 'sale_return', 'purchase_return')
                      OR (t.category IN ('income', 'expense') AND t.source = 'inventory')
                  )
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
                  AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
                GROUP BY 1
            ),
            base_balance AS (
                SELECT COALESCE(SUM(
                    CASE
                        WHEN t.category = 'purchase' THEN COALESCE(ti.total_price, 0)
                        WHEN t.category = 'sale' THEN -COALESCE(ti.fifo_actual_cogs, 0)
                        WHEN t.category = 'sale_return' THEN COALESCE(ti.fifo_actual_cogs, 0)
                        WHEN t.category = 'purchase_return' THEN -COALESCE(ti.fifo_actual_cogs, 0)
                        WHEN t.category = 'income' AND t.source = 'inventory' THEN COALESCE(ti.total_price, 0)
                        WHEN t.category = 'expense' AND t.source = 'inventory' THEN -COALESCE(ti.fifo_actual_cogs, 0)
                        ELSE 0
                    END
                ), 0) AS start_val
                FROM public.transactions t
                JOIN public.transaction_items ti ON ti.transaction_id = t.id
                LEFT JOIN public.products p ON ti.product_id = p.id
                WHERE COALESCE(t.is_cancelled, false) = false
                  AND (
                      t.category IN ('sale', 'purchase', 'sale_return', 'purchase_return')
                      OR (t.category IN ('income', 'expense') AND t.source = 'inventory')
                  )
                  AND (p_target_brand IS NULL OR p.brand = p_target_brand)
                  AND t.created_at < v_utc_start
            )
            SELECT jsonb_agg(jsonb_build_object('date', res.d_date, 'stock_value', res.cumulative_value))
            FROM (
                SELECT
                    r.d_date,
                    ROUND((SELECT start_val FROM base_balance) + SUM(COALESCE(d.daily_val, 0)) OVER (ORDER BY r.d_date ASC), 2) AS cumulative_value
                FROM recursive_dates r
                LEFT JOIN daily_deltas d ON r.d_date = d.d_date
            ) res
        ), '[]'::jsonb),

        -- FIFO batch valuation by brand (reconciles directly with get_current_inventory_value)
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
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_analytics_liquidity(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_account_id uuid DEFAULT NULL::uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_result JSONB;
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            WITH recursive_dates AS (
                SELECT generate_series(p_start_date::timestamp, p_end_date::timestamp, '1 day'::interval)::date AS d_date
            ),
            daily_deltas AS (
                SELECT
                    (t.timestamp AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
                    SUM(CASE WHEN t.is_inflow THEN t.amount ELSE -t.amount END) AS daily_net
                FROM public.cash_transactions t
                LEFT JOIN public.cash_registers r ON t.register_id = r.id
                WHERE t.timestamp >= v_utc_start AND t.timestamp < v_utc_end
                  AND (p_target_account_id IS NULL OR t.register_id = p_target_account_id OR r.driver_id = p_target_account_id)
                GROUP BY 1
            ),
            base_balance AS (
                SELECT COALESCE(SUM(CASE WHEN t.is_inflow THEN t.amount ELSE -t.amount END), 0) AS start_bal
                FROM public.cash_transactions t
                LEFT JOIN public.cash_registers r ON t.register_id = r.id
                WHERE t.timestamp < v_utc_start
                  AND (p_target_account_id IS NULL OR t.register_id = p_target_account_id OR r.driver_id = p_target_account_id)
            )
            SELECT jsonb_agg(jsonb_build_object('date', res.d_date, 'balance', res.cumulative_balance))
            FROM (
                SELECT
                    r.d_date,
                    ROUND((SELECT start_bal FROM base_balance) + SUM(COALESCE(d.daily_net, 0)) OVER (ORDER BY r.d_date ASC), 2) AS cumulative_balance
                FROM recursive_dates r
                LEFT JOIN daily_deltas d ON r.d_date = d.d_date
            ) res
        ), '[]'::jsonb),

        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'balance', balance))
            FROM (
                SELECT
                    COALESCE(NULLIF(pr.name, ''), 'Mouvements Directs') AS label,
                    ROUND(SUM(CASE WHEN t.is_inflow THEN t.amount ELSE -t.amount END), 2) AS balance
                FROM public.cash_transactions t
                LEFT JOIN public.cash_registers r ON t.register_id = r.id
                LEFT JOIN public.profiles pr ON r.driver_id = pr.id
                WHERE t.timestamp < v_utc_end
                  AND (p_target_account_id IS NULL OR t.register_id = p_target_account_id OR r.driver_id = p_target_account_id)
                GROUP BY 1
                HAVING SUM(CASE WHEN t.is_inflow THEN t.amount ELSE -t.amount END) > 0
                ORDER BY balance DESC LIMIT 10
            ) donut
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_analytics_debts(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_client_id uuid DEFAULT NULL::uuid,
    p_target_supplier_id uuid DEFAULT NULL::uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_result JSONB;
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    SELECT jsonb_build_object(
        'customer_line_chart', COALESCE((
            WITH recursive_dates AS (
                SELECT generate_series(p_start_date::timestamp, p_end_date::timestamp, '1 day'::interval)::date AS d_date
            ),
            daily_deltas AS (
                SELECT
                    (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
                    SUM(
                        CASE
                            WHEN COALESCE(t.is_cancelled, false) THEN 0
                            WHEN t.category = 'sale' THEN (t.total_amount - COALESCE(t.amount_paid, 0))
                            WHEN t.category = 'sale_return' THEN -(t.total_amount - COALESCE(t.amount_paid, 0))
                            WHEN t.category = 'customer_payment' THEN -t.total_amount
                            ELSE 0
                        END
                    ) AS daily_val
                FROM public.transactions t
                WHERE t.category IN ('sale', 'sale_return', 'customer_payment')
                  AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
                  AND (p_target_client_id IS NULL OR t.party_id = p_target_client_id)
                GROUP BY 1
            ),
            base_balance AS (
                SELECT COALESCE(SUM(
                    CASE
                        WHEN COALESCE(t.is_cancelled, false) THEN 0
                        WHEN t.category = 'sale' THEN (t.total_amount - COALESCE(t.amount_paid, 0))
                        WHEN t.category = 'sale_return' THEN -(t.total_amount - COALESCE(t.amount_paid, 0))
                        WHEN t.category = 'customer_payment' THEN -t.total_amount
                        ELSE 0
                    END
                ), 0) AS start_val
                FROM public.transactions t
                WHERE t.category IN ('sale', 'sale_return', 'customer_payment')
                  AND t.created_at < v_utc_start
                  AND (p_target_client_id IS NULL OR t.party_id = p_target_client_id)
            )
            SELECT jsonb_agg(jsonb_build_object('date', res.d_date, 'debt_value', res.cumulative_value))
            FROM (
                SELECT
                    r.d_date,
                    ROUND((SELECT start_val FROM base_balance) + SUM(COALESCE(d.daily_val, 0)) OVER (ORDER BY r.d_date ASC), 2) AS cumulative_value
                FROM recursive_dates r
                LEFT JOIN daily_deltas d ON r.d_date = d.d_date
            ) res
        ), '[]'::jsonb),

        'customer_donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'debt_value', debt_value))
            FROM (
                SELECT
                    COALESCE(NULLIF(name, ''), 'Client Inconnu') AS label,
                    ROUND(total_debt, 2) AS debt_value
                FROM public.profiles
                WHERE role = 'customer'
                  AND total_debt > 0
                  AND (p_target_client_id IS NULL OR id = p_target_client_id)
                ORDER BY debt_value DESC LIMIT 10
            ) donut1
        ), '[]'::jsonb),

        'supplier_line_chart', COALESCE((
            WITH recursive_dates AS (
                SELECT generate_series(p_start_date::timestamp, p_end_date::timestamp, '1 day'::interval)::date AS d_date
            ),
            daily_deltas AS (
                SELECT
                    (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
                    SUM(
                        CASE
                            WHEN COALESCE(t.is_cancelled, false) THEN 0
                            WHEN t.category = 'purchase' THEN (t.total_amount - COALESCE(t.amount_paid, 0))
                            WHEN t.category = 'purchase_return' THEN -(t.total_amount - COALESCE(t.amount_paid, 0))
                            WHEN t.category = 'supplier_payment' THEN -t.total_amount
                            ELSE 0
                        END
                    ) AS daily_val
                FROM public.transactions t
                WHERE t.category IN ('purchase', 'purchase_return', 'supplier_payment')
                  AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
                  AND (p_target_supplier_id IS NULL OR t.party_id = p_target_supplier_id)
                GROUP BY 1
            ),
            base_balance AS (
                SELECT COALESCE(SUM(
                    CASE
                        WHEN COALESCE(t.is_cancelled, false) THEN 0
                        WHEN t.category = 'purchase' THEN (t.total_amount - COALESCE(t.amount_paid, 0))
                        WHEN t.category = 'purchase_return' THEN -(t.total_amount - COALESCE(t.amount_paid, 0))
                        WHEN t.category = 'supplier_payment' THEN -t.total_amount
                        ELSE 0
                    END
                ), 0) AS start_val
                FROM public.transactions t
                WHERE t.category IN ('purchase', 'purchase_return', 'supplier_payment')
                  AND t.created_at < v_utc_start
                  AND (p_target_supplier_id IS NULL OR t.party_id = p_target_supplier_id)
            )
            SELECT jsonb_agg(jsonb_build_object('date', res.d_date, 'debt_value', res.cumulative_value))
            FROM (
                SELECT
                    r.d_date,
                    ROUND((SELECT start_val FROM base_balance) + SUM(COALESCE(d.daily_val, 0)) OVER (ORDER BY r.d_date ASC), 2) AS cumulative_value
                FROM recursive_dates r
                LEFT JOIN daily_deltas d ON r.d_date = d.d_date
            ) res
        ), '[]'::jsonb),

        'supplier_donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'debt_value', debt_value))
            FROM (
                SELECT
                    COALESCE(NULLIF(name, ''), 'Fournisseur Inconnu') AS label,
                    ROUND(total_debt, 2) AS debt_value
                FROM public.profiles
                WHERE role = 'supplier'
                  AND total_debt > 0
                  AND (p_target_supplier_id IS NULL OR id = p_target_supplier_id)
                ORDER BY debt_value DESC LIMIT 10
            ) donut2
        ), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_360_bi_analytics(
    p_start_date date,
    p_end_date date,
    p_interval text DEFAULT 'day'::text,
    p_target_client_id uuid DEFAULT NULL::uuid,
    p_target_supplier_id uuid DEFAULT NULL::uuid,
    p_target_account_id uuid DEFAULT NULL::uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
    v_utc_start TIMESTAMPTZ;
    v_utc_end TIMESTAMPTZ;
    v_sales JSONB;
    v_purchases JSONB;
    v_liquidity JSONB;
    v_stock JSONB;
    v_expenses JSONB;
    v_customer_debts JSONB;
    v_supplier_debts JSONB;
BEGIN
    v_utc_start := COALESCE(p_start_date, '1970-01-01'::DATE)::TIMESTAMP AT TIME ZONE 'Africa/Algiers';
    v_utc_end := (COALESCE(p_end_date, '2100-01-01'::DATE) + INTERVAL '1 day')::TIMESTAMP AT TIME ZONE 'Africa/Algiers';

    -- 1. SALES DOMAIN (prorates header discount, excludes cancelled)
    WITH tx_totals AS (
        SELECT t_1.id AS tx_id, COALESCE(t_1.total_amount, 0) AS tx_total,
               NULLIF((SELECT SUM(ti_1.total_price) FROM public.transaction_items ti_1 WHERE ti_1.transaction_id = t_1.id), 0) AS items_sum
        FROM public.transactions t_1
        WHERE t_1.category IN ('sale', 'sale_return')
          AND COALESCE(t_1.is_cancelled, false) = false
          AND t_1.created_at >= v_utc_start AND t_1.created_at < v_utc_end
          AND (p_target_client_id IS NULL OR t_1.party_id = p_target_client_id)
    ),
    scoped_sales AS (
        SELECT
            (date_trunc(p_interval, t.created_at AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
            t.category,
            COALESCE(NULLIF(p.brand, ''), NULLIF(ti.product_brand, ''), 'Marque Inconnue') AS brand_label,
            COALESCE(ti.total_price * (tt.tx_total / tt.items_sum), ti.total_price) AS net_line_rev,
            COALESCE(ti.fifo_actual_cogs, 0) AS line_cogs
        FROM public.transactions t
        JOIN tx_totals tt ON tt.tx_id = t.id
        JOIN public.transaction_items ti ON ti.transaction_id = t.id
        LEFT JOIN public.products p ON ti.product_id = p.id
    )
    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('date', d_date, 'revenue', revenue, 'profit', profit))
            FROM (
                SELECT
                    d_date,
                    ROUND(SUM(CASE WHEN category = 'sale' THEN net_line_rev ELSE -ABS(net_line_rev) END), 2) AS revenue,
                    ROUND(SUM(CASE WHEN category = 'sale' THEN (net_line_rev - line_cogs) ELSE -(ABS(net_line_rev) - line_cogs) END), 2) AS profit
                FROM scoped_sales
                GROUP BY 1 ORDER BY 1 ASC
            ) line
        ), '[]'::jsonb),
        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'revenue', revenue))
            FROM (
                SELECT
                    brand_label AS label,
                    ROUND(SUM(CASE WHEN category = 'sale' THEN net_line_rev ELSE -ABS(net_line_rev) END), 2) AS revenue
                FROM scoped_sales
                GROUP BY 1 ORDER BY 2 DESC LIMIT 10
            ) donut
        ), '[]'::jsonb)
    ) INTO v_sales;

    -- 2. PURCHASES DOMAIN (subtracts purchase_return, excludes cancelled)
    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('date', d_date, 'cost', cost))
            FROM (
                SELECT
                    (date_trunc(p_interval, t.created_at AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
                    ROUND(SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) ELSE -COALESCE(t.total_amount, 0) END), 2) AS cost
                FROM public.transactions t
                WHERE t.category IN ('purchase', 'purchase_return')
                  AND COALESCE(t.is_cancelled, false) = false
                  AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
                  AND (p_target_supplier_id IS NULL OR t.party_id = p_target_supplier_id)
                GROUP BY 1 ORDER BY 1 ASC
            ) line
        ), '[]'::jsonb),
        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'cost', cost))
            FROM (
                SELECT
                    COALESCE(NULLIF(pr.name, ''), 'Fournisseur Inconnu') AS label,
                    ROUND(SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) ELSE -COALESCE(t.total_amount, 0) END), 2) AS cost
                FROM public.transactions t
                LEFT JOIN public.profiles pr ON t.party_id = pr.id
                WHERE t.category IN ('purchase', 'purchase_return')
                  AND COALESCE(t.is_cancelled, false) = false
                  AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
                  AND (p_target_supplier_id IS NULL OR t.party_id = p_target_supplier_id)
                GROUP BY 1
                HAVING SUM(CASE WHEN t.category = 'purchase' THEN COALESCE(t.total_amount, 0) ELSE -COALESCE(t.total_amount, 0) END) > 0
                ORDER BY 2 DESC LIMIT 10
            ) donut
        ), '[]'::jsonb)
    ) INTO v_purchases;

    -- 3. TOTAL LIQUIDITY DOMAIN (uses cash_transactions cash-basis ledger)
    v_liquidity := public.get_analytics_liquidity(p_start_date, p_end_date, p_interval, p_target_account_id);

    -- 4. STOCK VALUE DOMAIN (uses FIFO batches & inventory movements)
    v_stock := public.get_analytics_inventory(p_start_date, p_end_date, p_interval, NULL);

    -- 5. EXPENSES DOMAIN (uses cash_transactions type = 'expense', excludes reversals)
    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('date', d_date, 'expense_cost', expense_cost))
            FROM (
                SELECT
                    (date_trunc(p_interval, ct.timestamp AT TIME ZONE 'Africa/Algiers'))::TIMESTAMP AS d_date,
                    ROUND(SUM(ct.amount), 2) AS expense_cost
                FROM public.cash_transactions ct
                WHERE ct.type = 'expense'
                  AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
                  AND NOT EXISTS (
                      SELECT 1 FROM public.cash_transactions rev
                      WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
                  )
                GROUP BY 1 ORDER BY 1 ASC
            ) line
        ), '[]'::jsonb),
        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'expense_cost', cost))
            FROM (
                SELECT
                    COALESCE(ec.name, 'Divers') AS label,
                    ROUND(SUM(ct.amount), 2) AS cost
                FROM public.cash_transactions ct
                LEFT JOIN public.expense_categories ec ON ct.expense_category_id = ec.id
                WHERE ct.type = 'expense'
                  AND ct.timestamp >= v_utc_start AND ct.timestamp < v_utc_end
                  AND NOT EXISTS (
                      SELECT 1 FROM public.cash_transactions rev
                      WHERE rev.linked_transaction_id = ct.id AND rev.type = 'reversal'
                  )
                GROUP BY 1 ORDER BY cost DESC LIMIT 10
            ) donut
        ), '[]'::jsonb)
    ) INTO v_expenses;

    -- 6 & 7. CUSTOMER & SUPPLIER DEBTS (net unpaid delta, excluding cancelled)
    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            WITH recursive_dates AS (
                SELECT generate_series(p_start_date::timestamp, p_end_date::timestamp, '1 day'::interval)::date AS d_date
            ),
            daily_deltas AS (
                SELECT
                    (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
                    SUM(
                        CASE
                            WHEN COALESCE(t.is_cancelled, false) THEN 0
                            WHEN t.category = 'sale' THEN (t.total_amount - COALESCE(t.amount_paid, 0))
                            WHEN t.category = 'sale_return' THEN -(t.total_amount - COALESCE(t.amount_paid, 0))
                            WHEN t.category = 'customer_payment' THEN -t.total_amount
                            ELSE 0
                        END
                    ) AS daily_val
                FROM public.transactions t
                WHERE t.category IN ('sale', 'sale_return', 'customer_payment')
                  AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
                  AND (p_target_client_id IS NULL OR t.party_id = p_target_client_id)
                GROUP BY 1
            ),
            base_balance AS (
                SELECT COALESCE(SUM(
                    CASE
                        WHEN COALESCE(t.is_cancelled, false) THEN 0
                        WHEN t.category = 'sale' THEN (t.total_amount - COALESCE(t.amount_paid, 0))
                        WHEN t.category = 'sale_return' THEN -(t.total_amount - COALESCE(t.amount_paid, 0))
                        WHEN t.category = 'customer_payment' THEN -t.total_amount
                        ELSE 0
                    END
                ), 0) AS start_val
                FROM public.transactions t
                WHERE t.category IN ('sale', 'sale_return', 'customer_payment')
                  AND t.created_at < v_utc_start
                  AND (p_target_client_id IS NULL OR t.party_id = p_target_client_id)
            )
            SELECT jsonb_agg(jsonb_build_object('date', res.d_date, 'debt_amount', res.cumulative_value))
            FROM (
                SELECT
                    r.d_date,
                    ROUND((SELECT start_val FROM base_balance) + SUM(COALESCE(d.daily_val, 0)) OVER (ORDER BY r.d_date ASC), 2) AS cumulative_value
                FROM recursive_dates r
                LEFT JOIN daily_deltas d ON r.d_date = d.d_date
            ) res
        ), '[]'::jsonb),
        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'debt_amount', debt_amount))
            FROM (
                SELECT
                    COALESCE(NULLIF(name, ''), 'Client Inconnu') AS label,
                    ROUND(total_debt, 2) AS debt_amount
                FROM public.profiles
                WHERE role = 'customer' AND total_debt > 0
                  AND (p_target_client_id IS NULL OR id = p_target_client_id)
                ORDER BY total_debt DESC LIMIT 10
            ) donut
        ), '[]'::jsonb)
    ) INTO v_customer_debts;

    SELECT jsonb_build_object(
        'line_chart', COALESCE((
            WITH recursive_dates AS (
                SELECT generate_series(p_start_date::timestamp, p_end_date::timestamp, '1 day'::interval)::date AS d_date
            ),
            daily_deltas AS (
                SELECT
                    (t.created_at AT TIME ZONE 'Africa/Algiers')::DATE AS d_date,
                    SUM(
                        CASE
                            WHEN COALESCE(t.is_cancelled, false) THEN 0
                            WHEN t.category = 'purchase' THEN (t.total_amount - COALESCE(t.amount_paid, 0))
                            WHEN t.category = 'purchase_return' THEN -(t.total_amount - COALESCE(t.amount_paid, 0))
                            WHEN t.category = 'supplier_payment' THEN -t.total_amount
                            ELSE 0
                        END
                    ) AS daily_val
                FROM public.transactions t
                WHERE t.category IN ('purchase', 'purchase_return', 'supplier_payment')
                  AND t.created_at >= v_utc_start AND t.created_at < v_utc_end
                  AND (p_target_supplier_id IS NULL OR t.party_id = p_target_supplier_id)
                GROUP BY 1
            ),
            base_balance AS (
                SELECT COALESCE(SUM(
                    CASE
                        WHEN COALESCE(t.is_cancelled, false) THEN 0
                        WHEN t.category = 'purchase' THEN (t.total_amount - COALESCE(t.amount_paid, 0))
                        WHEN t.category = 'purchase_return' THEN -(t.total_amount - COALESCE(t.amount_paid, 0))
                        WHEN t.category = 'supplier_payment' THEN -t.total_amount
                        ELSE 0
                    END
                ), 0) AS start_val
                FROM public.transactions t
                WHERE t.category IN ('purchase', 'purchase_return', 'supplier_payment')
                  AND t.created_at < v_utc_start
                  AND (p_target_supplier_id IS NULL OR t.party_id = p_target_supplier_id)
            )
            SELECT jsonb_agg(jsonb_build_object('date', res.d_date, 'debt_amount', res.cumulative_value))
            FROM (
                SELECT
                    r.d_date,
                    ROUND((SELECT start_val FROM base_balance) + SUM(COALESCE(d.daily_val, 0)) OVER (ORDER BY r.d_date ASC), 2) AS cumulative_value
                FROM recursive_dates r
                LEFT JOIN daily_deltas d ON r.d_date = d.d_date
            ) res
        ), '[]'::jsonb),
        'donut_chart', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('label', label, 'debt_amount', debt_amount))
            FROM (
                SELECT
                    COALESCE(NULLIF(name, ''), 'Fournisseur Inconnu') AS label,
                    ROUND(total_debt, 2) AS debt_amount
                FROM public.profiles
                WHERE role = 'supplier' AND total_debt > 0
                  AND (p_target_supplier_id IS NULL OR id = p_target_supplier_id)
                ORDER BY total_debt DESC LIMIT 10
            ) donut
        ), '[]'::jsonb)
    ) INTO v_supplier_debts;

    RETURN jsonb_build_object(
        'sales', v_sales,
        'purchases', v_purchases,
        'liquidity', v_liquidity,
        'stock', v_stock,
        'expenses', v_expenses,
        'customer_debts', v_customer_debts,
        'supplier_debts', v_supplier_debts
    );
END;
$function$;
