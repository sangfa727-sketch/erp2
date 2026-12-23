"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import { createClient } from "@/lib/supabase";
import { getCompanyId } from "@/lib/getCompanyId";

type Currency = {
  currency_code: string;
  currency_name: string;
  minor_unit: number;
};
type Rate = {
  id: string;
  source_currency_code: string;
  functional_currency_code: string;
  effective_date: string;
  rate: number | string;
  rate_source: string;
  source_reference: string | null;
  status: "pending" | "approved" | "rejected";
  submitted_by: string;
  review_reason: string | null;
};

export default function CurrencySettingsPanel({
  canConfigure,
  canManageRates,
}: {
  canConfigure: boolean;
  canManageRates: boolean;
}) {
  const supabase = useMemo(() => createClient(), []);
  const [currencies, setCurrencies] = useState<Currency[]>([]);
  const [functional, setFunctional] = useState("");
  const [configured, setConfigured] = useState("");
  const [rates, setRates] = useState<Rate[]>([]);
  const [currentProfileId, setCurrentProfileId] = useState<string | null>(null);
  const [source, setSource] = useState("");
  const [date, setDate] = useState(() => {
    const now = new Date();
    return new Date(now.getTime() - now.getTimezoneOffset() * 60000)
      .toISOString()
      .slice(0, 10);
  });
  const [rate, setRate] = useState("");
  const [rateSource, setRateSource] = useState("Manual");
  const [reference, setReference] = useState("");
  const [reasons, setReasons] = useState<Record<string, string>>({});
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState("");
  const [error, setError] = useState("");
  const load = useCallback(async () => {
    setLoading(true);
    setError("");
    try {
      const cid = await getCompanyId();
      if (!cid) throw new Error("Company context မရရှိပါ။");
      const { data: authData } = await supabase.auth.getUser();
      let profileId: string | null = null;
      if (authData.user?.id) {
        const { data: profile } = await supabase
          .from("profiles")
          .select("id")
          .eq("auth_user_id", authData.user.id)
          .eq("company_id", cid)
          .eq("is_active", true)
          .eq("is_deleted", false)
          .order("created_at", { ascending: true })
          .order("id", { ascending: true })
          .limit(1)
          .maybeSingle();
        profileId = profile?.id || null;
      }
      setCurrentProfileId(profileId);
      const [c, s, r] = await Promise.all([
        supabase
          .from("currency_master")
          .select("currency_code,currency_name,minor_unit")
          .eq("is_active", true)
          .order("currency_code"),
        supabase
          .from("company_currency_settings")
          .select("functional_currency_code")
          .eq("company_id", cid)
          .maybeSingle(),
        canManageRates
          ? supabase
              .from("fx_rates")
              .select(
                "id,source_currency_code,functional_currency_code,effective_date,rate,rate_source,source_reference,status,submitted_by,review_reason",
              )
              .eq("company_id", cid)
              .order("effective_date", { ascending: false })
              .limit(100)
          : Promise.resolve({ data: [], error: null } as any),
      ]);
      if (c.error) throw c.error;
      if (s.error) throw s.error;
      if (r.error) throw r.error;
      const list = (c.data || []) as Currency[];
      setCurrencies(list);
      const code = s.data?.functional_currency_code || "";
      setConfigured(code);
      setFunctional(
        code ||
          list.find((x) => x.currency_code === "MMK")?.currency_code ||
          list[0]?.currency_code ||
          "",
      );
      setSource(
        list.find((x) => x.currency_code !== code)?.currency_code || "",
      );
      setRates((r.data || []) as Rate[]);
    } catch (e) {
      setError(
        e instanceof Error ? e.message : "Currency Settings load မအောင်မြင်ပါ။",
      );
    } finally {
      setLoading(false);
    }
  }, [canManageRates, supabase]);
  useEffect(() => {
    void load();
  }, [load]);
  const run = async (fn: () => Promise<void>) => {
    setSaving(true);
    setMessage("");
    setError("");
    try {
      await fn();
    } catch (e) {
      setError(e instanceof Error ? e.message : "လုပ်ဆောင်မှု မအောင်မြင်ပါ။");
    } finally {
      setSaving(false);
    }
  };
  const configure = () =>
    run(async () => {
      if (!canConfigure || configured || !functional)
        throw new Error("Owner သာ Functional Currency ကို တစ်ကြိမ်သတ်မှတ်နိုင်ပါသည်။");
      const { data, error } = await supabase.rpc(
        "rpc_owner_set_functional_currency",
        { p_currency_code: functional },
      );
      if (error) throw error;
      if (
        data?.success !== true ||
        data?.functional_currency_code !== functional
      )
        throw new Error("Database confirmation မရရှိပါ။");
      setMessage("Functional Currency သတ်မှတ်ပြီးပါပြီ။ နောက်ကြောင်းပြန်ပြင်ဆင်၍မရပါ။");
      await load();
    });
  const submit = () =>
    run(async () => {
      const rateText = rate.trim();
      if (!configured)
        throw new Error("Owner က Functional Currency အရင်သတ်မှတ်ရပါမည်။");
      if (
        !source ||
        source === configured ||
        !/^\d{1,12}(\.\d{1,12})?$/.test(rateText) ||
        !Number.isFinite(Number(rateText)) ||
        Number(rateText) <= 0
      )
        throw new Error(
          "Currency နှင့် အပေါင်း Exchange Rate (ဒဿမ ၁၂ နေရာအထိ) မှန်ကန်စွာထည့်ပါ။",
        );
      if (
        !date ||
        !rateSource.trim() ||
        rateSource.trim().length > 120 ||
        reference.trim().length > 240
      )
        throw new Error(
          "နေ့စွဲ၊ Rate Source (အများဆုံး 120) နှင့် Reference (အများဆုံး 240) ကို စစ်ဆေးပါ။",
        );
      const { data, error } = await supabase.rpc("rpc_submit_fx_rate", {
        p_source_currency_code: source,
        p_effective_date: date,
        p_rate: rateText,
        p_rate_source: rateSource.trim(),
        p_source_reference: reference.trim() || null,
        p_idempotency_key: crypto.randomUUID(),
      });
      if (error) throw error;
      if (data?.success !== true)
        throw new Error("Rate submit confirmation မရရှိပါ။");
      setRate("");
      setReference("");
      setMessage(
        "Rate ကို Review အတွက် တင်သွင်းပြီးပါပြီ။ Approve မဖြစ်မချင်း conversion တွင် အသုံးမပြုပါ။",
      );
      await load();
    });
  const review = (item: Rate, approve: boolean) =>
    run(async () => {
      const reason = (reasons[item.id] || "").trim();
      if (!reason) throw new Error("Review Reason မဖြစ်မနေထည့်ပါ။");
      const { data, error } = await supabase.rpc("rpc_review_fx_rate", {
        p_fx_rate_id: item.id,
        p_approve: approve,
        p_reason: reason,
      });
      if (error) throw error;
      if (
        data?.success !== true ||
        data?.status !== (approve ? "approved" : "rejected")
      )
        throw new Error("Review confirmation မရရှိပါ။");
      setMessage(
        approve ? "Rate ကို Approve လုပ်ပြီးပါပြီ။" : "Rate ကို Reject လုပ်ပြီးပါပြီ။",
      );
      await load();
    });
  const name = (code: string) =>
    currencies.find((c) => c.currency_code === code)?.currency_name || code;
  const field =
    "w-full min-h-11 rounded-lg border border-line bg-surface-1 px-3 py-2 text-sm";
  return (
    <div className="space-y-5">
      <section className="rounded-xl border border-line bg-surface-1 p-4 space-y-3">
        <div>
          <h3 className="font-semibold text-sm">
            ကုမ္ပဏီ၏ အခြေခံငွေကြေး (Functional Currency)
          </h3>
          <p className="mt-1 text-xs text-ink-muted">
            စာရင်းကိုင်အစီရင်ခံမှုတွင် အသုံးပြုမည့် အဓိကငွေကြေး။ Company Owner က တစ်ကြိမ်သာ သတ်မှတ်နိုင်သည်။
          </p>
        </div>
        {loading ? (
          <p className="text-sm text-ink-muted">ဖတ်နေသည်...</p>
        ) : configured ? (
          <p className="rounded-lg border border-success-border bg-success-bg p-3 text-sm font-semibold">
            {configured} — {name(configured)}
          </p>
        ) : canConfigure ? (
          <>
            <select
              className={field}
              value={functional}
              onChange={(e) => setFunctional(e.target.value)}
            >
              {currencies.map((c) => (
                <option key={c.currency_code} value={c.currency_code}>
                  {c.currency_code} — {c.currency_name}
                </option>
              ))}
            </select>
            <button
              disabled={saving || !functional}
              onClick={configure}
              className="min-h-11 w-full rounded-lg bg-blue-600 p-2 text-sm font-semibold text-white disabled:opacity-50"
            >
              Functional Currency သတ်မှတ်မည်
            </button>
            <p className="text-xs text-warning">
              သတ်မှတ်ပြီးနောက် ပြောင်းလဲခြင်းကို Database က ပိတ်ထားသည်။
            </p>
          </>
        ) : (
          <p className="text-sm text-ink-muted">Company Owner သာ သတ်မှတ်နိုင်ပါသည်။</p>
        )}
      </section>
      {canManageRates && (
        <section className="rounded-xl border border-line bg-surface-1 p-4 space-y-3">
          <h3 className="font-semibold text-sm">Exchange Rate အသစ်ထည့်ရန်</h3>
          <p className="text-xs text-ink-muted">
            Source Currency ၁ ယူနစ်လျှင် Functional Currency ဘယ်လောက်တန်သည်ကို ထည့်ပါ။ ဥပမာ
            1 USD = 3,500 MMK။
          </p>
          {!configured ? (
            <p className="text-sm text-warning">
              Functional Currency မသတ်မှတ်ရသေးပါ။
            </p>
          ) : (
            <>
              <label className="block text-xs">
                Source Currency
                <select
                  className={field}
                  value={source}
                  onChange={(e) => setSource(e.target.value)}
                >
                  {currencies
                    .filter((c) => c.currency_code !== configured)
                    .map((c) => (
                      <option key={c.currency_code} value={c.currency_code}>
                        {c.currency_code} — {c.currency_name}
                      </option>
                    ))}
                </select>
              </label>
              <div className="grid grid-cols-2 gap-3">
                <label className="text-xs">
                  Effective Date
                  <input
                    type="date"
                    className={field}
                    value={date}
                    onChange={(e) => setDate(e.target.value)}
                  />
                </label>
                <label className="text-xs">
                  Rate
                  <input
                    inputMode="decimal"
                    className={field}
                    value={rate}
                    onChange={(e) => setRate(e.target.value)}
                    placeholder="3500.00"
                    maxLength={25}
                  />
                </label>
              </div>
              <label className="block text-xs">
                Rate Source
                <input
                  className={field}
                  value={rateSource}
                  onChange={(e) => setRateSource(e.target.value)}
                  maxLength={120}
                />
              </label>
              <label className="block text-xs">
                Source Reference (Optional)
                <input
                  className={field}
                  value={reference}
                  onChange={(e) => setReference(e.target.value)}
                  maxLength={240}
                />
              </label>
              <button
                disabled={saving || !rate}
                onClick={submit}
                className="min-h-11 w-full rounded-lg bg-blue-600 p-2 text-sm font-semibold text-white disabled:opacity-50"
              >
                Review အတွက် တင်သွင်းမည်
              </button>
            </>
          )}
        </section>
      )}
      {canManageRates && (
        <section className="rounded-xl border border-line bg-surface-1 p-4 space-y-3">
          <div className="flex items-center justify-between">
            <h3 className="font-semibold text-sm">Exchange Rate History</h3>
            <button
              onClick={() => void load()}
              className="text-xs text-blue-600 underline"
            >
              Refresh
            </button>
          </div>
          {loading ? (
            <p className="text-sm text-ink-muted">History ဖတ်နေသည်...</p>
          ) : rates.length === 0 ? (
            <p className="text-sm text-ink-muted">Rate မှတ်တမ်း မရှိသေးပါ။</p>
          ) : (
            rates.map((item) => (
              <article
                key={item.id}
                className="rounded-lg border border-line p-3 space-y-2"
              >
                <div className="flex items-start justify-between gap-2">
                  <div>
                    <p className="text-sm font-semibold">
                      {item.source_currency_code} →{" "}
                      {item.functional_currency_code}
                    </p>
                    <p className="text-xs text-ink-muted">
                      {item.effective_date} · 1 {item.source_currency_code} ={" "}
                      {Number(item.rate).toLocaleString(undefined, {
                        maximumFractionDigits: 12,
                      })}{" "}
                      {item.functional_currency_code}
                    </p>
                    <p className="text-xs text-ink-muted">
                      {item.rate_source}
                      {item.source_reference
                        ? " · " + item.source_reference
                        : ""}
                    </p>
                  </div>
                  <span className="text-xs rounded-full px-2 py-1 bg-surface-3">
                    {item.status === "approved"
                      ? "အတည်ပြုပြီး"
                      : item.status === "rejected"
                        ? "ပယ်ချပြီး"
                        : "စစ်ဆေးရန်"}
                  </span>
                </div>
                {item.status === "pending" &&
                  currentProfileId &&
                  item.submitted_by !== currentProfileId && (
                  <div className="space-y-2 border-t border-line pt-2">
                    <input
                      className={field}
                      value={reasons[item.id] || ""}
                      onChange={(e) =>
                        setReasons((v) => ({ ...v, [item.id]: e.target.value }))
                      }
                      maxLength={500}
                      placeholder="Review Reason မဖြစ်မနေထည့်ပါ"
                    />
                    <div className="grid grid-cols-2 gap-2">
                      <button
                        disabled={saving || !(reasons[item.id] || "").trim()}
                        onClick={() => review(item, true)}
                        className="min-h-10 rounded-lg bg-success text-white text-xs"
                      >
                        Approve
                      </button>
                      <button
                        disabled={saving || !(reasons[item.id] || "").trim()}
                        onClick={() => review(item, false)}
                        className="min-h-10 rounded-lg bg-danger text-white text-xs"
                      >
                        Reject
                      </button>
                    </div>
                  </div>
                )}
                {item.status === "pending" &&
                  currentProfileId &&
                  item.submitted_by === currentProfileId && (
                  <p className="border-t border-line pt-2 text-xs text-ink-muted">
                    သင်တင်သွင်းထားသော Rate ဖြစ်သောကြောင့် အခြား Finance အသုံးပြုသူက စစ်ဆေးအတည်ပြုရပါမည်။
                  </p>
                )}
                {item.status === "pending" && !currentProfileId && (
                  <p className="border-t border-line pt-2 text-xs text-warning">
                    အသုံးပြုသူအချက်အလက်ကို အတည်မပြုနိုင်သေးပါ။ Review လုပ်ဆောင်ချက်ကို ယာယီပိတ်ထားသည်။
                  </p>
                )}
                {item.review_reason && (
                  <p className="text-xs text-ink-muted">
                    Review: {item.review_reason}
                  </p>
                )}
              </article>
            ))
          )}
        </section>
      )}
      {error && (
        <p
          role="alert"
          className="rounded-lg border border-danger-border bg-danger-bg p-3 text-sm text-danger"
        >
          {error}
        </p>
      )}
      {message && (
        <p
          role="status"
          className="rounded-lg border border-success-border bg-success-bg p-3 text-sm text-success"
        >
          {message}
        </p>
      )}
    </div>
  );
}
