import { Lock } from 'lucide-react'

export default function UnauthorizedPage() {
  return (
    <main className="min-h-screen flex items-center justify-center bg-surface-2 px-4">
      <section className="w-full max-w-md rounded-2xl border border-line bg-surface-1 p-8 text-center shadow-sm">
        <div className="mx-auto mb-4 flex h-14 w-14 items-center justify-center rounded-full bg-warning-bg">
          <Lock className="w-7 h-7 text-warning" />
        </div>
        <h1 className="text-xl font-bold text-ink">လုပ်ပိုင်ခွင့် မရှိပါ</h1>
        <p className="mt-2 text-sm leading-6 text-ink-muted">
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
