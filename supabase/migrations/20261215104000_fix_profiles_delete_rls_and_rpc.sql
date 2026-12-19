-- Fix missing DELETE RLS policy on public.profiles and add atomic ledger-safe delete_party_profile RPC.
-- Previously, public.profiles had SELECT/INSERT/UPDATE policies only, causing PostgREST DELETE
-- requests for customers and suppliers to silently delete 0 rows (HTTP 204) without raising an error.

-- 1. Allow admins to delete customer and supplier profiles directly via RLS
DROP POLICY IF EXISTS "Admins can delete customer and supplier profiles" ON public.profiles;
CREATE POLICY "Admins can delete customer and supplier profiles"
ON public.profiles
FOR DELETE
TO authenticated
USING (
    role IN ('customer', 'supplier')
    AND EXISTS (
        SELECT 1
        FROM public.profiles admin_p
        WHERE admin_p.id = (SELECT auth.uid())
          AND admin_p.role = 'admin'
    )
);

-- 2. Atomic ledger-safe deletion RPC for customers and suppliers
CREATE OR REPLACE FUNCTION public.delete_party_profile(p_party_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller UUID;
    v_is_admin BOOLEAN := false;
    v_profile RECORD;
BEGIN
    v_caller := (SELECT auth.uid());
    IF v_caller IS NOT NULL THEN
        SELECT EXISTS (
            SELECT 1 FROM public.profiles
            WHERE id = v_caller AND role = 'admin'
        ) INTO v_is_admin;

        IF NOT v_is_admin THEN
            RAISE EXCEPTION 'Accès refusé : seuls les administrateurs peuvent supprimer un profil.';
        END IF;
    END IF;

    IF p_party_id IS NULL THEN
        RAISE EXCEPTION 'Identifiant du profil manquant.';
    END IF;

    SELECT id, name, role, ROUND(COALESCE(total_debt, 0), 2) AS total_debt
    INTO v_profile
    FROM public.profiles
    WHERE id = p_party_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Profil introuvable ou déjà supprimé.';
    END IF;

    IF v_profile.role NOT IN ('customer', 'supplier') THEN
        RAISE EXCEPTION 'Impossible de supprimer un compte utilisateur système (%).', v_profile.role;
    END IF;

    IF ABS(v_profile.total_debt) > 0.009 THEN
        RAISE EXCEPTION 'Impossible de supprimer « % » car son solde actuel est de % DA.', v_profile.name, v_profile.total_debt;
    END IF;

    IF EXISTS (SELECT 1 FROM public.transactions WHERE party_id = p_party_id) THEN
        RAISE EXCEPTION 'Impossible de supprimer « % » car des transactions financières y sont liées.', v_profile.name;
    END IF;

    IF EXISTS (SELECT 1 FROM public.pre_orders WHERE party_id = p_party_id) THEN
        RAISE EXCEPTION 'Impossible de supprimer « % » car des devis, avoirs ou bons de commande y sont liés.', v_profile.name;
    END IF;

    IF EXISTS (SELECT 1 FROM public.orders WHERE customer_id = p_party_id) THEN
        RAISE EXCEPTION 'Impossible de supprimer « % » car des commandes mobiles y sont liées.', v_profile.name;
    END IF;

    DELETE FROM public.profiles WHERE id = p_party_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Échec de la suppression du profil « % ».', v_profile.name;
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'deleted_id', p_party_id,
        'deleted_name', v_profile.name
    );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.delete_party_profile(uuid) TO authenticated;
