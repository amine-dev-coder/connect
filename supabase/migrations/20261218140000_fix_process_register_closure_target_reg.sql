-- ============================================================================
-- Fix missing FROM-clause entry for table "arg_target_reg" (42P01) in
-- public.process_register_closure by using v_target_reg.id
-- ============================================================================
CREATE OR REPLACE FUNCTION public.process_register_closure(
    arg_source_register_id uuid,
    arg_target_register_id uuid,
    arg_expected_balance numeric,
    arg_actual_balance numeric,
    arg_discrepancy_reason text,
    arg_source_title text,
    arg_target_title text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_caller_id UUID := auth.uid();
    v_source_reg RECORD;
    v_target_reg RECORD;
    v_clean_actual NUMERIC(15,2);
    v_server_expected NUMERIC(15,2);
    v_discrepancy NUMERIC(15,2);
    v_out_id UUID;
    v_in_id UUID;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Authentification requise.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = v_caller_id AND p.role = 'admin'
    ) THEN
        RAISE EXCEPTION 'Accès refusé : seule la direction (Admin) peut effectuer une clôture exceptionnelle avec écart.';
    END IF;

    v_clean_actual := ROUND(COALESCE(arg_actual_balance, 0), 2);
    IF v_clean_actual < 0 THEN
        RAISE EXCEPTION 'Le solde réel de clôture ne peut pas être négatif.';
    END IF;

    IF arg_source_register_id = arg_target_register_id THEN
        RAISE EXCEPTION 'La caisse source et la caisse cible doivent être distinctes.';
    END IF;

    PERFORM 1
    FROM public.cash_registers
    WHERE id IN (arg_source_register_id, arg_target_register_id)
    ORDER BY id ASC
    FOR UPDATE;

    SELECT * INTO v_source_reg FROM public.cash_registers WHERE id = arg_source_register_id;
    SELECT * INTO v_target_reg FROM public.cash_registers WHERE id = arg_target_register_id;

    IF v_source_reg.id IS NULL OR v_target_reg.id IS NULL THEN
        RAISE EXCEPTION 'Caisse source ou cible introuvable.';
    END IF;

    IF v_source_reg.type = 'admin' THEN
        RAISE EXCEPTION 'La caisse Admin permanente ne peut pas être clôturée.';
    END IF;

    IF v_source_reg.is_closed OR COALESCE(v_source_reg.status, 'open') = 'closed' THEN
        RAISE EXCEPTION 'La caisse source est déjà clôturée.';
    END IF;

    IF v_target_reg.is_closed OR COALESCE(v_target_reg.status, 'open') != 'open' THEN
        RAISE EXCEPTION 'La caisse de destination est clôturée.';
    END IF;

    v_server_expected := ROUND(
        COALESCE(v_source_reg.opening_balance, 0) +
        COALESCE((SELECT SUM(CASE WHEN is_inflow THEN amount ELSE -amount END) FROM public.cash_transactions WHERE register_id = arg_source_register_id), 0),
        2
    );

    v_discrepancy := ROUND(v_clean_actual - v_server_expected, 2);

    IF v_discrepancy != 0 AND NULLIF(TRIM(COALESCE(arg_discrepancy_reason, '')), '') IS NULL THEN
        RAISE EXCEPTION 'Un motif d''écart est obligatoire lorsque le montant compté diffère du solde attendu.';
    END IF;

    IF v_discrepancy < 0 THEN
        INSERT INTO public.cash_transactions (
            register_id, title, amount, is_inflow, category
        ) VALUES (
            arg_source_register_id, 'Ajustement: Manquant (Clôture)', ABS(v_discrepancy), false, 'expense'
        );
    ELSIF v_discrepancy > 0 THEN
        INSERT INTO public.cash_transactions (
            register_id, title, amount, is_inflow, category
        ) VALUES (
            arg_source_register_id, 'Ajustement: Excédent (Clôture)', ABS(v_discrepancy), true, 'surplus'
        );
    END IF;

    IF v_clean_actual > 0 THEN
        v_out_id := gen_random_uuid();
        v_in_id := gen_random_uuid();

        INSERT INTO public.cash_transactions (
            id, register_id, title, amount, is_inflow, type, category, linked_transaction_id
        ) VALUES (
            v_out_id, arg_source_register_id, COALESCE(NULLIF(arg_source_title, ''), 'Remise Sortante (Clôture Exceptionnelle)'), v_clean_actual, false, 'transfer_out', 'transfer_out', NULL
        );

        INSERT INTO public.cash_transactions (
            id, register_id, title, amount, is_inflow, type, category, linked_transaction_id
        ) VALUES (
            v_in_id, v_target_reg.id, COALESCE(NULLIF(arg_target_title, ''), 'Remise Entrante (Clôture Exceptionnelle)'), v_clean_actual, true, 'transfer_in', 'transfer_in', v_out_id
        );

        UPDATE public.cash_transactions SET linked_transaction_id = v_in_id WHERE id = v_out_id;
    END IF;

    UPDATE public.cash_registers
    SET is_closed = true,
        status = 'closed',
        closed_at = NOW(),
        actual_closing_balance = v_clean_actual,
        discrepancy_amount = v_discrepancy,
        discrepancy_reason = NULLIF(TRIM(arg_discrepancy_reason), '')
    WHERE id = arg_source_register_id;

    INSERT INTO public.cash_register_audit_log (
        cash_register_id, action_type, performed_by, reason, metadata
    ) VALUES (
        arg_source_register_id,
        'ADMIN_EXCEPTIONAL_CLOSURE',
        v_caller_id,
        COALESCE(NULLIF(TRIM(arg_discrepancy_reason), ''), 'Clôture exceptionnelle Admin'),
        jsonb_build_object(
            'server_expected_balance', v_server_expected,
            'actual_closing_balance', v_clean_actual,
            'discrepancy_amount', v_discrepancy,
            'target_register_id', v_target_reg.id
        )
    );
END;
$function$;

NOTIFY pgrst, 'reload schema';
