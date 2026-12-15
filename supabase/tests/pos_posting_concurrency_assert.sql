DO $assert$
BEGIN
  IF (SELECT stock_qty FROM public.products WHERE id='30000000-0000-4000-8000-000000000004') <> 0 THEN
    RAISE EXCEPTION 'Concurrent POS race did not decrement final stock exactly once';
  END IF;
  IF (
    SELECT count(*)
    FROM public.transaction_items ti
    WHERE ti.product_id='30000000-0000-4000-8000-000000000004'
  ) <> 1 THEN
    RAISE EXCEPTION 'Concurrent POS race posted other than one sale for the final unit';
  END IF;
  RAISE NOTICE 'Concurrent POS checkout stock-lock assertion passed.';
END;
$assert$;
