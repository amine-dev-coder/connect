-- ============================================================================
-- Fix handle_new_auth_user() to populate name, phone, address, and role
-- cleanly on public.profiles from auth.users metadata.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.handle_new_auth_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_email TEXT;
    v_name TEXT;
    v_phone TEXT;
    v_address TEXT;
    v_role TEXT;
BEGIN
    v_email := COALESCE(
        NULLIF(TRIM(NEW.email), ''),
        NULLIF(TRIM(NEW.raw_user_meta_data->>'email'), ''),
        ''
    );

    v_name := COALESCE(
        NULLIF(TRIM(NEW.raw_user_meta_data->>'full_name'), ''),
        NULLIF(TRIM(NEW.raw_user_meta_data->>'name'), ''),
        NULLIF(split_part(v_email, '@', 1), ''),
        NULLIF(TRIM(NEW.raw_user_meta_data->>'phone'), ''),
        NULLIF(TRIM(NEW.phone), ''),
        'Utilisateur'
    );

    v_phone := COALESCE(
        NULLIF(TRIM(NEW.raw_user_meta_data->>'phone'), ''),
        NULLIF(TRIM(NEW.phone), '')
    );

    v_address := NULLIF(TRIM(NEW.raw_user_meta_data->>'address'), '');

    -- Prevent self-escalation via client-editable raw_user_meta_data:
    -- honor role only if explicitly stamped in server-only raw_app_meta_data,
    -- otherwise default to 'customer'.
    v_role := COALESCE(
        NULLIF(TRIM(NEW.raw_app_meta_data->>'role'), ''),
        'customer'
    );
    IF v_role NOT IN ('customer', 'driver', 'admin', 'supplier') THEN
        v_role := 'customer';
    END IF;

    INSERT INTO public.profiles (
        id, name, email, phone, address, role, created_at
    ) VALUES (
        NEW.id,
        v_name,
        v_email,
        v_phone,
        v_address,
        v_role,
        NOW()
    )
    ON CONFLICT (id) DO UPDATE
    SET email   = COALESCE(NULLIF(EXCLUDED.email, ''), public.profiles.email),
        name    = COALESCE(NULLIF(TRIM(EXCLUDED.name), ''), public.profiles.name),
        phone   = COALESCE(EXCLUDED.phone, public.profiles.phone),
        address = COALESCE(EXCLUDED.address, public.profiles.address);

    RETURN NEW;
END;
$function$;
