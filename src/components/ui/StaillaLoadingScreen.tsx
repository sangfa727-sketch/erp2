'use client'

type StaillaLoadingScreenProps = {
  phase: 'auth' | 'workspace'
}

/** A single branded transition used continuously from sign-in through first workspace hydration. */
export default function StaillaLoadingScreen({ phase }: StaillaLoadingScreenProps) {
  const isAuthenticating = phase === 'auth'

  return (
    <main
      className="fixed inset-0 z-[500] flex min-h-[100dvh] items-center justify-center overflow-hidden px-6 py-10"
      role="status"
      aria-live="polite"
      aria-label={isAuthenticating ? 'Authenticating securely' : 'Loading workspace'}
      style={{ background: 'radial-gradient(ellipse at 50% 28%, #1e3a8a 0%, #111827 48%, #080d18 100%)' }}
    >
      <div className="pointer-events-none absolute inset-0 opacity-[.16]" style={{ backgroundImage: 'linear-gradient(rgba(148,163,184,.18) 1px, transparent 1px), linear-gradient(90deg, rgba(148,163,184,.18) 1px, transparent 1px)', backgroundSize: '38px 38px' }} />
      <div className="pointer-events-none absolute left-1/2 top-[28%] h-72 w-72 -translate-x-1/2 -translate-y-1/2 rounded-full blur-3xl" style={{ background: 'rgba(59,130,246,.13)' }} />

      <section className="relative w-full max-w-[390px] overflow-hidden rounded-[30px] border px-7 py-9 text-center shadow-2xl sm:px-9"
        style={{ background: 'linear-gradient(155deg, rgba(22,34,58,.92), rgba(11,18,33,.94))', borderColor: 'rgba(148,163,184,.22)', boxShadow: '0 28px 90px rgba(0,0,0,.42)', backdropFilter: 'blur(20px)', WebkitBackdropFilter: 'blur(20px)' }}>
        <div className="relative mx-auto mb-6 flex h-[76px] w-[76px] items-center justify-center">
          <span className="absolute inset-0 rounded-[25px] border border-blue-300/30" style={{ animation: 'stailla-ring 2.8s ease-out infinite' }} />
          <span className="absolute inset-1 rounded-[22px] border border-violet-300/25" style={{ animation: 'stailla-ring 2.8s ease-out .9s infinite' }} />
          <span className="relative flex h-[60px] w-[60px] items-center justify-center rounded-[19px] text-[30px] font-black text-white shadow-xl" style={{ background: 'linear-gradient(135deg,#3b82f6 0%,#6366f1 52%,#9333ea 100%)', boxShadow: '0 12px 38px rgba(79,70,229,.4)' }}>S</span>
        </div>

        <p className="text-[10px] font-bold uppercase tracking-[.32em] text-blue-300">STAILLA ACCOUNTING CONTROL</p>
        <h1 className="mt-3 text-[21px] font-semibold tracking-tight text-white">သင့် Workspace ကို ပြင်ဆင်နေသည်</h1>
        <p className="mx-auto mt-2 min-h-[42px] max-w-[290px] text-[13px] leading-6 text-slate-400" aria-live="off">
          {isAuthenticating
            ? 'သင့်အကောင့်ကို လုံခြုံစွာ စစ်ဆေးနေပါသည်။ ခဏလေးစောင့်ပေးပါ။'
            : 'Company Identity၊ User Permission နှင့် Dashboard Data များကို ရယူနေပါသည်။'}
        </p>

        <div className="mt-7 h-[5px] w-full overflow-hidden rounded-full bg-slate-700/80">
          <div className="h-full w-[38%] rounded-full" style={{ background: 'linear-gradient(90deg,#60a5fa,#818cf8,#c084fc)', animation: 'stailla-progress 1.65s cubic-bezier(.45,0,.55,1) infinite alternate' }} />
        </div>
        <div className="mt-5 flex items-center justify-center gap-2.5 text-[10px] font-semibold uppercase tracking-[.18em] text-slate-400">
          <span className="relative flex h-2 w-2"><span className="absolute inline-flex h-full w-full animate-ping rounded-full bg-emerald-400 opacity-60" /><span className="relative inline-flex h-2 w-2 rounded-full bg-emerald-400" /></span>
          {isAuthenticating ? 'Secure authentication' : 'Synchronizing workspace'}
        </div>
      </section>

      <style jsx>{'@keyframes stailla-progress { from { transform: translateX(-115%); } to { transform: translateX(275%); } } @keyframes stailla-ring { 0% { transform: scale(.88); opacity: .7; } 100% { transform: scale(1.48); opacity: 0; } } @media (prefers-reduced-motion: reduce) { *, *::before, *::after { animation-duration: .01ms !important; animation-iteration-count: 1 !important; transition-duration: .01ms !important; } }'}</style>
    </main>
  )
}
