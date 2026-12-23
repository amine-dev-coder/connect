-- Phase B: Synced Dead-Code & Snapshot Pipeline Cleanup
-- Pre-flight rollback snapshot saved prior to execution.
-- All Desktop, Mobile, and Postgres callers verified at 0 before drop.

-- 1. Drop FIFO snapshot write-amplification trigger, helper RPCs, and snapshot table
DROP TRIGGER IF EXISTS trg_inventory_snapshot_batches ON public.inventory_batches;
DROP FUNCTION IF EXISTS public.update_inventory_batch_deltas();
DROP FUNCTION IF EXISTS public.get_inventory_value_at_date(date);
DROP FUNCTION IF EXISTS public.get_inventory_30_day_trend();
DROP FUNCTION IF EXISTS public.get_inventory_value_breakdown();
DROP TABLE IF EXISTS public.inventory_value_snapshots;

-- 2. Drop unused analytics / revenue views
DROP VIEW IF EXISTS public.v_daily_fifo_profit;
DROP VIEW IF EXISTS public.transaction_gross_revenue;

-- 3. Drop legacy / superseded RPCs (public.get_analytics_pnl already absent in public)
DROP FUNCTION IF EXISTS public.get_fifo_profit(
    p_date_range text,
    p_seller_id uuid,
    p_product_brand text,
    p_start_date date,
    p_end_date date
);
DROP FUNCTION IF EXISTS public.get_drivers_sales_overview(p_local_today date);
DROP FUNCTION IF EXISTS public.get_driver_timeframe_stats(
    p_driver_id uuid,
    p_timeframe text,
    p_local_now timestamp with time zone
);
DROP FUNCTION IF EXISTS public.register_customer_payment(
    p_customer_id uuid,
    p_amount numeric,
    p_method text,
    p_notes text,
    p_user_id uuid
);
DROP FUNCTION IF EXISTS public.register_supplier_payment(
    p_supplier_id uuid,
    p_amount numeric,
    p_method text,
    p_notes text,
    p_user_id uuid
);
DROP FUNCTION IF EXISTS public.update_supplier_debt(
    p_supplier_id uuid,
    p_delta numeric
);
