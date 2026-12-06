'use client'

type StaillaLoadingScreenProps = {
  phase: 'auth' | 'workspace'
}

/**
 * One light-surface brand transition shared by authentication and workspace boot.
 * The decorative sign-in fragments are intentionally credential-free; actual
 * credentials are never copied into the animation layer or exposed in the DOM.
 */
export default function StaillaLoadingScreen({ phase }: StaillaLoadingScreenProps) {
  const isAuthenticating = phase === 'auth'

  return (
    <main
      className="stailla-transition-motion fixed inset-0 z-[500] flex min-h-[100dvh] items-center justify-center overflow-hidden px-5 py-8"
      role="status"
      aria-live="polite"
      aria-label={isAuthenticating ? 'Authenticating securely' : 'Loading workspace'}
    >
      <div className="stailla-motion-grid pointer-events-none absolute inset-0" aria-hidden="true" />
      <div className="stailla-motion-glow stailla-motion-glow-one pointer-events-none absolute" aria-hidden="true" />
      <div className="stailla-motion-glow stailla-motion-glow-two pointer-events-none absolute" aria-hidden="true" />

      <section className="stailla-transition-card relative w-full max-w-[410px] overflow-hidden rounded-[30px] border px-7 pb-8 pt-7 text-center sm:px-9">
        <div className="stailla-brand-stage relative mx-auto mb-5 flex h-[178px] w-full max-w-[300px] items-center justify-center" aria-hidden="true">
          <div className="stailla-orbit stailla-orbit-one" />
          <div className="stailla-orbit stailla-orbit-two" />
          <div className="stailla-orbit stailla-orbit-three" />

          <div className="stailla-form-fragment stailla-form-email">
            <span className="stailla-fragment-icon">✉</span>
            <span className="stailla-fragment-line" />
          </div>
          <div className="stailla-form-fragment stailla-form-password">
            <span className="stailla-fragment-icon stailla-lock-icon">●</span>
            <span className="stailla-fragment-dots">••••••••</span>
          </div>
          <div className="stailla-form-fragment stailla-form-submit">
            <span className="stailla-submit-arrow">↗</span>
            <span>Sign in</span>
          </div>

          <div className="stailla-brand-mark">
            <span className="stailla-brand-mark-letter">S</span>
            <span className="stailla-brand-mark-sheen" />
          </div>
          <span className="stailla-brand-spark stailla-brand-spark-a" />
          <span className="stailla-brand-spark stailla-brand-spark-b" />
          <span className="stailla-brand-spark stailla-brand-spark-c" />
        </div>

        <div className="stailla-wordmark-wrap">
          <p className="stailla-wordmark">STAILLA</p>
          <p className="stailla-wordmark-sub">ACCOUNTING CONTROL</p>
        </div>

        <div className="mt-5">
          <h1 className="text-[20px] font-semibold tracking-tight text-slate-800">
            {isAuthenticating ? 'လုံခြုံစွာ ဝင်ရောက်နေသည်' : 'Workspace ကို ပြင်ဆင်နေသည်'}
          </h1>
          <p className="mx-auto mt-2 min-h-[44px] max-w-[310px] text-[13px] leading-6 text-slate-500" aria-live="off">
            {isAuthenticating
              ? 'သင့်အကောင့်ကို စစ်ဆေးနေပါသည်။ ခဏလေးစောင့်ပေးပါ။'
              : 'Company Identity၊ User Permission နှင့် Dashboard Data များကို ရယူနေပါသည်။'}
          </p>
        </div>

        <div className="stailla-loading-track mt-5" aria-hidden="true">
          <span className="stailla-loading-progress" />
        </div>
        <div className="mt-4 flex items-center justify-center gap-2 text-[10px] font-semibold uppercase tracking-[.19em] text-slate-400">
          <span className="stailla-status-dot" />
          {isAuthenticating ? 'Secure authentication' : 'Synchronizing workspace'}
        </div>
      </section>
    </main>
  )
}
