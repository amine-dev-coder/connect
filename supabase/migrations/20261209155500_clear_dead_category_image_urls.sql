-- Clear unreachable image_url entries pointing to deleted Supabase project
UPDATE public.categories
SET image_url = NULL
WHERE image_url ILIKE '%rtztyxmxmmpwqqsiqxkc.supabase.co%';
