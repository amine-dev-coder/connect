-- ============================================================================
-- Customer Mode E2E Hotfix:
--   1. Re-attach on_auth_user_created trigger on auth.users -> handle_new_auth_user()
--   2. Return OLD on TG_OP = 'DELETE' in trg_protect_orders_mutation_fn()
-- ============================================================================

-- 1. Ensure self-signup automatically populates public.profiles (including wilaya_id & commune_id)
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
    AFTER INSERT ON auth.users
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_new_auth_user();

-- 2. Fix BEFORE DELETE trigger returning NEW (NULL) instead of OLD
CREATE OR REPLACE FUNCTION public.trg_protect_orders_mutation_fn()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF current_user IN ('authenticated', 'anon') AND NOT public._is_admin_caller() THEN
        IF TG_OP = 'DELETE' THEN
            RAISE EXCEPTION 'Accès refusé : seuls les administrateurs peuvent supprimer des commandes.';
        ELSIF TG_OP = 'UPDATE' THEN
            IF OLD.status IN ('delivered', 'cancelled') THEN
                RAISE EXCEPTION 'Modification interdite : commande déjà finalisée (%).', OLD.status;
            END IF;

            IF NOT public._is_staff_caller() THEN
                IF NOT (
                    OLD.customer_id = (SELECT auth.uid())
                    AND COALESCE(OLD.status, 'pending') = 'pending'
                    AND NEW.status = 'cancelled'
                ) THEN
                    RAISE EXCEPTION 'Accès refusé : transition de statut non autorisée.';
                END IF;

                IF NEW.items IS DISTINCT FROM OLD.items
                   OR NEW.total_amount IS DISTINCT FROM OLD.total_amount
                   OR NEW.paid_amount IS DISTINCT FROM OLD.paid_amount
                   OR NEW.driver_id IS DISTINCT FROM OLD.driver_id
                   OR NEW.seller_id IS DISTINCT FROM OLD.seller_id
                   OR NEW.customer_id IS DISTINCT FROM OLD.customer_id
                   OR NEW.delivery_date IS DISTINCT FROM OLD.delivery_date
                   OR NEW.delivered_at IS DISTINCT FROM OLD.delivered_at
                   OR NEW.delivered_by IS DISTINCT FROM OLD.delivered_by
                   OR NEW.created_at IS DISTINCT FROM OLD.created_at
                   OR NEW.client_request_id IS DISTINCT FROM OLD.client_request_id THEN
                    RAISE EXCEPTION 'Accès refusé : un client ne peut pas modifier les articles, le montant ou l''attribution d''une commande.';
                END IF;
            END IF;

            IF NEW.delivered_at IS DISTINCT FROM OLD.delivered_at OR NEW.delivered_by IS DISTINCT FROM OLD.delivered_by THEN
                RAISE EXCEPTION 'Accès refusé : utilisez la validation atomique de livraison.';
            END IF;
        END IF;
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$function$;
