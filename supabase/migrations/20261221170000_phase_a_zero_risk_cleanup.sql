-- Phase A: Zero-Risk SQL Cleanup (Orphan Trigger Functions, Broken/Dead RPCs, Unused Views, Duplicate FK, Redundant Indexes)
-- All items verified with zero live triggers, zero DB callers, and zero Desktop/Mobile callers.
-- Rollback snapshot saved prior to execution.

-- 1. Drop 6 orphaned SECURITY DEFINER trigger functions (no attached pg_trigger; superseded by fifo_trigger_*)
DROP FUNCTION IF EXISTS public.update_stock_on_purchase();
DROP FUNCTION IF EXISTS public.update_stock_on_purchase_delete();
DROP FUNCTION IF EXISTS public.update_stock_on_purchase_update();
DROP FUNCTION IF EXISTS public.update_stock_on_sale();
DROP FUNCTION IF EXISTS public.update_stock_on_sale_delete();
DROP FUNCTION IF EXISTS public.update_stock_on_sale_update();

-- 2. Drop broken RPC referencing dropped public.purchases table
DROP FUNCTION IF EXISTS public.confirm_purchase_payment(
    p_purchase_id uuid,
    p_supplier_id uuid,
    p_total_amount numeric,
    p_paid_amount numeric,
    p_discount numeric,
    p_paid_by uuid
);

-- 3. Drop 2 completely unused views
DROP VIEW IF EXISTS public.pre_orders_with_parties;
DROP VIEW IF EXISTS public.sheet_purchases_view;

-- 4. Drop 9 superseded/zero-caller RPCs
DROP FUNCTION IF EXISTS public.get_360_bi_analytics(
    p_start_date date,
    p_end_date date,
    p_interval text,
    p_target_client_id uuid,
    p_target_supplier_id uuid,
    p_target_account_id uuid
);
DROP FUNCTION IF EXISTS public.get_split_bi_analytics(
    p_start_date date,
    p_end_date date,
    p_customer_id uuid,
    p_brand text,
    p_product_id uuid,
    p_interval text,
    p_group_by text
);
DROP FUNCTION IF EXISTS public.get_analytics_sales_donut(
    p_start_date date,
    p_end_date date,
    p_group_by text
);
DROP FUNCTION IF EXISTS public.get_clients_by_products(p_product_ids uuid[]);
DROP FUNCTION IF EXISTS public.get_today_sales_details(p_driver_id uuid, p_target_date date);
DROP FUNCTION IF EXISTS public.get_total_liquidity();
DROP FUNCTION IF EXISTS public.get_total_purchases(
    p_start_date timestamp with time zone,
    p_end_date timestamp with time zone
);
DROP FUNCTION IF EXISTS public.transfer_cash_between_registers(
    p_source_register_id uuid,
    p_destination_register_id uuid,
    p_amount numeric,
    p_description text
);
DROP FUNCTION IF EXISTS public.update_customer_debt(arg_customer_id uuid, arg_delta numeric);

-- 5. Drop unused 3-arg overload (trg_update_profile_debt calls 4-arg signature directly)
DROP FUNCTION IF EXISTS public.get_transaction_debt_delta(
    p_category text,
    p_total_amount numeric,
    p_amount_paid numeric
);

-- 6. Drop duplicate FK constraint on public.transactions (keep fk_transactions_expense_category ON DELETE SET NULL)
ALTER TABLE public.transactions
    DROP CONSTRAINT IF EXISTS transactions_expense_category_id_fkey;

-- 7. Drop 4 strict-prefix redundant indexes
DROP INDEX IF EXISTS public.idx_transactions_category;
DROP INDEX IF EXISTS public.idx_items_transaction_cogs;
DROP INDEX IF EXISTS public.idx_transaction_items_product_created;
DROP INDEX IF EXISTS public.idx_active_batches;
