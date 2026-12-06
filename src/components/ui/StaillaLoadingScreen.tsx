'use client'

type StaillaLoadingScreenProps = {
  phase: 'auth' | 'workspace'
}

/**
 * Enterprise POS/accounting transition.
 * Abstract product modules (sales, inventory, ledger, analytics) converge into
 * a stable Stailla monogram. No user credentials are read or rendered here.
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
      <section className="stailla-transition-card relative w-full max-w-[410px] overflow-hidden rounded-[26px] border px-7 pb-8 pt-7 text-center sm:px-9">
        <div className="stailla-pos-stage relative mx-auto mb-5 flex h-[178px] w-full max-w-[300px] items-center justify-center" aria-hidden="true">
          <div className="stailla-pos-ring" />
          <div className="stailla-pos-tile stailla-pos-sales">
            <span className="stailla-tile-symbol">↗</span>
            <span className="stailla-tile-lines"><i /><i /></span>
          </div>
          <div className="stailla-pos-tile stailla-pos-stock">
            <span className="stailla-stock-cube"><i /><i /><i /></span>
            <span className="stailla-tile-lines"><i /><i /></span>
          </div>
          <div className="stailla-pos-tile stailla-pos-ledger">
            <span className="stailla-ledger-mark">≡</span>
            <span className="stailla-tile-lines"><i /><i /></span>
          </div>
          <div className="stailla-pos-tile stailla-pos-analytics">
            <span className="stailla-bars"><i /><i /><i /><i /></span>
            <span className="stailla-tile-lines"><i /></span>
          </div>

          <div className="stailla-brand-mark">
            <span className="stailla-brand-mark-letter">S</span>
            <span className="stailla-brand-mark-cut" />
          </div>
          <span className="stailla-brand-sweep" />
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
