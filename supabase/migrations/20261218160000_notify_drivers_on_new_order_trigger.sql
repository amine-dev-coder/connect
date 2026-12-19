-- ============================================================================
-- Notify drivers via public.send_notification when a customer inserts a
-- new 'pending' order in public.orders (safe non-blocking AFTER INSERT trigger)
-- ============================================================================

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

DROP TRIGGER IF EXISTS trg_notify_drivers_on_new_order ON public.orders;
CREATE TRIGGER trg_notify_drivers_on_new_order
    AFTER INSERT ON public.orders
    FOR EACH ROW
    WHEN (NEW.status = 'pending')
    EXECUTE FUNCTION public.notify_drivers_on_new_order_fn();

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_publication_tables
        WHERE pubname = 'supabase_realtime'
          AND schemaname = 'public'
          AND tablename = 'orders'
    ) THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.orders;
    END IF;
EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'Could not alter supabase_realtime for public.orders: %', SQLERRM;
END $$;

NOTIFY pgrst, 'reload schema';
