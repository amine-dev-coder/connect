-- ============================================================================
-- FINAL LOCKDOWN: Revoke direct SELECT on public.products.buying_price
-- ============================================================================
-- All cost-bearing catalog/valuation reads now go through SECURITY DEFINER
-- RPCs (`get_products_catalog_delta`, `get_products_workspace`,
-- `get_pos_bootstrap`, `get_purchase_bootstrap`, `get_analytics_inventory`,
-- `get_inventory_value_breakdown`) gated by Admin role or
-- `_driver_has_permission('products.view_buying_price')`.
--
-- PostgreSQL requires revoking table-level SELECT before granting SELECT on
-- every non-cost column, preventing `SELECT *` or `SELECT buying_price` via
-- PostgREST for both `anon` and `authenticated` (including drivers & admins).

REVOKE ALL ON TABLE public.products FROM PUBLIC, anon;
REVOKE SELECT ON TABLE public.products FROM authenticated;
GRANT INSERT, UPDATE, DELETE ON TABLE public.products TO authenticated;
GRANT SELECT (
    id,
    name,
    reference,
    barcode,
    brand,
    category_id,
    image_url,
    pieces_per_carton,
    price_per_unit,
    price_per_carton,
    stock_actuel,
    stock_minimum,
    is_active,
    created_at,
    updated_at
) ON TABLE public.products TO authenticated;
