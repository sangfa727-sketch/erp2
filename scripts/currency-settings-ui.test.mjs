import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const settings = readFileSync("src/app/settings/page.tsx", "utf8");
const panel = readFileSync(
  "src/components/settings/CurrencySettingsPanel.tsx",
  "utf8",
);
const migration = readFileSync(
  "supabase/migrations/20261219210000_multi_currency_fx_foundation.sql",
  "utf8",
);

test("Currency Settings is exposed only to Owner or Finance-authorized users", () => {
  assert.match(settings, /id: 'currency'.*Currency & Exchange Rates/);
  assert.match(
    settings,
    /if \(tab\.id === 'currency'\) return actorIsOwner \|\| canManageFxRates/,
  );
  assert.match(
    settings,
    /canManageFxRates = actorIsOwner \|\| actorPermissions\.includes\('finance'\)/,
  );
  assert.match(
    settings,
    /canConfigure=\{actorIsOwner\} canManageRates=\{canManageFxRates\}/,
  );
});

test("Functional currency is configured through the owner-only one-time RPC", () => {
  assert.match(panel, /rpc_owner_set_functional_currency/);
  assert.match(
    migration,
    /Only active Company Owner may configure functional currency/,
  );
  assert.match(
    migration,
    /Functional currency already configured and cannot be changed/,
  );
  assert.doesNotMatch(
    panel,
    /from\(['"]company_currency_settings['"]\)\.(insert|update|upsert|delete)/,
  );
});

test("FX rates are submitted and reviewed only through guarded RPCs", () => {
  assert.match(panel, /rpc_submit_fx_rate/);
  assert.match(panel, /rpc_review_fx_rate/);
  assert.match(panel, /crypto\.randomUUID\(\)/);
  assert.match(panel, /p_reason: reason/);
  assert.match(migration, /Submitter cannot review their own FX rate/);
  assert.match(migration, /Reviewed FX rates are immutable/);
  assert.doesNotMatch(
    panel,
    /from\(['"]fx_rates['"]\)\.(insert|update|upsert|delete)/,
  );
  assert.doesNotMatch(
    panel,
    /from\(['"]fx_rate_events['"]\)\.(insert|update|upsert|delete)/,
  );
});

test("FX reads are explicitly scoped to the active company and bounded", () => {
  assert.match(panel, /eq\(['"]company_id['"], cid\)/);
  assert.match(panel, /\.limit\(100\)/);
  assert.match(
    migration,
    /company_id=\(SELECT public\.current_company_id\(\)\)/,
  );
});
