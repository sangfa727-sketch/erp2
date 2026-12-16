-- Client-side product creation must never establish opening inventory or choose its primary key.
-- GRN and trusted SECURITY DEFINER workflows remain able to create products
-- with zero stock and to post received stock atomically.
REVOKE INSERT ON TABLE public.products FROM PUBLIC, anon, authenticated;
REVOKE INSERT (id, stock_qty) ON TABLE public.products FROM PUBLIC, anon, authenticated;

GRANT INSERT (
  company_id,
  category_id,
  sku,
  name,
  base_cost,
  landing_cost,
  selling_price,
  reorder_level,
  is_deleted,
  unit,
  min_selling_price,
  max_selling_price,
  ai_price_negotiable
) ON TABLE public.products TO authenticated;
