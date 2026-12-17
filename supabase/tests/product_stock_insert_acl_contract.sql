\set ON_ERROR_STOP on

DO $acl$
BEGIN
  IF has_table_privilege('authenticated','public.products','INSERT') THEN
    RAISE EXCEPTION 'SECURITY: authenticated must not retain table-wide products INSERT';
  END IF;
  IF has_column_privilege('authenticated','public.products','id','INSERT') THEN
    RAISE EXCEPTION 'SECURITY: authenticated must not choose the product primary key';
  END IF;
  IF has_column_privilege('authenticated','public.products','stock_qty','INSERT') THEN
    RAISE EXCEPTION 'SECURITY: authenticated must not establish opening stock directly';
  END IF;
  IF has_column_privilege('authenticated','public.products','landing_cost','INSERT') THEN
    RAISE EXCEPTION 'SECURITY: authenticated must not choose landed inventory valuation directly';
  END IF;
  IF NOT has_column_privilege('authenticated','public.products','company_id','INSERT')
     OR NOT has_column_privilege('authenticated','public.products','name','INSERT')
     OR NOT has_column_privilege('authenticated','public.products','selling_price','INSERT') THEN
    RAISE EXCEPTION 'FUNCTIONAL: authenticated product metadata INSERT grants are missing';
  END IF;
  IF has_table_privilege('anon','public.products','INSERT')
     OR has_column_privilege('anon','public.products','name','INSERT') THEN
    RAISE EXCEPTION 'SECURITY: anon must not insert products';
  END IF;
END
$acl$;

SET ROLE authenticated;
INSERT INTO public.products(company_id,name,sku)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Allowed metadata product','SKU-ACL-1');

DO $denied_client_columns$
BEGIN
  BEGIN
    INSERT INTO public.products(id,company_id,name)
    VALUES ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Forged identity');
    RAISE EXCEPTION 'SECURITY: client unexpectedly inserted an explicit product id';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.products(company_id,name,stock_qty)
    VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Forged opening stock',99);
    RAISE EXCEPTION 'SECURITY: client unexpectedly inserted non-zero opening stock';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.products(company_id,name,landing_cost)
    VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Forged landed valuation',999);
    RAISE EXCEPTION 'SECURITY: client unexpectedly set landed inventory valuation';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END
$denied_client_columns$;
RESET ROLE;

DO $zero_stock_default$
BEGIN
  IF (SELECT count(*) FROM public.products) <> 1
     OR (SELECT stock_qty FROM public.products WHERE sku='SKU-ACL-1') <> 0 THEN
    RAISE EXCEPTION 'DATA INTEGRITY: client product creation must create zero stock only';
  END IF;
END
$zero_stock_default$;

-- Trusted database-owned workflows must still be able to create stock-bearing
-- rows after the client ACL is narrowed.
CREATE OR REPLACE FUNCTION public.test_trusted_stock_create(
  p_company_id uuid, p_name text, p_stock_qty numeric
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp
AS $function$
DECLARE v_id uuid;
BEGIN
  INSERT INTO public.products(company_id,name,stock_qty)
  VALUES(p_company_id,p_name,p_stock_qty)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.test_trusted_stock_create(uuid,text,numeric)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.test_trusted_stock_create(uuid,text,numeric)
  TO authenticated;

SET ROLE authenticated;
SELECT public.test_trusted_stock_create(
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Trusted GRN-like product',7
);
RESET ROLE;

DO $trusted_path$
BEGIN
  IF (SELECT stock_qty FROM public.products WHERE name='Trusted GRN-like product') <> 7 THEN
    RAISE EXCEPTION 'FUNCTIONAL: trusted SECURITY DEFINER stock creation path was broken';
  END IF;
END
$trusted_path$;
