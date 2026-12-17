\set ON_ERROR_STOP on

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN
    CREATE ROLE anon NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN
    CREATE ROLE authenticated NOLOGIN;
  END IF;
END
$roles$;

GRANT USAGE ON SCHEMA public TO anon, authenticated;

CREATE TABLE public.products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  category_id integer,
  sku text,
  name text NOT NULL,
  base_cost numeric(18,4) NOT NULL DEFAULT 0,
  landing_cost numeric(18,4) NOT NULL DEFAULT 0,
  selling_price numeric(18,2) NOT NULL DEFAULT 0,
  reorder_level numeric(18,2) NOT NULL DEFAULT 0,
  is_deleted boolean NOT NULL DEFAULT false,
  unit text NOT NULL DEFAULT 'pcs',
  min_selling_price numeric,
  max_selling_price numeric,
  ai_price_negotiable boolean NOT NULL DEFAULT false,
  stock_qty numeric(18,2) NOT NULL DEFAULT 0
);

-- Simulate the broad legacy client INSERT grant that the migration must remove.
GRANT INSERT ON public.products TO PUBLIC, anon, authenticated;
