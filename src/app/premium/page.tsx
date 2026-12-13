'use client'
import Link from 'next/link'
import { useEffect, useRef, useState } from 'react'
import { Inter } from 'next/font/google'
import {
  ArrowRight, ArrowUpRight, BarChart3, Building2, Check, ChevronDown,
  CircleCheck, Fingerprint, History, Landmark, LayoutDashboard, Lock,
  Menu, Mic, Package, PackageCheck, Receipt, ShieldCheck, ShoppingBag,
  ShoppingCart, TrendingDown, TrendingUp, TriangleAlert, Truck, Users,
  Warehouse, X, type LucideIcon,
} from 'lucide-react'
import { useI18n } from '@/lib/i18n'
import './landing-journey.css'

/* Stailla premium SaaS landing (v3).
   Dark navy + clean light sections, interactive dashboard hero, animated
   typography, bento modules, workflow diagram, showcase tabs, pricing,
   FAQ. NO video anywhere — the dashboard preview is the visual anchor,
   so the page stays light and fast (ERP entry/exit must never wait).
   Copy lives in the global i18n JSON (lp_* keys, en/my/th identical sets).
   Every claim describes a module that actually exists in the app: POS
   (+ voice POS + AI assistant), inventory (GRN / damaged / returns),
   purchasing & suppliers, shipments, finance (AR/AP, bank accounts,
   money flow, expenses), customers, employees with role permissions,
   sales reports, PIN lock. No invented prices, certifications, backup
   or encryption claims. The previous video-journey landing is replaced
   here; the original landing remains untouched at /classic. */

/* Inter for English typography (spec), scoped to this route only.
   Burmese/Thai keep the app-wide Noto Sans Myanmar/Thai from layout.tsx. */
const inter = Inter({
  subsets: ['latin'],
  weight: ['400', '500', '600', '700', '800'],
  variable: '--font-inter-lp',
  display: 'swap',
})

const LANGS = [
  { code: 'en', label: 'EN' },
  { code: 'my', label: 'မြန်မာ' },
  { code: 'th', label: 'ไทย' },
] as const

const FONT_BY_LANG: Record<string, string> = {
  en: 'var(--font-inter-lp), var(--font-noto-sans), system-ui, sans-serif',
  my: 'var(--font-noto-sans-myanmar), var(--font-noto-sans), system-ui, sans-serif',
  th: 'var(--font-noto-sans-thai), var(--font-noto-sans), system-ui, sans-serif',
}

/* Stailla mark — stacked-layers "S" on an emerald→blue tile. */
function LogoMark({ size = 34 }: { size?: number }) {
  return (
    <svg width={size} height={size} viewBox="0 0 40 40" aria-hidden="true" className="shrink-0">
      <defs>
        <linearGradient id="lp-logo-grad" x1="0" y1="0" x2="1" y2="1">
          <stop offset="0%" stopColor="#10B981" />
          <stop offset="100%" stopColor="#3B82F6" />
        </linearGradient>
      </defs>
      <rect x="1" y="1" width="38" height="38" rx="11" fill="url(#lp-logo-grad)" />
      <path
        d="M27 11.5c-2.4-2-7.6-2.4-10-0.6-2.2 1.7-1.4 4.6 1.4 5.4l4.4 1.2c3 0.9 4.6 2.6 3.6 5.2-1 2.8-6.2 3.4-9.6 1.6"
        fill="none" stroke="#ffffff" strokeWidth="3.6" strokeLinecap="round"
      />
      <circle cx="28.6" cy="29.4" r="1.8" fill="#ffffff" />
    </svg>
  )
}

function Brand({ dark = true }: { dark?: boolean }) {
  return (
    <span className="flex items-center gap-2.5">
      <LogoMark />
      <span className={`text-[17px] font-extrabold tracking-[0.22em] ${dark ? 'text-[#F8FAFC]' : 'text-[#0B1220]'}`}>
        STA<span className="text-[#10B981]">ILLA</span>
      </span>
    </span>
  )
}

/* Fade-up on scroll (transform/opacity only, once). */
function Reveal({
  children, delay = 0, className = '',
}: {
  children: React.ReactNode; delay?: number; className?: string
}) {
  const ref = useRef<HTMLDivElement>(null)
  const [inView, setInView] = useState(false)
  useEffect(() => {
    const el = ref.current
    if (!el) return
    const ob = new IntersectionObserver(
      ([e]) => { if (e.isIntersecting) { setInView(true); ob.disconnect() } },
      { threshold: 0.12, rootMargin: '0px 0px -6% 0px' },
    )
    ob.observe(el)
    return () => ob.disconnect()
  }, [])
  return (
    <div
      ref={ref}
      className={`lp-reveal ${inView ? 'lp-in' : ''} ${className}`}
      style={{ transitionDelay: `${delay}ms` }}
    >
      {children}
    </div>
  )
}

/* Rotating hero keyword — slide-up every 2.8s, stacked grid so the
   headline never shifts layout. Static under prefers-reduced-motion. */
function Rotator({ words }: { words: string[] }) {
  const [cur, setCur] = useState(0)
  const [prev, setPrev] = useState(-1)
  const curRef = useRef(0)
  useEffect(() => {
    if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return
    const id = setInterval(() => {
      if (document.hidden) return
      const next = (curRef.current + 1) % words.length
      setPrev(curRef.current)
      curRef.current = next
      setCur(next)
    }, 2800)
    return () => clearInterval(id)
  }, [words.length])
  return (
    <span className="lp-rotator text-[#10B981]">
      {words.map((w, i) => (
        <span
          key={w}
          aria-hidden={i !== cur}
          className={`lp-rot-word ${i === cur ? 'lp-rot-active' : i === prev ? 'lp-rot-exit' : ''}`}
        >
          {w}
        </span>
      ))}
    </span>
  )
}

function Eyebrow({ children, dark = true }: { children: React.ReactNode; dark?: boolean }) {
  return (
    <span
      className={`inline-flex items-center gap-2 rounded-full border px-3.5 py-1.5 text-[11px] font-bold uppercase tracking-[0.18em] ${
        dark
          ? 'border-white/15 bg-white/5 text-[#94A3B8]'
          : 'border-[#E2E8F0] bg-white text-[#5B6B82]'
      }`}
    >
      <span className="lp-pulse-dot h-1.5 w-1.5 rounded-full bg-[#10B981]" aria-hidden="true" />
      {children}
    </span>
  )
}

function SectionHead({
  eyebrow, title, desc, dark = true, center = true,
}: {
  eyebrow: string; title: string; desc?: string; dark?: boolean; center?: boolean
}) {
  return (
    <Reveal className={`max-w-3xl ${center ? 'mx-auto text-center' : ''}`}>
      <Eyebrow dark={dark}>{eyebrow}</Eyebrow>
      <h2
        className={`mt-5 text-3xl font-extrabold leading-[1.15] tracking-tight sm:text-4xl lg:text-[44px] lg:leading-[1.1] ${
          dark ? 'text-[#F8FAFC]' : 'text-[#0B1220]'
        }`}
      >
        {title}
      </h2>
      {desc && (
        <p className={`mt-4 text-base leading-relaxed sm:text-lg ${dark ? 'text-[#94A3B8]' : 'text-[#5B6B82]'}`}>
          {desc}
        </p>
      )}
    </Reveal>
  )
}

/* ---------------- Navigation ---------------- */
function Nav() {
  const { lang, t, setLang } = useI18n()
  const [langOpen, setLangOpen] = useState(false)
  const [menuOpen, setMenuOpen] = useState(false)
  const langRef = useRef<HTMLDivElement>(null)
  const activeLang = LANGS.find((l) => l.code === lang) ?? LANGS[1]

  useEffect(() => {
    const onDoc = (e: MouseEvent) => {
      if (langRef.current && !langRef.current.contains(e.target as Node)) setLangOpen(false)
    }
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') { setLangOpen(false); setMenuOpen(false) }
    }
    document.addEventListener('mousedown', onDoc)
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('mousedown', onDoc)
      document.removeEventListener('keydown', onKey)
    }
  }, [])

  const links = [
    { href: '#platform', label: t.lp_nav_platform },
    { href: '#features', label: t.lp_nav_features },
    { href: '#solutions', label: t.lp_nav_solutions },
    { href: '#security', label: t.lp_nav_security },
    { href: '#pricing', label: t.lp_nav_pricing },
  ]

  return (
    <header className="sticky top-0 z-50 border-b border-white/10 bg-[#0B1220]/85 backdrop-blur-xl">
      <nav
        className="mx-auto flex h-16 max-w-7xl items-center justify-between gap-3 px-4 sm:px-6 lg:px-8"
        aria-label="Main"
      >
        <Link href="/" aria-label="Stailla home" className="shrink-0">
          <Brand />
        </Link>

        <div className="hidden items-center gap-1 lg:flex">
          {links.map((l) => (
            <a
              key={l.href}
              href={l.href}
              className="rounded-lg px-3.5 py-2 text-sm font-medium text-[#94A3B8] transition-colors duration-200 hover:bg-white/5 hover:text-white"
            >
              {l.label}
            </a>
          ))}
        </div>

        <div className="flex items-center gap-2">
          <div ref={langRef} className="relative">
            <button
              type="button"
              onClick={() => setLangOpen((v) => !v)}
              aria-haspopup="menu"
              aria-expanded={langOpen}
              className="inline-flex min-h-11 items-center gap-1.5 rounded-xl border border-white/15 bg-white/5 px-3 text-sm font-semibold text-[#F8FAFC] transition-colors duration-200 hover:border-white/30"
            >
              {activeLang.label}
              <ChevronDown
                size={15}
                aria-hidden="true"
                className={`transition-transform duration-200 ${langOpen ? 'rotate-180' : ''}`}
              />
            </button>
            {langOpen && (
              <div
                role="menu"
                aria-label="Language"
                className="absolute right-0 z-50 mt-2 w-36 overflow-hidden rounded-xl border border-white/10 bg-[#172033] py-1 shadow-2xl"
              >
                {LANGS.map((l) => (
                  <button
                    key={l.code}
                    type="button"
                    role="menuitem"
                    aria-current={lang === l.code}
                    onClick={() => { setLang(l.code); setLangOpen(false) }}
                    className={`min-h-11 w-full px-3.5 text-left text-sm font-semibold transition-colors ${
                      lang === l.code
                        ? 'bg-[#10B981]/15 text-[#10B981]'
                        : 'text-[#94A3B8] hover:bg-white/5 hover:text-white'
                    }`}
                  >
                    {l.label}
                    {lang === l.code ? ' ✓' : ''}
                  </button>
                ))}
              </div>
            )}
          </div>

          <Link
            href="/login"
            className="hidden min-h-11 items-center rounded-xl px-4 text-sm font-semibold text-[#F8FAFC] transition-colors duration-200 hover:bg-white/5 sm:inline-flex"
          >
            {t.lp_login}
          </Link>
          <Link
            href="/signup"
            className="hidden min-h-11 items-center gap-1.5 rounded-xl bg-[#10B981] px-4 text-sm font-bold text-white shadow-lg shadow-[#10B981]/25 transition-all duration-200 hover:bg-[#0EA573] active:scale-[0.98] sm:inline-flex"
          >
            {t.lp_get_started}
            <ArrowRight size={15} aria-hidden="true" />
          </Link>
          <button
            type="button"
            onClick={() => setMenuOpen((v) => !v)}
            aria-expanded={menuOpen}
            aria-label={t.lp_menu}
            className="inline-flex min-h-11 min-w-11 items-center justify-center rounded-xl border border-white/15 bg-white/5 text-[#F8FAFC] lg:hidden"
          >
            {menuOpen ? <X size={20} aria-hidden="true" /> : <Menu size={20} aria-hidden="true" />}
          </button>
        </div>
      </nav>

      {menuOpen && (
        <div className="border-t border-white/10 bg-[#0B1220]/95 px-4 pb-5 pt-2 backdrop-blur-xl lg:hidden">
          {links.map((l) => (
            <a
              key={l.href}
              href={l.href}
              onClick={() => setMenuOpen(false)}
              className="flex min-h-11 items-center rounded-lg px-3 text-[15px] font-medium text-[#CBD5E1] transition-colors hover:bg-white/5 hover:text-white"
            >
              {l.label}
            </a>
          ))}
          <div className="mt-3 flex gap-2 px-1">
            <Link
              href="/login"
              className="inline-flex min-h-11 flex-1 items-center justify-center rounded-xl border border-white/15 text-sm font-semibold text-white"
            >
              {t.lp_login}
            </Link>
            <Link
              href="/signup"
              className="inline-flex min-h-11 flex-1 items-center justify-center gap-1.5 rounded-xl bg-[#10B981] text-sm font-bold text-white"
            >
              {t.lp_get_started}
              <ArrowRight size={15} aria-hidden="true" />
            </Link>
          </div>
        </div>
      )}
    </header>
  )
}

/* ---------------- Dashboard preview (hero visual) ---------------- */
function Kpi({
  label, value, delta, up = true,
}: {
  label: string; value: string; delta: string; up?: boolean
}) {
  return (
    <div className="rounded-xl border border-white/10 bg-white/[0.04] p-3 sm:p-3.5">
      <p className="truncate text-[11px] font-medium text-[#94A3B8]">{label}</p>
      <p className="mt-1 font-mono text-base font-semibold tabular-nums text-white sm:text-lg">{value}</p>
      <p className={`mt-0.5 flex items-center gap-1 text-[11px] font-semibold ${up ? 'text-[#10B981]' : 'text-[#F87171]'}`}>
        {up ? <TrendingUp size={12} aria-hidden="true" /> : <TrendingDown size={12} aria-hidden="true" />}
        {delta}
      </p>
    </div>
  )
}

function DashboardPreview() {
  const { t } = useI18n()
  const sideItems: { icon: LucideIcon; label: string; active?: boolean }[] = [
    { icon: LayoutDashboard, label: t.dashboard, active: true },
    { icon: ShoppingCart, label: t.pos },
    { icon: Warehouse, label: t.inventory },
    { icon: ShoppingBag, label: t.purchases },
    { icon: BarChart3, label: t.reports },
    { icon: Users, label: t.employees },
  ]
  const txns = [
    { name: 'Premium Rice 25kg × 4', amount: 'K 185,000', paid: true },
    { name: 'Cooking Oil 5L × 12', amount: 'K 216,000', paid: true },
    { name: 'Sugar 1kg × 50', amount: 'K 145,000', paid: false },
    { name: 'Instant Noodles (box) × 8', amount: 'K 96,000', paid: true },
  ]
  const bars = [38, 52, 44, 63, 58, 74, 69, 86]

  return (
    <div className="relative">
      {/* glow */}
      <div
        aria-hidden="true"
        className="absolute -inset-8 rounded-[40px] bg-gradient-to-tr from-[#10B981]/20 via-transparent to-[#3B82F6]/25 blur-2xl"
      />
      <div className="relative overflow-hidden rounded-2xl border border-white/10 bg-[#111827]/95 shadow-2xl shadow-black/50 backdrop-blur">
        {/* window chrome */}
        <div className="flex items-center gap-2 border-b border-white/10 px-4 py-3">
          <span className="h-2.5 w-2.5 rounded-full bg-[#F87171]/80" aria-hidden="true" />
          <span className="h-2.5 w-2.5 rounded-full bg-[#FBBF24]/80" aria-hidden="true" />
          <span className="h-2.5 w-2.5 rounded-full bg-[#10B981]/80" aria-hidden="true" />
          <span className="ml-3 flex items-center gap-2 text-xs font-semibold text-[#94A3B8]">
            <span className="lp-pulse-dot h-1.5 w-1.5 rounded-full bg-[#10B981]" aria-hidden="true" />
            {t.lp_dash_title}
          </span>
          <span className="ml-auto hidden rounded-md bg-white/5 px-2 py-1 font-mono text-[10px] text-[#94A3B8] sm:block">
            stailla.app
          </span>
        </div>

        <div className="flex">
          {/* mini sidebar */}
          <div className="hidden w-36 shrink-0 flex-col gap-1 border-r border-white/10 p-3 md:flex" aria-hidden="true">
            {sideItems.map((s) => (
              <span
                key={s.label}
                className={`flex items-center gap-2 rounded-lg px-2.5 py-2 text-xs font-medium ${
                  s.active ? 'bg-[#10B981]/15 text-[#10B981]' : 'text-[#94A3B8]'
                }`}
              >
                <s.icon size={14} aria-hidden="true" />
                <span className="truncate">{s.label}</span>
              </span>
            ))}
          </div>

          <div className="min-w-0 flex-1 p-3.5 sm:p-5">
            {/* KPI row */}
            <div className="grid grid-cols-2 gap-2.5 xl:grid-cols-4">
              <Kpi label={t.lp_dash_revenue} value="K 4.82M" delta="+12.4%" />
              <Kpi label={t.lp_dash_sales} value="K 685,400" delta="+8.1%" />
              <Kpi label={t.lp_dash_profit} value="K 1.24M" delta="+5.6%" />
              <div className="rounded-xl border border-white/10 bg-white/[0.04] p-3 sm:p-3.5">
                <p className="truncate text-[11px] font-medium text-[#94A3B8]">{t.lp_dash_inventory}</p>
                <p className="mt-1 font-mono text-base font-semibold tabular-nums text-white sm:text-lg">
                  1,284 <span className="text-[11px] font-medium text-[#94A3B8]">{t.lp_dash_in_stock}</span>
                </p>
                <div className="mt-2 h-1.5 overflow-hidden rounded-full bg-white/10" aria-hidden="true">
                  <div className="h-full w-[92%] rounded-full bg-[#10B981]" />
                </div>
              </div>
            </div>

            {/* chart + transactions */}
            <div className="mt-2.5 grid gap-2.5 lg:grid-cols-5">
              <div className="rounded-xl border border-white/10 bg-white/[0.04] p-3.5 lg:col-span-3">
                <div className="flex items-baseline justify-between gap-2">
                  <p className="text-xs font-semibold text-white">{t.lp_dash_chart}</p>
                  <p className="text-[11px] text-[#94A3B8]">{t.lp_dash_vs}</p>
                </div>
                <svg viewBox="0 0 320 120" className="mt-2 w-full" role="img" aria-label={t.lp_dash_chart}>
                  <defs>
                    <linearGradient id="lp-chart-fill" x1="0" y1="0" x2="0" y2="1">
                      <stop offset="0%" stopColor="#10B981" stopOpacity="0.35" />
                      <stop offset="100%" stopColor="#10B981" stopOpacity="0" />
                    </linearGradient>
                  </defs>
                  {[30, 60, 90].map((y) => (
                    <line key={y} x1="0" y1={y} x2="320" y2={y} stroke="rgba(148,163,184,0.14)" strokeWidth="1" />
                  ))}
                  <path
                    className="lp-chart-area"
                    d="M0,96 C36,88 52,70 84,74 C116,78 132,52 164,56 C196,60 212,38 244,34 C276,30 296,20 320,14 L320,120 L0,120 Z"
                    fill="url(#lp-chart-fill)"
                  />
                  <path
                    className="lp-chart-line"
                    d="M0,96 C36,88 52,70 84,74 C116,78 132,52 164,56 C196,60 212,38 244,34 C276,30 296,20 320,14"
                    fill="none" stroke="#10B981" strokeWidth="2.5" strokeLinecap="round"
                  />
                  <circle cx="244" cy="34" r="4" fill="#0B1220" stroke="#10B981" strokeWidth="2.5" />
                </svg>
                <div className="mt-1 flex h-10 items-end gap-1.5" aria-hidden="true">
                  {bars.map((h, i) => (
                    <div
                      key={i}
                      className="lp-bar flex-1 rounded-t bg-gradient-to-t from-[#3B82F6]/50 to-[#3B82F6]"
                      style={{ height: `${h}%`, animationDelay: `${0.5 + i * 0.07}s` }}
                    />
                  ))}
                </div>
              </div>

              <div className="rounded-xl border border-white/10 bg-white/[0.04] p-3.5 lg:col-span-2">
                <p className="text-xs font-semibold text-white">{t.lp_dash_recent}</p>
                <ul className="mt-2.5 space-y-2.5">
                  {txns.map((x) => (
                    <li key={x.name} className="flex items-center gap-2.5">
                      <span className="flex h-7 w-7 shrink-0 items-center justify-center rounded-lg bg-white/5 text-[#94A3B8]">
                        <Receipt size={13} aria-hidden="true" />
                      </span>
                      <span className="min-w-0 flex-1">
                        <span className="block truncate text-xs font-medium text-[#E2E8F0]">{x.name}</span>
                        <span className={`text-[10px] font-semibold ${x.paid ? 'text-[#10B981]' : 'text-[#FBBF24]'}`}>
                          {x.paid ? t.lp_txn_paid : t.lp_txn_credit}
                        </span>
                      </span>
                      <span className="font-mono text-xs font-semibold tabular-nums text-white">{x.amount}</span>
                    </li>
                  ))}
                </ul>
              </div>
            </div>
          </div>
        </div>
      </div>

      {/* floating cards */}
      <div className="lp-float absolute -left-3 top-16 hidden items-center gap-2.5 rounded-2xl border border-white/10 bg-[#172033]/95 px-3.5 py-3 shadow-2xl shadow-black/40 backdrop-blur sm:flex lg:-left-10">
        <span className="flex h-9 w-9 items-center justify-center rounded-xl bg-[#10B981]/15 text-[#10B981]">
          <CircleCheck size={18} aria-hidden="true" />
        </span>
        <span>
          <span className="block text-xs font-bold text-white">{t.lp_float_sale}</span>
          <span className="block font-mono text-[11px] tabular-nums text-[#94A3B8]">POS · K 45,000</span>
        </span>
      </div>
      <div className="lp-float-slow absolute -right-3 bottom-14 hidden items-center gap-2.5 rounded-2xl border border-white/10 bg-[#172033]/95 px-3.5 py-3 shadow-2xl shadow-black/40 backdrop-blur sm:flex lg:-right-8">
        <span className="flex h-9 w-9 items-center justify-center rounded-xl bg-[#FBBF24]/15 text-[#FBBF24]">
          <TriangleAlert size={18} aria-hidden="true" />
        </span>
        <span>
          <span className="block text-xs font-bold text-white">{t.lp_float_low}</span>
          <span className="block text-[11px] text-[#94A3B8]">Cooking Oil 1L · 6 {t.lp_dash_in_stock}</span>
        </span>
      </div>
    </div>
  )
}

/* ---------------- Hero ---------------- */
function Hero() {
  const { lang, t } = useI18n()
  const words = [
    t.lp_rot_business, t.lp_rot_sales, t.lp_rot_inventory,
    t.lp_rot_accounting, t.lp_rot_purchasing, t.lp_rot_operations,
  ]
  return (
    <section id="platform" className="relative overflow-hidden scroll-mt-20">
      <div aria-hidden="true" className="lp-grid-bg pointer-events-none absolute inset-0" />
      <div
        aria-hidden="true"
        className="pointer-events-none absolute -top-40 left-1/2 h-[480px] w-[820px] -translate-x-1/2 rounded-full bg-[#3B82F6]/15 blur-3xl"
      />
      <div
        aria-hidden="true"
        className="pointer-events-none absolute right-[-160px] top-40 h-96 w-96 rounded-full bg-[#10B981]/10 blur-3xl"
      />
      <div className="relative mx-auto grid max-w-7xl items-center gap-14 px-4 pb-20 pt-14 sm:px-6 lg:grid-cols-2 lg:gap-10 lg:px-8 lg:pb-28 lg:pt-20">
        <div>
          <Reveal>
            <Eyebrow>{t.lp_eyebrow}</Eyebrow>
          </Reveal>
          <Reveal delay={90}>
            <h1
              className={`mt-6 text-4xl font-extrabold tracking-tight text-white sm:text-5xl xl:text-[64px] ${
                lang === 'my' ? 'leading-[1.3]' : 'leading-[1.08]'
              }`}
            >
              {t.lp_hero_pre}{' '}
              <Rotator words={words} />
              {t.lp_hero_post}
            </h1>
          </Reveal>
          <Reveal delay={180}>
            <p className="mt-6 max-w-xl text-base leading-relaxed text-[#94A3B8] sm:text-lg">
              {t.lp_hero_desc}
            </p>
          </Reveal>
          <Reveal delay={270}>
            <div className="mt-9 flex flex-wrap items-center gap-3">
              <Link
                href="/signup"
                className="inline-flex min-h-12 items-center gap-2 rounded-xl bg-[#10B981] px-6 text-[15px] font-bold text-white shadow-xl shadow-[#10B981]/25 transition-all duration-200 hover:bg-[#0EA573] hover:shadow-[#10B981]/35 active:scale-[0.98]"
              >
                {t.lp_cta_explore}
                <ArrowRight size={17} aria-hidden="true" />
              </Link>
              <a
                href="#showcase"
                className="inline-flex min-h-12 items-center gap-2 rounded-xl border border-white/15 bg-white/5 px-6 text-[15px] font-semibold text-white backdrop-blur transition-all duration-200 hover:border-white/30 hover:bg-white/10 active:scale-[0.98]"
              >
                {t.lp_cta_demo}
              </a>
            </div>
            <p className="mt-6 flex items-center gap-2 text-sm font-medium text-[#94A3B8]">
              <ShieldCheck size={16} className="text-[#10B981]" aria-hidden="true" />
              {t.lp_hero_trust}
            </p>
          </Reveal>
        </div>
        <Reveal delay={200} className="px-1 sm:px-6 lg:px-0">
          <DashboardPreview />
        </Reveal>
      </div>
    </section>
  )
}

/* ---------------- Pain points & solutions ---------------- */
function PainSolutions() {
  const { t } = useI18n()
  const problems = [t.lp_p1, t.lp_p2, t.lp_p3, t.lp_p4, t.lp_p5]
  const solutions = [
    { title: t.lp_s1, desc: t.lp_s1d },
    { title: t.lp_s2, desc: t.lp_s2d },
    { title: t.lp_s3, desc: t.lp_s3d },
    { title: t.lp_s4, desc: t.lp_s4d },
    { title: t.lp_s5, desc: t.lp_s5d },
  ]
  return (
    <section id="solutions" className="scroll-mt-20 bg-[#F8FAFC] py-20 lg:py-28">
      <div className="mx-auto max-w-7xl px-4 sm:px-6 lg:px-8">
        <SectionHead dark={false} eyebrow={t.lp_pain_eyebrow} title={t.lp_pain_title} desc={t.lp_pain_desc} />
        <div className="mt-14 grid gap-5 lg:grid-cols-2">
          <Reveal>
            <div className="h-full rounded-3xl border border-[#E2E8F0] bg-white p-6 shadow-sm sm:p-8">
              <p className="flex items-center gap-2.5 text-sm font-bold uppercase tracking-wider text-[#94A3B8]">
                <X size={16} className="text-[#F87171]" aria-hidden="true" />
                {t.lp_pain_old}
              </p>
              <ul className="mt-6 space-y-1">
                {problems.map((p) => (
                  <li
                    key={p}
                    className="flex items-start gap-3 rounded-xl px-3 py-3 text-[15px] font-medium text-[#5B6B82] transition-colors duration-200 hover:bg-[#F8FAFC]"
                  >
                    <span className="mt-0.5 flex h-5 w-5 shrink-0 items-center justify-center rounded-full bg-[#FEF2F2] text-[#EF4444]">
                      <X size={12} aria-hidden="true" />
                    </span>
                    {p}
                  </li>
                ))}
              </ul>
            </div>
          </Reveal>
          <Reveal delay={120}>
            <div className="relative h-full overflow-hidden rounded-3xl bg-[#0B1220] p-6 shadow-xl shadow-[#0B1220]/20 sm:p-8">
              <div
                aria-hidden="true"
                className="pointer-events-none absolute -right-20 -top-20 h-56 w-56 rounded-full bg-[#10B981]/15 blur-3xl"
              />
              <p className="relative flex items-center gap-2.5 text-sm font-bold uppercase tracking-wider text-[#10B981]">
                <Check size={16} aria-hidden="true" />
                {t.lp_pain_new}
              </p>
              <ul className="relative mt-6 space-y-1">
                {solutions.map((s) => (
                  <li
                    key={s.title}
                    className="flex items-start gap-3 rounded-xl px-3 py-2.5 transition-colors duration-200 hover:bg-white/5"
                  >
                    <span className="mt-0.5 flex h-5 w-5 shrink-0 items-center justify-center rounded-full bg-[#10B981]/15 text-[#10B981]">
                      <Check size={12} aria-hidden="true" />
                    </span>
                    <span>
                      <span className="block text-[15px] font-semibold text-white">{s.title}</span>
                      <span className="mt-0.5 block text-sm leading-relaxed text-[#94A3B8]">{s.desc}</span>
                    </span>
                  </li>
                ))}
              </ul>
            </div>
          </Reveal>
        </div>
      </div>
    </section>
  )
}

/* ---------------- Core modules (bento) ---------------- */
function Modules() {
  const { t } = useI18n()
  const mods: {
    icon: LucideIcon; title: string; desc: string; points: string[];
    span?: string; accent: string; visual?: 'pos' | 'ledger' | 'staff'
  }[] = [
    {
      icon: ShoppingCart, title: t.lp_m1_title, desc: t.lp_m1_desc,
      points: [t.lp_m1_a, t.lp_m1_b, t.lp_m1_c],
      span: 'lg:col-span-2', accent: '#10B981', visual: 'pos',
    },
    {
      icon: Warehouse, title: t.lp_m2_title, desc: t.lp_m2_desc,
      points: [t.lp_m2_a, t.lp_m2_b, t.lp_m2_c], accent: '#3B82F6',
    },
    {
      icon: Truck, title: t.lp_m3_title, desc: t.lp_m3_desc,
      points: [t.lp_m3_a, t.lp_m3_b, t.lp_m3_c], accent: '#F59E0B',
    },
    {
      icon: Landmark, title: t.lp_m4_title, desc: t.lp_m4_desc,
      points: [t.lp_m4_a, t.lp_m4_b, t.lp_m4_c],
      span: 'lg:col-span-2', accent: '#8B5CF6', visual: 'ledger',
    },
    {
      icon: BarChart3, title: t.lp_m5_title, desc: t.lp_m5_desc,
      points: [t.lp_m5_a, t.lp_m5_b, t.lp_m5_c], accent: '#06B6D4',
    },
    {
      icon: Users, title: t.lp_m6_title, desc: t.lp_m6_desc,
      points: [t.lp_m6_a, t.lp_m6_b, t.lp_m6_c],
      span: 'lg:col-span-2', accent: '#EC4899', visual: 'staff',
    },
  ]
  return (
    <section id="features" className="relative scroll-mt-20 overflow-hidden py-20 lg:py-28">
      <div
        aria-hidden="true"
        className="pointer-events-none absolute left-1/2 top-0 h-96 w-[720px] -translate-x-1/2 rounded-full bg-[#3B82F6]/10 blur-3xl"
      />
      <div className="relative mx-auto max-w-7xl px-4 sm:px-6 lg:px-8">
        <SectionHead eyebrow={t.lp_mod_eyebrow} title={t.lp_mod_title} desc={t.lp_mod_desc} />
        <div className="mt-14 grid gap-5 sm:grid-cols-2 lg:grid-cols-3">
          {mods.map((m, i) => (
            <Reveal key={m.title} delay={(i % 3) * 100} className={m.span ?? ''}>
              <article className="lp-card-hover group h-full rounded-3xl border border-white/10 bg-gradient-to-b from-white/[0.06] to-white/[0.02] p-6 hover:border-white/20 hover:shadow-2xl hover:shadow-black/30 sm:p-7">
                <span
                  className="inline-flex h-12 w-12 items-center justify-center rounded-2xl"
                  style={{ backgroundColor: `${m.accent}1F`, color: m.accent }}
                >
                  <m.icon size={22} aria-hidden="true" />
                </span>
                <h3 className="mt-5 text-lg font-bold text-white">{m.title}</h3>
                <p className="mt-2 text-sm leading-relaxed text-[#94A3B8]">{m.desc}</p>
                <ul className="mt-4 space-y-2">
                  {m.points.map((p) => (
                    <li key={p} className="flex items-start gap-2 text-sm font-medium text-[#CBD5E1]">
                      <Check size={15} className="mt-0.5 shrink-0" style={{ color: m.accent }} aria-hidden="true" />
                      {p}
                    </li>
                  ))}
                </ul>
                {m.visual === 'pos' && (
                  <div className="mt-6 flex items-center gap-2" aria-hidden="true">
                    {['Rice', 'Oil', 'Sugar', 'Tea'].map((n) => (
                      <span
                        key={n}
                        className="rounded-lg border border-white/10 bg-white/5 px-2.5 py-1.5 font-mono text-[11px] text-[#94A3B8] transition-colors duration-200 group-hover:border-[#10B981]/40 group-hover:text-white"
                      >
                        {n}
                      </span>
                    ))}
                    <span className="ml-auto inline-flex items-center gap-1.5 rounded-lg bg-[#10B981] px-2.5 py-1.5 font-mono text-[11px] font-bold text-white">
                      <Mic size={12} aria-hidden="true" /> K 45,000
                    </span>
                  </div>
                )}
                {m.visual === 'ledger' && (
                  <div className="mt-6 space-y-1.5 font-mono text-[11px] tabular-nums" aria-hidden="true">
                    <p className="flex justify-between rounded-lg bg-white/5 px-3 py-2 text-[#94A3B8]">
                      <span>{t.lp_dash_revenue}</span>
                      <span className="font-semibold text-[#10B981]">+ K 685,400</span>
                    </p>
                    <p className="flex justify-between rounded-lg bg-white/5 px-3 py-2 text-[#94A3B8]">
                      <span>{t.expenses}</span>
                      <span className="font-semibold text-[#F87171]">− K 142,000</span>
                    </p>
                  </div>
                )}
                {m.visual === 'staff' && (
                  <div className="mt-6 flex items-center gap-2" aria-hidden="true">
                    {['Owner', 'Manager', 'Cashier', 'Stock'].map((r, ri) => (
                      <span
                        key={r}
                        className={`rounded-full px-3 py-1.5 text-[11px] font-semibold ${
                          ri === 0
                            ? 'bg-[#EC4899]/15 text-[#F9A8D4]'
                            : 'border border-white/10 bg-white/5 text-[#94A3B8]'
                        }`}
                      >
                        {r}
                      </span>
                    ))}
                  </div>
                )}
              </article>
            </Reveal>
          ))}
        </div>
      </div>
    </section>
  )
}

/* ---------------- Connected workflow ---------------- */
function Workflow() {
  const { t } = useI18n()
  const steps: { icon: LucideIcon; title: string; desc: string; chip: string; accent: string }[] = [
    { icon: ShoppingCart, title: t.lp_step1_title, desc: t.lp_step1_desc, chip: 'POS · K 45,000', accent: '#10B981' },
    { icon: Package, title: t.lp_step2_title, desc: t.lp_step2_desc, chip: 'Stock −2', accent: '#3B82F6' },
    { icon: Landmark, title: t.lp_step3_title, desc: t.lp_step3_desc, chip: '+ K 45,000', accent: '#8B5CF6' },
  ]
  return (
    <section className="bg-[#F8FAFC] py-20 lg:py-28">
      <div className="mx-auto max-w-7xl px-4 sm:px-6 lg:px-8">
        <SectionHead dark={false} eyebrow={t.lp_flow_eyebrow} title={t.lp_flow_title} desc={t.lp_flow_desc} />
        <div className="relative mt-14">
          <div
            aria-hidden="true"
            className="lp-flow-line absolute left-[16%] right-[16%] top-10 hidden h-0.5 opacity-50 lg:block"
          />
          <div className="grid gap-5 md:grid-cols-3">
            {steps.map((s, i) => (
              <Reveal key={s.title} delay={i * 130}>
                <article className="lp-card-hover relative h-full rounded-3xl border border-[#E2E8F0] bg-white p-7 text-center shadow-sm hover:shadow-xl hover:shadow-[#0B1220]/5">
                  <span
                    className="relative z-10 mx-auto flex h-20 w-20 items-center justify-center rounded-3xl text-white shadow-lg"
                    style={{ backgroundColor: s.accent, boxShadow: `0 16px 32px -12px ${s.accent}90` }}
                  >
                    <s.icon size={32} aria-hidden="true" />
                  </span>
                  <p className="mt-6 font-mono text-xs font-bold tracking-[0.25em] text-[#94A3B8]">
                    {`0${i + 1}`}
                  </p>
                  <h3 className="mt-1.5 text-xl font-bold text-[#0B1220]">{s.title}</h3>
                  <p className="mx-auto mt-2 max-w-xs text-sm leading-relaxed text-[#5B6B82]">{s.desc}</p>
                  <span
                    className="mt-5 inline-block rounded-full px-3.5 py-1.5 font-mono text-xs font-bold tabular-nums"
                    style={{ backgroundColor: `${s.accent}14`, color: s.accent }}
                  >
                    {s.chip}
                  </span>
                </article>
              </Reveal>
            ))}
          </div>
        </div>
        <Reveal delay={200}>
          <p className="mt-10 text-center text-sm font-semibold text-[#5B6B82]">{t.lp_flow_note}</p>
        </Reveal>
      </div>
    </section>
  )
}

/* ---------------- Security & control ---------------- */
function Security() {
  const { t } = useI18n()
  const items: { icon: LucideIcon; title: string; desc: string }[] = [
    { icon: ShieldCheck, title: t.lp_sec1_title, desc: t.lp_sec1_desc },
    { icon: Users, title: t.lp_sec2_title, desc: t.lp_sec2_desc },
    { icon: History, title: t.lp_sec3_title, desc: t.lp_sec3_desc },
    { icon: Building2, title: t.lp_sec4_title, desc: t.lp_sec4_desc },
    { icon: Lock, title: t.lp_sec5_title, desc: t.lp_sec5_desc },
    { icon: Fingerprint, title: t.lp_sec6_title, desc: t.lp_sec6_desc },
  ]
  return (
    <section id="security" className="relative scroll-mt-20 overflow-hidden py-20 lg:py-28">
      <div aria-hidden="true" className="lp-grid-bg pointer-events-none absolute inset-0 opacity-60" />
      <div
        aria-hidden="true"
        className="pointer-events-none absolute -left-32 top-1/3 h-80 w-80 rounded-full bg-[#10B981]/10 blur-3xl"
      />
      <div className="relative mx-auto max-w-7xl px-4 sm:px-6 lg:px-8">
        <SectionHead eyebrow={t.lp_sec_eyebrow} title={t.lp_sec_title} desc={t.lp_sec_desc} />
        <div className="mt-14 grid gap-5 sm:grid-cols-2 lg:grid-cols-3">
          {items.map((it, i) => (
            <Reveal key={it.title} delay={(i % 3) * 100}>
              <article className="lp-card-hover h-full rounded-3xl border border-white/10 bg-white/[0.04] p-6 backdrop-blur hover:border-[#10B981]/35 sm:p-7">
                <span className="inline-flex h-11 w-11 items-center justify-center rounded-xl bg-[#10B981]/12 text-[#10B981]">
                  <it.icon size={20} aria-hidden="true" />
                </span>
                <h3 className="mt-4 text-base font-bold text-white">{it.title}</h3>
                <p className="mt-1.5 text-sm leading-relaxed text-[#94A3B8]">{it.desc}</p>
              </article>
            </Reveal>
          ))}
        </div>
      </div>
    </section>
  )
}

/* ---------------- Product showcase (tabs) ---------------- */
function ShowcasePanel({ tab }: { tab: number }) {
  const { t } = useI18n()
  if (tab === 0) {
    return (
      <div className="grid gap-3 sm:grid-cols-3">
        {[
          { label: t.lp_dash_revenue, value: 'K 4.82M', delta: '+12.4%' },
          { label: t.lp_dash_profit, value: 'K 1.24M', delta: '+5.6%' },
          { label: t.lp_dash_inventory, value: '1,284', delta: '92%' },
        ].map((k) => (
          <div key={k.label} className="rounded-2xl border border-white/10 bg-white/[0.04] p-4">
            <p className="text-[11px] font-medium text-[#94A3B8]">{k.label}</p>
            <p className="mt-1 font-mono text-xl font-semibold tabular-nums text-white">{k.value}</p>
            <p className="mt-0.5 text-[11px] font-semibold text-[#10B981]">{k.delta}</p>
          </div>
        ))}
        <div className="flex h-28 items-end gap-2 rounded-2xl border border-white/10 bg-white/[0.04] p-4 sm:col-span-3" aria-hidden="true">
          {[34, 48, 42, 60, 55, 72, 66, 84, 78, 92].map((h, i) => (
            <div
              key={i}
              className="lp-bar flex-1 rounded-t bg-gradient-to-t from-[#10B981]/40 to-[#10B981]"
              style={{ height: `${h}%`, animationDelay: `${i * 0.06}s` }}
            />
          ))}
        </div>
      </div>
    )
  }
  if (tab === 1) {
    const products = [
      ['Premium Rice', 'K 46,000'], ['Cooking Oil', 'K 18,000'], ['Sugar 1kg', 'K 2,900'],
      ['Tea Leaves', 'K 8,500'], ['Coffee Mix', 'K 12,000'], ['Noodles', 'K 12,000'],
    ]
    return (
      <div className="grid gap-3 sm:grid-cols-5">
        <div className="grid grid-cols-3 gap-2.5 sm:col-span-3">
          {products.map(([n, p]) => (
            <div key={n} className="rounded-2xl border border-white/10 bg-white/[0.04] p-3">
              <Package size={16} className="text-[#94A3B8]" aria-hidden="true" />
              <p className="mt-2 truncate text-xs font-semibold text-white">{n}</p>
              <p className="font-mono text-[11px] tabular-nums text-[#94A3B8]">{p}</p>
            </div>
          ))}
        </div>
        <div className="flex flex-col rounded-2xl border border-white/10 bg-white/[0.04] p-4 sm:col-span-2">
          <p className="text-xs font-semibold text-white">{t.lp_dash_recent}</p>
          <div className="mt-3 space-y-2 font-mono text-xs tabular-nums text-[#94A3B8]">
            <p className="flex justify-between"><span>Rice × 1</span><span className="text-white">K 46,000</span></p>
            <p className="flex justify-between"><span>Oil × 2</span><span className="text-white">K 36,000</span></p>
            <p className="flex justify-between"><span>Sugar × 5</span><span className="text-white">K 14,500</span></p>
          </div>
          <p className="mt-auto flex items-baseline justify-between border-t border-white/10 pt-3 font-mono tabular-nums">
            <span className="text-xs text-[#94A3B8]">Total</span>
            <span className="text-lg font-bold text-white">K 96,500</span>
          </p>
          <span className="mt-3 rounded-xl bg-[#10B981] py-2.5 text-center text-sm font-bold text-white">
            {t.lp_txn_paid}
          </span>
        </div>
      </div>
    )
  }
  if (tab === 2) {
    const rows: [string, string, number][] = [
      ['Premium Rice 25kg', '248', 86], ['Cooking Oil 5L', '96', 64],
      ['Sugar 1kg', '412', 92], ['Tea Leaves 500g', '38', 24],
    ]
    return (
      <div className="space-y-2.5">
        {rows.map(([n, qty, pct]) => (
          <div key={n} className="flex items-center gap-4 rounded-2xl border border-white/10 bg-white/[0.04] px-4 py-3.5">
            <PackageCheck size={18} className="shrink-0 text-[#3B82F6]" aria-hidden="true" />
            <span className="min-w-0 flex-1 truncate text-sm font-medium text-white">{n}</span>
            <span className="hidden h-1.5 w-28 overflow-hidden rounded-full bg-white/10 sm:block" aria-hidden="true">
              <span
                className={`block h-full rounded-full ${pct < 30 ? 'bg-[#FBBF24]' : 'bg-[#3B82F6]'}`}
                style={{ width: `${pct}%` }}
              />
            </span>
            <span className="font-mono text-sm font-semibold tabular-nums text-white">{qty}</span>
          </div>
        ))}
      </div>
    )
  }
  if (tab === 3) {
    const rows: [string, string, boolean][] = [
      ['PO-1042 · Golden Grain Co.', 'K 1,240,000', true],
      ['PO-1041 · Shwe Oil Trading', 'K 860,000', true],
      ['PO-1040 · City Wholesale', 'K 432,500', false],
    ]
    return (
      <div className="space-y-2.5">
        {rows.map(([n, amt, done]) => (
          <div key={n} className="flex items-center gap-4 rounded-2xl border border-white/10 bg-white/[0.04] px-4 py-4">
            <Truck size={18} className="shrink-0 text-[#F59E0B]" aria-hidden="true" />
            <span className="min-w-0 flex-1 truncate text-sm font-medium text-white">{n}</span>
            <span
              className={`rounded-full px-2.5 py-1 text-[11px] font-bold ${
                done ? 'bg-[#10B981]/15 text-[#10B981]' : 'bg-[#FBBF24]/15 text-[#FBBF24]'
              }`}
            >
              {done ? t.lp_txn_paid : t.lp_txn_credit}
            </span>
            <span className="font-mono text-sm font-semibold tabular-nums text-white">{amt}</span>
          </div>
        ))}
      </div>
    )
  }
  if (tab === 4) {
    return (
      <div className="grid gap-3 sm:grid-cols-2">
        <div className="rounded-2xl border border-white/10 bg-white/[0.04] p-5">
          <p className="text-xs font-medium text-[#94A3B8]">{t.lp_m4_b}</p>
          <p className="mt-2 font-mono text-2xl font-bold tabular-nums text-white">K 2.46M</p>
          <p className="mt-1 text-xs text-[#10B981]">Receivables · 18 {t.customers}</p>
        </div>
        <div className="rounded-2xl border border-white/10 bg-white/[0.04] p-5">
          <p className="text-xs font-medium text-[#94A3B8]">{t.lp_m4_c}</p>
          <p className="mt-2 font-mono text-2xl font-bold tabular-nums text-white">K 8.12M</p>
          <p className="mt-1 text-xs text-[#94A3B8]">KBZ · AYA · Cash</p>
        </div>
        <div className="rounded-2xl border border-white/10 bg-white/[0.04] p-5 sm:col-span-2">
          <div className="space-y-2 font-mono text-xs tabular-nums text-[#94A3B8]">
            <p className="flex justify-between"><span>{t.lp_dash_revenue}</span><span className="font-semibold text-[#10B981]">+ K 685,400</span></p>
            <p className="flex justify-between"><span>{t.expenses}</span><span className="font-semibold text-[#F87171]">− K 142,000</span></p>
            <p className="flex justify-between border-t border-white/10 pt-2 text-sm">
              <span className="text-white">{t.lp_dash_profit}</span>
              <span className="font-bold text-white">K 543,400</span>
            </p>
          </div>
        </div>
      </div>
    )
  }
  return (
    <div className="grid gap-3 sm:grid-cols-5">
      <div className="flex h-44 items-end gap-2 rounded-2xl border border-white/10 bg-white/[0.04] p-4 sm:col-span-3" aria-hidden="true">
        {[42, 58, 50, 70, 64, 82, 76, 95].map((h, i) => (
          <div
            key={i}
            className="lp-bar flex-1 rounded-t bg-gradient-to-t from-[#06B6D4]/40 to-[#06B6D4]"
            style={{ height: `${h}%`, animationDelay: `${i * 0.06}s` }}
          />
        ))}
      </div>
      <div className="rounded-2xl border border-white/10 bg-white/[0.04] p-4 sm:col-span-2">
        <p className="text-xs font-semibold text-white">{t.top_products}</p>
        <ul className="mt-3 space-y-2.5 text-xs">
          {[
            ['Premium Rice', 'K 1.84M'], ['Cooking Oil', 'K 1.12M'], ['Sugar', 'K 486K'],
          ].map(([n, v], i) => (
            <li key={n} className="flex items-center gap-2.5">
              <span className="flex h-5 w-5 items-center justify-center rounded-md bg-[#06B6D4]/15 font-mono text-[10px] font-bold text-[#06B6D4]">
                {i + 1}
              </span>
              <span className="flex-1 truncate font-medium text-[#E2E8F0]">{n}</span>
              <span className="font-mono font-semibold tabular-nums text-white">{v}</span>
            </li>
          ))}
        </ul>
      </div>
    </div>
  )
}

function Showcase() {
  const { t } = useI18n()
  const [tab, setTab] = useState(0)
  const tabs = [
    { label: t.dashboard, title: t.lp_show_dashboard_title, desc: t.lp_show_dashboard_desc },
    { label: t.pos, title: t.lp_show_pos_title, desc: t.lp_show_pos_desc },
    { label: t.inventory, title: t.lp_show_inventory_title, desc: t.lp_show_inventory_desc },
    { label: t.purchases, title: t.lp_show_purchasing_title, desc: t.lp_show_purchasing_desc },
    { label: t.lp_tab_accounting, title: t.lp_show_accounting_title, desc: t.lp_show_accounting_desc },
    { label: t.reports, title: t.lp_show_reports_title, desc: t.lp_show_reports_desc },
  ]
  return (
    <section id="showcase" className="scroll-mt-20 bg-[#F8FAFC] py-20 lg:py-28">
      <div className="mx-auto max-w-7xl px-4 sm:px-6 lg:px-8">
        <SectionHead dark={false} eyebrow={t.lp_show_eyebrow} title={t.lp_show_title} desc={t.lp_show_desc} />
        <Reveal delay={120}>
          <div
            className="mt-12 flex gap-1.5 overflow-x-auto rounded-2xl border border-[#E2E8F0] bg-white p-1.5 shadow-sm lg:mx-auto lg:w-fit"
            role="tablist"
            aria-label={t.lp_show_title}
          >
            {tabs.map((tb, i) => (
              <button
                key={tb.label}
                type="button"
                role="tab"
                aria-selected={tab === i}
                onClick={() => setTab(i)}
                className={`min-h-11 shrink-0 rounded-xl px-4 text-sm font-semibold transition-all duration-200 ${
                  tab === i
                    ? 'bg-[#0B1220] text-white shadow-md'
                    : 'text-[#5B6B82] hover:bg-[#F1F5F9] hover:text-[#0B1220]'
                }`}
              >
                {tb.label}
              </button>
            ))}
          </div>
        </Reveal>
        <Reveal delay={200}>
          <div className="relative mx-auto mt-8 max-w-4xl">
            <div
              aria-hidden="true"
              className="absolute -inset-6 rounded-[36px] bg-gradient-to-tr from-[#10B981]/15 via-transparent to-[#3B82F6]/15 blur-2xl"
            />
            <div className="relative overflow-hidden rounded-3xl border border-[#0B1220]/10 bg-[#0B1220] shadow-2xl shadow-[#0B1220]/25">
              <div className="flex items-center gap-2 border-b border-white/10 px-5 py-3.5">
                <span className="h-2.5 w-2.5 rounded-full bg-[#F87171]/80" aria-hidden="true" />
                <span className="h-2.5 w-2.5 rounded-full bg-[#FBBF24]/80" aria-hidden="true" />
                <span className="h-2.5 w-2.5 rounded-full bg-[#10B981]/80" aria-hidden="true" />
                <span className="ml-3 font-mono text-xs text-[#94A3B8]">stailla.app</span>
              </div>
              <div key={tab} className="lp-panel-in p-5 sm:p-7" role="tabpanel">
                <ShowcasePanel tab={tab} />
              </div>
            </div>
            <div className="mt-6 text-center" aria-live="polite">
              <h3 className="text-lg font-bold text-[#0B1220]">{tabs[tab].title}</h3>
              <p className="mx-auto mt-1 max-w-xl text-sm leading-relaxed text-[#5B6B82]">{tabs[tab].desc}</p>
            </div>
          </div>
        </Reveal>
      </div>
    </section>
  )
}

/* ---------------- Pricing (configurable placeholders) ---------------- */
function Pricing() {
  const { t } = useI18n()
  const plans = [
    {
      name: t.lp_plan1_name, desc: t.lp_plan1_desc, popular: false,
      features: [t.lp_plan1_a, t.lp_plan1_b, t.lp_plan1_c, t.lp_plan1_d],
    },
    {
      name: t.lp_plan2_name, desc: t.lp_plan2_desc, popular: true,
      features: [t.lp_plan2_a, t.lp_plan2_b, t.lp_plan2_c, t.lp_plan2_d, t.lp_plan2_e],
    },
    {
      name: t.lp_plan3_name, desc: t.lp_plan3_desc, popular: false,
      features: [t.lp_plan3_a, t.lp_plan3_b, t.lp_plan3_c, t.lp_plan3_d],
    },
  ]
  return (
    <section id="pricing" className="relative scroll-mt-20 overflow-hidden py-20 lg:py-28">
      <div
        aria-hidden="true"
        className="pointer-events-none absolute left-1/2 top-10 h-80 w-[680px] -translate-x-1/2 rounded-full bg-[#10B981]/10 blur-3xl"
      />
      <div className="relative mx-auto max-w-7xl px-4 sm:px-6 lg:px-8">
        <SectionHead eyebrow={t.lp_price_eyebrow} title={t.lp_price_title} desc={t.lp_price_desc} />
        <div className="mt-14 grid items-stretch gap-5 lg:grid-cols-3">
          {plans.map((p, i) => (
            <Reveal key={p.name} delay={i * 110} className="h-full">
              <article
                className={`lp-card-hover relative flex h-full flex-col rounded-3xl p-7 sm:p-8 ${
                  p.popular
                    ? 'border border-[#10B981]/50 bg-gradient-to-b from-[#10B981]/[0.12] to-white/[0.03] shadow-2xl shadow-[#10B981]/10'
                    : 'border border-white/10 bg-white/[0.04] hover:border-white/20'
                }`}
              >
                {p.popular && (
                  <span className="absolute -top-3.5 left-1/2 -translate-x-1/2 whitespace-nowrap rounded-full bg-[#10B981] px-3.5 py-1 text-[11px] font-bold uppercase tracking-wider text-white shadow-lg shadow-[#10B981]/30">
                    {t.lp_plan_popular}
                  </span>
                )}
                <h3 className="text-lg font-bold text-white">{p.name}</h3>
                <p className="mt-1.5 min-h-10 text-sm leading-relaxed text-[#94A3B8]">{p.desc}</p>
                <p className="mt-6 text-2xl font-extrabold tracking-tight text-white">{t.lp_plan_custom}</p>
                <ul className="mt-6 flex-1 space-y-3 border-t border-white/10 pt-6">
                  {p.features.map((f) => (
                    <li key={f} className="flex items-start gap-2.5 text-sm font-medium text-[#CBD5E1]">
                      <Check size={16} className="mt-0.5 shrink-0 text-[#10B981]" aria-hidden="true" />
                      {f}
                    </li>
                  ))}
                </ul>
                <Link
                  href="/support/chat"
                  className={`mt-8 inline-flex min-h-12 items-center justify-center gap-2 rounded-xl text-sm font-bold transition-all duration-200 active:scale-[0.98] ${
                    p.popular
                      ? 'bg-[#10B981] text-white shadow-xl shadow-[#10B981]/25 hover:bg-[#0EA573]'
                      : 'border border-white/15 bg-white/5 text-white hover:border-white/30 hover:bg-white/10'
                  }`}
                >
                  {t.lp_plan_cta}
                  <ArrowUpRight size={15} aria-hidden="true" />
                </Link>
              </article>
            </Reveal>
          ))}
        </div>
      </div>
    </section>
  )
}

/* ---------------- FAQ ---------------- */
function Faq() {
  const { t } = useI18n()
  const [open, setOpen] = useState(0)
  const faqs = [
    { q: t.lp_q1, a: t.lp_a1 }, { q: t.lp_q2, a: t.lp_a2 },
    { q: t.lp_q3, a: t.lp_a3 }, { q: t.lp_q4, a: t.lp_a4 },
    { q: t.lp_q5, a: t.lp_a5 }, { q: t.lp_q6, a: t.lp_a6 },
  ]
  return (
    <section id="faq" className="scroll-mt-20 bg-[#F8FAFC] py-20 lg:py-28">
      <div className="mx-auto max-w-3xl px-4 sm:px-6 lg:px-8">
        <SectionHead dark={false} eyebrow={t.lp_faq_eyebrow} title={t.lp_faq_title} />
        <div className="mt-12 space-y-3">
          {faqs.map((f, i) => {
            const isOpen = open === i
            return (
              <Reveal key={f.q} delay={i * 60}>
                <div
                  className={`overflow-hidden rounded-2xl border bg-white transition-colors duration-200 ${
                    isOpen ? 'border-[#10B981]/40 shadow-lg shadow-[#0B1220]/5' : 'border-[#E2E8F0]'
                  }`}
                >
                  <button
                    type="button"
                    onClick={() => setOpen(isOpen ? -1 : i)}
                    aria-expanded={isOpen}
                    className="flex min-h-14 w-full items-center justify-between gap-4 px-5 py-4 text-left sm:px-6"
                  >
                    <span className="text-[15px] font-bold text-[#0B1220] sm:text-base">{f.q}</span>
                    <span
                      className={`flex h-8 w-8 shrink-0 items-center justify-center rounded-full transition-all duration-300 ${
                        isOpen ? 'rotate-180 bg-[#10B981] text-white' : 'bg-[#F1F5F9] text-[#5B6B82]'
                      }`}
                    >
                      <ChevronDown size={16} aria-hidden="true" />
                    </span>
                  </button>
                  <div className={`lp-faq-body ${isOpen ? 'lp-open' : ''}`}>
                    <div className="lp-faq-inner">
                      <p className="px-5 pb-5 text-sm leading-relaxed text-[#5B6B82] sm:px-6 sm:text-[15px]">
                        {f.a}
                      </p>
                    </div>
                  </div>
                </div>
              </Reveal>
            )
          })}
        </div>
      </div>
    </section>
  )
}

/* ---------------- Final CTA + footer ---------------- */
function FinalCta() {
  const { t } = useI18n()
  return (
    <section className="px-4 pb-20 pt-4 sm:px-6 lg:px-8 lg:pb-28">
      <Reveal className="mx-auto max-w-7xl">
        <div className="relative overflow-hidden rounded-[32px] border border-white/10 bg-gradient-to-b from-[#172033] to-[#0B1220] px-6 py-16 text-center sm:px-12 lg:py-20">
          <div aria-hidden="true" className="lp-grid-bg pointer-events-none absolute inset-0" />
          <div
            aria-hidden="true"
            className="pointer-events-none absolute -top-32 left-1/2 h-72 w-[560px] -translate-x-1/2 rounded-full bg-[#10B981]/20 blur-3xl"
          />
          <div className="relative">
            <div className="flex justify-center">
              <LogoMark size={52} />
            </div>
            <h2 className="mx-auto mt-7 max-w-2xl text-3xl font-extrabold leading-[1.15] tracking-tight text-white sm:text-4xl lg:text-5xl">
              {t.lp_cta_title}
            </h2>
            <p className="mx-auto mt-4 max-w-xl text-base leading-relaxed text-[#94A3B8] sm:text-lg">
              {t.lp_cta_desc}
            </p>
            <div className="mt-9 flex flex-wrap items-center justify-center gap-3">
              <Link
                href="/signup"
                className="inline-flex min-h-12 items-center gap-2 rounded-xl bg-[#10B981] px-7 text-[15px] font-bold text-white shadow-xl shadow-[#10B981]/25 transition-all duration-200 hover:bg-[#0EA573] active:scale-[0.98]"
              >
                {t.lp_cta_explore2}
                <ArrowRight size={17} aria-hidden="true" />
              </Link>
              <Link
                href="/support/chat"
                className="inline-flex min-h-12 items-center gap-2 rounded-xl border border-white/15 bg-white/5 px-7 text-[15px] font-semibold text-white transition-all duration-200 hover:border-white/30 hover:bg-white/10 active:scale-[0.98]"
              >
                {t.lp_contact}
              </Link>
            </div>
          </div>
        </div>
      </Reveal>
    </section>
  )
}

function Footer() {
  const { t } = useI18n()
  const year = new Date().getFullYear()
  const product = [
    { href: '#platform', label: t.lp_nav_platform },
    { href: '#features', label: t.lp_nav_features },
    { href: '#solutions', label: t.lp_nav_solutions },
    { href: '#security', label: t.lp_nav_security },
    { href: '#pricing', label: t.lp_nav_pricing },
  ]
  const company = [
    { href: '/login', label: t.lp_login },
    { href: '/signup', label: t.lp_get_started },
    { href: '/staff-login', label: t.lp_staff_login },
    { href: '/login', label: t.lp_admin_login },
  ]
  return (
    <footer className="border-t border-white/10 bg-[#0B1220]">
      <div className="mx-auto grid max-w-7xl gap-10 px-4 py-14 sm:px-6 md:grid-cols-[1.4fr_1fr_1fr] lg:px-8">
        <div>
          <Brand />
          <p className="mt-4 max-w-sm text-sm leading-relaxed text-[#94A3B8]">{t.lp_footer_tag}</p>
          <p className="mt-5 flex items-center gap-2 text-sm font-medium text-[#94A3B8]">
            <span className="lp-pulse-dot h-1.5 w-1.5 rounded-full bg-[#10B981]" aria-hidden="true" />
            {t.lp_hero_trust}
          </p>
        </div>
        <nav aria-label={t.lp_footer_product}>
          <p className="text-sm font-bold uppercase tracking-wider text-white">{t.lp_footer_product}</p>
          <ul className="mt-4 space-y-1">
            {product.map((l) => (
              <li key={l.href + l.label}>
                <a
                  href={l.href}
                  className="inline-flex min-h-9 items-center text-sm text-[#94A3B8] transition-colors duration-200 hover:text-white"
                >
                  {l.label}
                </a>
              </li>
            ))}
          </ul>
        </nav>
        <nav aria-label={t.lp_footer_company}>
          <p className="text-sm font-bold uppercase tracking-wider text-white">{t.lp_footer_company}</p>
          <ul className="mt-4 space-y-1">
            {company.map((l) => (
              <li key={l.label}>
                <Link
                  href={l.href}
                  className="inline-flex min-h-9 items-center text-sm text-[#94A3B8] transition-colors duration-200 hover:text-white"
                >
                  {l.label}
                </Link>
              </li>
            ))}
          </ul>
        </nav>
      </div>
      <div className="border-t border-white/10">
        <div className="mx-auto flex max-w-7xl flex-wrap items-center justify-between gap-3 px-4 py-5 text-xs text-[#64748B] sm:px-6 lg:px-8">
          <p>© {year} Stailla. {t.lp_rights}</p>
          <p className="font-mono tracking-wider">ERP · POS · ACCOUNTING</p>
        </div>
      </div>
    </footer>
  )
}

/* ---------------- Page ---------------- */
export default function PremiumLandingPage() {
  const { lang } = useI18n()
  return (
    <div
      className={`lp-root ${inter.variable} min-h-screen overflow-x-clip`}
      style={{ fontFamily: FONT_BY_LANG[lang] ?? FONT_BY_LANG.my, colorScheme: 'dark' }}
    >
      <Nav />
      <main>
        <Hero />
        <PainSolutions />
        <Modules />
        <Workflow />
        <Security />
        <Showcase />
        <Pricing />
        <Faq />
        <FinalCta />
      </main>
      <Footer />
    </div>
  )
}
