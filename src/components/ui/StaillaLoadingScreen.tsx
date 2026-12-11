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
      data-stailla-transition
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
            <svg className="stailla-brand-mark-symbol" viewBox="0 0 100 100" role="img" aria-label="Stailla">
              <defs>
                <linearGradient id="stailla-s-chrome" x1="12%" y1="8%" x2="88%" y2="92%">
                  <stop offset="0%" stopColor="#ffffff" />
                  <stop offset="28%" stopColor="#cbdcf3" />
                  <stop offset="48%" stopColor="#ffffff" />
                  <stop offset="72%" stopColor="#8db8f4" />
                  <stop offset="100%" stopColor="#f8fbff" />
                </linearGradient>
              </defs>
              <path
                d="M78 17H39C23 17 14 26 14 41s9 24 25 24h22c6 0 9 3 9 8s-3 8-9 8H16v12h45c16 0 25-9 25-24S77 45 61 45H39c-6 0-9-3-9-8s3-8 9-8h39V17Z"
                fill="url(#stailla-s-chrome)"
              />
              <path d="M39 17h39v12H39c-6 0-9 3-9 8 0 2 .5 3.8 1.6 5.2-4.7-2.3-7.6-6.4-7.6-12.2C24 22 29 17 39 17Z" fill="#fff" opacity=".28" />
            </svg>
            <span className="stailla-brand-mark-cut" />
          </div>
          <span className="stailla-brand-sweep" />
        </div>

        <div className="stailla-wordmark-wrap">
          <p className="stailla-wordmark">STAILLA</p>
          <p className="stailla-wordmark-sub">ACCOUNTING CONTROL</p>
        </div>

        {isAuthenticating && (
          <div className="mt-5">
            <h1 className="text-[20px] font-semibold tracking-tight text-ink">
              လုံခြုံစွာ ဝင်ရောက်နေသည်
            </h1>
            <p className="mx-auto mt-2 min-h-[44px] max-w-[310px] text-[13px] leading-6 text-ink-muted" aria-live="off">
              သင့်အကောင့်ကို စစ်ဆေးနေပါသည်။ ခဏလေးစောင့်ပေးပါ။
            </p>
          </div>
        )}

        <div className="stailla-loading-track mt-5" aria-hidden="true">
          <span className="stailla-loading-progress" />
        </div>
        {isAuthenticating && (
          <div className="mt-4 flex items-center justify-center gap-2 text-xs font-semibold uppercase tracking-[.19em] text-ink-muted">
            <span className="stailla-status-dot" />
            Secure authentication
          </div>
        )}
      </section>
    </main>
  )
}
