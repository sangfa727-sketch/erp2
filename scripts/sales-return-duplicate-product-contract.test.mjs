import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const migration = readFileSync(
  new URL('../supabase/migrations/20261226230000_sales_return_duplicate_product_lines.sql', import.meta.url),
  'utf8',
).toLowerCase();

test('Sales Return aggregates all original rows for a repeated POS product', () => {
  assert.match(migration, /sum\(ti\.quantity\)/);
  assert.match(migration, /count\(distinct ti\.unit_price\)/);
  assert.match(migration, /count\(distinct coalesce\(ti\.cost_at_sale,0\)\)/);
  assert.match(migration, /original sale has inconsistent price or cost snapshots/);
  assert.match(migration, /v_qty>\(v_original_qty-coalesce\(v_already_returned,0\)\)/);
  assert.doesNotMatch(migration, /select ti\.quantity,ti\.unit_price,ti\.cost_at_sale/);
});

test('Sales Return still binds return price and COGS to the source snapshot', () => {
  assert.match(migration, /abs\(v_input_price-v_price\)>0\.01/);
  assert.match(migration, /v_cogs:=v_cogs\+\(v_qty\*coalesce\(v_cost,0\)\)/);
});
