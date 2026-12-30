-- A discounted damaged-stock resale is posted as one canonical POS transaction
-- containing exactly one product line sourced from exactly one quarantine batch.
-- Enforce that source invariant so Sales Return and POS reversal cannot select
-- an arbitrary batch when restoring the sold quantity.
DO $preflight$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.damaged_stock_dispositions
    WHERE action = 'discounted_resale'
      AND transaction_id IS NOT NULL
    GROUP BY company_id, transaction_id
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION
      'Cannot enforce damaged-resale source invariant: a POS transaction has multiple discounted-resale dispositions; reconcile source allocations first';
  END IF;
END
$preflight$;

CREATE UNIQUE INDEX IF NOT EXISTS damaged_stock_dispositions_one_resale_source_per_transaction
  ON public.damaged_stock_dispositions(company_id, transaction_id)
  WHERE action = 'discounted_resale'
    AND transaction_id IS NOT NULL;
