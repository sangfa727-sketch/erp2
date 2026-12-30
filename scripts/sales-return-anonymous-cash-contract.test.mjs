import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const page = readFileSync(
  new URL('../src/app/sales-return/page.tsx', import.meta.url),
  'utf8',
);
const postingMigration = readFileSync(
  new URL('../supabase/migrations/20261226230000_sales_return_duplicate_product_lines.sql', import.meta.url),
  'utf8',
);

test('Sales Return requires a customer only for credit refunds', () => {
  assert.match(page, /modal\.refund_method === 'credit' && !modal\.customer_id/);
  assert.match(page, /p_customer_id: modal\.customer_id \|\| null/);
  assert.match(page, /modal\.refund_method === 'credit' \? ' \*' : ' \(Cash refund တွင် မလိုအပ်ပါ\)'/);
});

test('Sales Return cash refund remains bound to the original sale and a valid bank account', () => {
  assert.match(postingMigration, /if v_tx\.customer_id is distinct from p_customer_id then/);
  assert.match(postingMigration, /if v_method='credit' and p_customer_id is null then/);
  assert.match(postingMigration, /if v_method='cash' then\s+if p_bank_account_id is null then raise exception 'Bank\/cash account is required for cash refund'/);
});
