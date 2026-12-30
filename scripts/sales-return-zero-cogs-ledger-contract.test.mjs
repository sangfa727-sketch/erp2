import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const migration = readFileSync(
  new URL('../supabase/migrations/20261231120000_sales_return_zero_cogs_ledger_guard.sql', import.meta.url),
  'utf8',
);

test('Sales Return omits zero-value inventory and COGS ledger rows', () => {
  assert.match(migration, /if v_cogs > 0 then[\s\S]*?'1200',v_cogs[\s\S]*?'5000',0,v_cogs[\s\S]*?end if;/);
  assert.match(migration, /ledger integrity guard rejects zero-value rows[\s\S]*?source cost is zero/);
});
