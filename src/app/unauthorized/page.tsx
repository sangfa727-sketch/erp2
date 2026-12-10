export default function UnauthorizedPage() {
  return (
    <main className="min-h-screen flex items-center justify-center bg-slate-50 px-4">
      <section className="w-full max-w-md rounded-2xl border border-slate-200 bg-white p-8 text-center shadow-sm">
        <div className="mx-auto mb-4 flex h-14 w-14 items-center justify-center rounded-full bg-amber-50 text-2xl">
          🔒
        </div>
        <h1 className="text-xl font-bold text-slate-900">လုပ်ပိုင်ခွင့် မရှိပါ</h1>
        <p className="mt-2 text-sm leading-6 text-slate-600">
          ဤစာမျက်နှာကို အသုံးပြုရန် Admin ထံမှ သက်ဆိုင်ရာ Permission ရယူပါ။
        </p>
        <a
          href="/dashboard"
          className="mt-6 inline-flex rounded-xl bg-[var(--color-primary)] px-5 py-2.5 text-sm font-semibold text-white hover:brightness-110"
        >
          Dashboard သို့ ပြန်သွားရန်
        </a>
      </section>
    </main>
  )
}
