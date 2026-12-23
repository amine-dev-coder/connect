-- Restore stock_actuel maintenance trigger on inventory_batches
-- Phase B removed update_inventory_batch_deltas() which handled BOTH snapshot deltas (unused)
-- AND keeping products.stock_actuel synchronized with SUM(inventory_batches.remaining_quantity).
-- This lean replacement maintains products.stock_actuel with zero snapshot table writes.

CREATE OR REPLACE FUNCTION public.sync_product_stock_from_batch_deltas()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_delta_qty NUMERIC := 0;
    v_product_id UUID;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_delta_qty := COALESCE(NEW.remaining_quantity, 0);
        v_product_id := NEW.product_id;
    ELSIF TG_OP = 'UPDATE' THEN
        IF NEW.product_id IS DISTINCT FROM OLD.product_id THEN
            IF COALESCE(OLD.remaining_quantity, 0) <> 0 THEN
                UPDATE public.products
                SET stock_actuel = COALESCE(stock_actuel, 0) - ROUND(OLD.remaining_quantity)::INTEGER
                WHERE id = OLD.product_id;
            END IF;
            IF COALESCE(NEW.remaining_quantity, 0) <> 0 THEN
                UPDATE public.products
                SET stock_actuel = COALESCE(stock_actuel, 0) + ROUND(NEW.remaining_quantity)::INTEGER
                WHERE id = NEW.product_id;
            END IF;
            RETURN NULL;
        END IF;

        v_delta_qty := COALESCE(NEW.remaining_quantity, 0) - COALESCE(OLD.remaining_quantity, 0);
        v_product_id := NEW.product_id;
    ELSIF TG_OP = 'DELETE' THEN
        v_delta_qty := -COALESCE(OLD.remaining_quantity, 0);
        v_product_id := OLD.product_id;
    END IF;

    IF v_delta_qty <> 0 THEN
        UPDATE public.products
        SET stock_actuel = COALESCE(stock_actuel, 0) + ROUND(v_delta_qty)::INTEGER
        WHERE id = v_product_id;
    END IF;

    RETURN NULL;
END;
$function$;

DROP TRIGGER IF EXISTS trg_inventory_batches_sync_stock ON public.inventory_batches;
CREATE TRIGGER trg_inventory_batches_sync_stock
AFTER INSERT OR DELETE OR UPDATE OF remaining_quantity, product_id
ON public.inventory_batches
FOR EACH ROW
EXECUTE FUNCTION public.sync_product_stock_from_batch_deltas();
