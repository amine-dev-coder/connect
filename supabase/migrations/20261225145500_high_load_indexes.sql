-- High-load performance indexes for single-company production scaling:
-- 1. Speed up cash register live balance & audit queries (eliminate cash_transactions seq scans)
-- 2. Partial indexes on active (> 0) and deficit (< 0) FIFO inventory batches
-- 3. Composite active-transaction filter index covering is_cancelled, category, created_at DESC

CREATE INDEX IF NOT EXISTS idx_cash_transactions_register_id
    ON public.cash_transactions (register_id);

CREATE INDEX IF NOT EXISTS idx_inventory_batches_active_product
    ON public.inventory_batches (product_id)
    WHERE remaining_quantity > 0;

CREATE INDEX IF NOT EXISTS idx_inventory_batches_deficit_product
    ON public.inventory_batches (product_id)
    WHERE remaining_quantity < 0;

CREATE INDEX IF NOT EXISTS idx_transactions_cancelled_cat_created
    ON public.transactions (is_cancelled, category, created_at DESC);

ANALYZE public.cash_transactions;
ANALYZE public.inventory_batches;
ANALYZE public.transactions;
