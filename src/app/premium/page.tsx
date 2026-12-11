'use client'
import Link from 'next/link'
import { useEffect, useRef, useState } from 'react'
import {
  ArrowRight, BarChart3, Bot, ChevronDown, Cloud, Container, Landmark,
  Mic, Package, Plane, Receipt, Ship, ShoppingCart, Store, TrendingUp,
  TriangleAlert, Warehouse,
} from 'lucide-react'
import { useI18n } from '@/lib/i18n'
import './landing-journey.css'

/* Premium landing — CSS/SVG motion story.
   Scroll story: sky → clouds → warehouse → port → shop → counter.
   No new libraries. The journey now also plays local 3D video loops from
   the repo's public/ folder (permanent files the user uploaded via the
   GitHub web UI): hero /hero-video.mp4 (sky → port), step 3
   /landing-distribution1.mp4 (inland transport), step 4 /shop-sell.mp4
   (camera entering the shop) and /landing-pos.mp4 (POS + AI selling).
   Section videos load lazily — they mount only when scrolled near — and
   every video falls back to its CSS art if it fails to load or the user
   prefers reduced motion, so no scene is ever empty. Copy lives in the
   global i18n JSON (plj_* keys, en/my/th identical sets). Every claim
   describes a module that actually exists in the app: POS (+ voice POS),
   inventory (GRN / damaged stock / sales returns / shipments), finance
   (AR/AP, bank accounts, money flow, expenses), customers & suppliers
   with credit balances, reports (sales, gross profit on the dashboard,
   low-stock alerts), staff management, and the in-app voice + AI
   assistant. No invented features or fake numbers.
   Page background is a silver metallic tone with a slow sheen sweep. */

/* Hero video — local file in the repo's public/ folder (permanent).
   The user uploaded the hero as two clips via the GitHub web UI:
   /hero-video.mp4 is the first part (sky → port) and plays here;
   /shop-sell.mp4 is the second part (camera entering the shop) and
   plays in step 4. The old temporary 48 h Muse storage link is gone.
   If the local file is missing, the hero falls back to the CSS sky
   scene, so the hero is never empty. */
const HERO_VIDEO_URL = '/hero-video.mp4'

const LANGS = [
  { code: 'en', label: 'EN' },
  { code: 'my', label: 'မြန်မာ' },
  { code: 'th', label: 'ไทย' },
] as const

const STEP_IDS = ['step-1', 'step-2', 'step-3', 'step-4', 'step-5'] as const

/* Stillastock studio logo mark — layered "S" of stacked goods on a
   metallic silver-blue tile, drawn as SVG so it stays crisp at any size. */
function LogoMark({ size = 36 }: { size?: number }) {
  return (
    <svg width={size} height={size} viewBox="0 0 40 40" aria-hidden="true" className="shrink-0 drop-shadow-sm">
      <defs>
        <linearGradient id="pj-logo-metal" x1="0" y1="0" x2="1" y2="1">
          <stop offset="0%" stopColor="#f8fafc" />
          <stop offset="38%" stopColor="#cbd5e1" />
          <stop offset="62%" stopColor="#7d9cc4" />
          <stop offset="100%" stopColor="#1d4ed8" />
        </linearGradient>
        <linearGradient id="pj-logo-sheen" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stopColor="#ffffff" stopOpacity=".55" />
          <stop offset="100%" stopColor="#ffffff" stopOpacity="0" />
        </linearGradient>
      </defs>
      <rect x="1" y="1" width="38" height="38" rx="11" fill="url(#pj-logo-metal)" />
      <rect x="1" y="1" width="38" height="19" rx="11" fill="url(#pj-logo-sheen)" />
      {/* stacked-goods "S": three rounded layers flowing into one another */}
      <path d="M27 11.5c-2.4-2-7.6-2.4-10-0.6-2.2 1.7-1.4 4.6 1.4 5.4l4.4 1.2c3 0.9 4.6 2.6 3.6 5.2-1 2.8-6.2 3.4-9.6 1.6" fill="none" stroke="#ffffff" strokeWidth="3.6" strokeLinecap="round" />
      <circle cx="28.6" cy="29.4" r="1.8" fill="#ffffff" />
    </svg>
  )
}

function CloudShape({ className, style }: { className?: string; style?: React.CSSProperties }) {
  return (
    <div aria-hidden="true" className={className} style={style}>
      <div className="relative h-10 w-36 rounded-full bg-white/90 blur-[1px] shadow-sm">
        <div className="absolute -top-4 left-6 h-10 w-10 rounded-full bg-white/90" />
        <div className="absolute -top-6 left-14 h-12 w-12 rounded-full bg-white/90" />
      </div>
    </div>
  )
}

function WarehouseArt() {
  return (
    <svg viewBox="0 0 640 300" className="w-full max-w-2xl" aria-hidden="true">
      {/* building */}
      <rect x="90" y="90" width="460" height="180" rx="8" fill="#e2e8f0" />
      <polygon points="70,95 320,30 570,95" fill="#94a3b8" />
      <rect x="90" y="90" width="460" height="14" fill="#64748b" />
      {/* door */}
      <rect x="280" y="170" width="80" height="100" rx="6" fill="#475569" />
      <line x1="320" y1="170" x2="320" y2="270" stroke="#334155" strokeWidth="3" />
      {/* shelves */}
      <g stroke="#94a3b8" strokeWidth="4">
        <line x1="120" y1="150" x2="250" y2="150" />
        <line x1="120" y1="200" x2="250" y2="200" />
        <line x1="390" y1="150" x2="520" y2="150" />
        <line x1="390" y1="200" x2="520" y2="200" />
      </g>
      <g>
        <rect x="130" y="128" width="26" height="22" rx="3" fill="#f59e0b" />
        <rect x="162" y="128" width="26" height="22" rx="3" fill="#3b82f6" />
        <rect x="194" y="128" width="26" height="22" rx="3" fill="#10b981" />
        <rect x="130" y="178" width="26" height="22" rx="3" fill="#8b5cf6" />
        <rect x="162" y="178" width="26" height="22" rx="3" fill="#f59e0b" />
        <rect x="400" y="128" width="26" height="22" rx="3" fill="#3b82f6" />
        <rect x="432" y="128" width="26" height="22" rx="3" fill="#10b981" />
        <rect x="464" y="128" width="26" height="22" rx="3" fill="#f59e0b" />
        <rect x="400" y="178" width="26" height="22" rx="3" fill="#8b5cf6" />
        <rect x="432" y="178" width="26" height="22" rx="3" fill="#f59e0b" />
      </g>
      {/* conveyor */}
      <rect x="60" y="272" width="520" height="10" rx="5" fill="#334155" />
      <g className="pj-conveyor-box">
        <rect x="70" y="246" width="26" height="26" rx="3" fill="#f59e0b" />
      </g>
      <g className="pj-conveyor-box" style={{ animationDelay: '-3s' }}>
        <rect x="70" y="246" width="26" height="26" rx="3" fill="#3b82f6" />
      </g>
      <g className="pj-conveyor-box" style={{ animationDelay: '-6s' }}>
        <rect x="70" y="246" width="26" height="26" rx="3" fill="#10b981" />
      </g>
    </svg>
  )
}

function PortArt() {
  return (
    <svg viewBox="0 0 640 300" className="w-full max-w-2xl" aria-hidden="true">
      {/* containers */}
      <g>
        <rect x="60" y="216" width="72" height="30" rx="3" fill="#ef4444" />
        <rect x="136" y="216" width="72" height="30" rx="3" fill="#3b82f6" />
        <rect x="60" y="184" width="72" height="30" rx="3" fill="#f59e0b" />
        <rect x="440" y="216" width="72" height="30" rx="3" fill="#10b981" />
        <rect x="516" y="216" width="72" height="30" rx="3" fill="#8b5cf6" />
        <rect x="478" y="184" width="72" height="30" rx="3" fill="#ef4444" />
      </g>
      {/* crane */}
      <g stroke="#0f766e" strokeWidth="7" strokeLinecap="round">
        <line x1="320" y1="30" x2="320" y2="246" />
        <line x1="320" y1="30" x2="520" y2="30" />
        <line x1="320" y1="30" x2="210" y2="30" />
        <line x1="320" y1="30" x2="250" y2="110" />
      </g>
      <g className="pj-crane-hook">
        <line x1="470" y1="30" x2="470" y2="86" stroke="#0f766e" strokeWidth="3" />
        <g className="pj-hook-cable">
          <rect x="452" y="86" width="36" height="26" rx="4" fill="#f59e0b" />
        </g>
      </g>
      {/* ship */}
      <g className="pj-ship">
        <path d="M250 252 L390 252 L372 278 L268 278 Z" fill="#1e40af" />
        <rect x="290" y="222" width="60" height="30" rx="3" fill="#f8fafc" />
        <rect x="306" y="196" width="28" height="26" rx="3" fill="#f8fafc" />
        <rect x="296" y="230" width="10" height="10" rx="2" fill="#38bdf8" />
        <rect x="314" y="230" width="10" height="10" rx="2" fill="#38bdf8" />
        <rect x="332" y="230" width="10" height="10" rx="2" fill="#38bdf8" />
      </g>
      {/* waves */}
      <g className="pj-wave" stroke="#38bdf8" strokeWidth="5" strokeLinecap="round" fill="none" opacity=".7">
        <path d="M-120 288 q 30 -14 60 0 t 60 0 t 60 0 t 60 0 t 60 0 t 60 0 t 60 0 t 60 0 t 60 0 t 60 0 t 60 0 t 60 0" />
      </g>
    </svg>
  )
}

function ShopArt() {
  return (
    <div className="relative w-full max-w-2xl">
      <svg viewBox="0 0 640 260" className="w-full" aria-hidden="true">
        {/* storefront */}
        <rect x="150" y="70" width="340" height="160" rx="10" fill="#fffbeb" stroke="#f59e0b" strokeWidth="3" />
        <rect x="150" y="70" width="340" height="34" rx="10" fill="#f59e0b" />
        <g>
          <path d="M150 104 h42 l-8 26 h-26 Z" fill="#fff7ed" />
          <path d="M192 104 h42 l-8 26 h-26 Z" fill="#f59e0b" />
          <path d="M234 104 h42 l-8 26 h-26 Z" fill="#fff7ed" />
          <path d="M276 104 h42 l-8 26 h-26 Z" fill="#f59e0b" />
          <path d="M318 104 h42 l-8 26 h-26 Z" fill="#fff7ed" />
          <path d="M360 104 h42 l-8 26 h-26 Z" fill="#f59e0b" />
          <path d="M402 104 h42 l-8 26 h-26 Z" fill="#fff7ed" />
          <path d="M444 104 h46 l-8 26 h-30 Z" fill="#f59e0b" />
        </g>
        <rect x="180" y="150" width="90" height="80" rx="6" fill="#bae6fd" stroke="#7dd3fc" strokeWidth="3" />
        <line x1="225" y1="150" x2="225" y2="230" stroke="#7dd3fc" strokeWidth="3" />
        <rect x="300" y="150" width="70" height="80" rx="6" fill="#92400e" />
        <circle cx="358" cy="192" r="4" fill="#fbbf24" />
        <rect x="400" y="150" width="60" height="34" rx="4" fill="#e0f2fe" stroke="#7dd3fc" strokeWidth="3" />
        {/* receipt printer + receipt */}
        <rect x="470" y="196" width="52" height="34" rx="5" fill="#334155" />
        <g className="pj-receipt">
          <rect x="478" y="206" width="36" height="40" rx="2" fill="#ffffff" stroke="#cbd5e1" />
          <line x1="484" y1="214" x2="508" y2="214" stroke="#94a3b8" strokeWidth="2" />
          <line x1="484" y1="221" x2="508" y2="221" stroke="#94a3b8" strokeWidth="2" />
          <line x1="484" y1="228" x2="500" y2="228" stroke="#94a3b8" strokeWidth="2" />
        </g>
      </svg>
      {/* delivery truck driving along the road */}
      <div className="pj-truck absolute -bottom-1 left-0" aria-hidden="true">
        <svg width="120" height="52" viewBox="0 0 120 52">
          <rect x="6" y="10" width="70" height="28" rx="4" fill="#2563eb" />
          <path d="M76 18 h22 l12 12 v8 h-34 Z" fill="#1d4ed8" />
          <rect x="82" y="21" width="12" height="9" rx="2" fill="#bae6fd" />
          <circle cx="28" cy="42" r="8" fill="#1e293b" />
          <circle cx="28" cy="42" r="3" fill="#94a3b8" />
          <circle cx="92" cy="42" r="8" fill="#1e293b" />
          <circle cx="92" cy="42" r="3" fill="#94a3b8" />
        </svg>
      </div>
      <div className="h-2 rounded-full bg-slate-300/70" aria-hidden="true" />
    </div>
  )
}

/* Lazy section video: the <video> mounts only once the scene scrolls
   near (IntersectionObserver, 200px margin) so the page stays light
   despite four local videos (~23 MB total). It plays on top of the CSS
   art passed as children, which stays underneath as the poster — any
   load/playback failure hides the video and the art stays visible.
   Reduced-motion users never get the video at all. */
function SectionVideo({
  src,
  reducedMotion,
  children,
  className,
}: {
  src: string
  reducedMotion: boolean
  children: React.ReactNode
  className?: string
}) {
  const wrapRef = useRef<HTMLDivElement>(null)
  const [near, setNear] = useState(false)
  const [failed, setFailed] = useState(false)

  useEffect(() => {
    const el = wrapRef.current
    if (!el) return
    const obs = new IntersectionObserver(
      (entries) => {
        if (entries[0].isIntersecting) {
          setNear(true)
          obs.disconnect()
        }
      },
      { rootMargin: '200px 0px' }
    )
    obs.observe(el)
    return () => obs.disconnect()
  }, [])

  const showVideo = near && !failed && !reducedMotion

  return (
    <div ref={wrapRef} className={'relative overflow-hidden rounded-3xl ' + (className ?? '')}>
      {children}
      {showVideo && (
        <video
          aria-hidden="true"
          className="absolute inset-0 h-full w-full object-cover"
          src={src}
          autoPlay
          muted
          loop
          playsInline
          preload="none"
          onError={() => setFailed(true)}
          onStalled={() => setFailed(true)}
        />
      )}
    </div>
  )
}

export default function PremiumLandingPage() {
  const { lang, setLang, t } = useI18n()
  const [activeStep, setActiveStep] = useState(0)
  const railRef = useRef<HTMLDivElement>(null)
  const [videoFailed, setVideoFailed] = useState(false)
  const [reducedMotion, setReducedMotion] = useState(() => typeof window !== 'undefined' && window.matchMedia('(prefers-reduced-motion: reduce)').matches)
  const [langOpen, setLangOpen] = useState(false)
  const langMenuRef = useRef<HTMLDivElement>(null)
  const activeLang = LANGS.find((l) => l.code === lang) ?? LANGS[0]

  // Close the language menu on outside tap/click or Escape.
  useEffect(() => {
    if (!langOpen) return
    const onPointer = (e: PointerEvent) => {
      if (langMenuRef.current && !langMenuRef.current.contains(e.target as Node)) setLangOpen(false)
    }
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setLangOpen(false)
    }
    document.addEventListener('pointerdown', onPointer)
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('pointerdown', onPointer)
      document.removeEventListener('keydown', onKey)
    }
  }, [langOpen])

  // Hero video plays only when it can load and the user has not asked for
  // reduced motion; otherwise the CSS sky scene behind it stays visible.
  useEffect(() => {
    const mq = window.matchMedia('(prefers-reduced-motion: reduce)')
    setReducedMotion(mq.matches)
    const onChange = (e: MediaQueryListEvent) => setReducedMotion(e.matches)
    mq.addEventListener('change', onChange)
    return () => mq.removeEventListener('change', onChange)
  }, [])

  const showVideo = !videoFailed && !reducedMotion

  useEffect(() => {
    // Premium marketing page is intentionally light, like the classic landing.
    const root = document.documentElement
    root.setAttribute('data-theme', 'light')
    root.style.colorScheme = 'light'
  }, [])

  useEffect(() => {
    const observer = new IntersectionObserver(
      (entries) => {
        for (const e of entries) {
          if (e.isIntersecting) {
            const idx = STEP_IDS.indexOf(e.target.id as (typeof STEP_IDS)[number])
            if (idx >= 0) setActiveStep(idx)
          }
        }
      },
      { rootMargin: '-45% 0px -45% 0px' }
    )
    STEP_IDS.forEach((id) => {
      const el = document.getElementById(id)
      if (el) observer.observe(el)
    })
    return () => observer.disconnect()
  }, [])

  const scene = (n: 1 | 2 | 3 | 4 | 5) => ({
    label: t[`plj_s${n}_label` as const],
    title: t[`plj_s${n}_title` as const],
    desc: t[`plj_s${n}_desc` as const],
  })
  const s1 = scene(1)
  const s2 = scene(2)
  const s3 = scene(3)
  const s4 = scene(4)
  const s5 = scene(5)

  return (
    <div className="pj-silver-bg min-h-screen font-sans scheme-light text-[#0f172a]">
      {/* Nav */}
      <nav className="flex justify-between items-center px-4 md:px-8 py-4 sticky top-0 z-50 bg-white/85 backdrop-blur-md border-b border-slate-200/70">
        <Link href="/" className="flex items-center gap-2.5" aria-label="Stillastock home">
          <LogoMark size={36} />
          <span className="text-xl font-extrabold tracking-tight text-slate-800">Stillastock</span>
        </Link>
        <div className="flex items-center gap-2 md:gap-4">
          <div ref={langMenuRef} className="relative">
            <button
              type="button"
              onClick={() => setLangOpen((v) => !v)}
              aria-haspopup="menu"
              aria-expanded={langOpen}
              className="min-h-11 min-w-11 px-3 inline-flex items-center gap-1.5 rounded-xl border border-slate-200 bg-white/90 text-sm font-semibold text-slate-700 shadow-sm hover:border-slate-300 hover:text-slate-900 focus-visible:outline-2 focus-visible:outline-blue-600 transition-colors"
            >
              {activeLang.label}
              <ChevronDown size={15} aria-hidden="true" className={'transition-transform duration-200 ' + (langOpen ? 'rotate-180' : '')} />
            </button>
            {langOpen && (
              <div role="menu" aria-label="Language" className="absolute right-0 mt-2 w-36 overflow-hidden rounded-xl border border-slate-200 bg-white shadow-xl py-1 z-50">
                {LANGS.map((l) => (
                  <button
                    key={l.code}
                    type="button"
                    role="menuitem"
                    onClick={() => { setLang(l.code); setLangOpen(false) }}
                    aria-current={lang === l.code}
                    className={
                      'w-full min-h-11 px-3.5 text-left text-sm font-semibold transition-colors ' +
                      (lang === l.code ? 'bg-blue-50 text-blue-700' : 'text-slate-600 hover:bg-slate-50 hover:text-slate-900')
                    }
                  >
                    {l.label}
                    {lang === l.code ? ' ✓' : ''}
                  </button>
                ))}
              </div>
            )}
          </div>
          <Link href="/signup" className="hidden sm:block text-slate-600 hover:text-blue-600 text-sm font-medium transition-colors">{t.plj_get_started}</Link>
          <Link href="/login" className="min-h-11 px-5 py-2 bg-gradient-to-b from-blue-500 via-blue-600 to-blue-700 text-white text-sm font-semibold rounded-xl shadow-md shadow-blue-600/30 ring-1 ring-white/30 hover:brightness-110 hover:shadow-lg active:brightness-95 focus-visible:outline-2 focus-visible:outline-blue-800 transition-all inline-flex items-center">
            {t.plj_login}
            <ArrowRight size={15} className="ml-1" aria-hidden="true" />
          </Link>
        </div>
      </nav>

      {/* Step rail — desktop only */}
      <div ref={railRef} aria-hidden="true" className="hidden lg:flex fixed left-5 top-1/2 -translate-y-1/2 z-40 flex-col items-center gap-3">
        {STEP_IDS.map((id, i) => (
          <a key={id} href={`#${id}`} tabIndex={-1} className="group flex items-center gap-2">
            <span className={
              'block rounded-full transition-all duration-200 ' +
              (activeStep === i ? 'w-3.5 h-3.5 bg-blue-600 ring-4 ring-blue-200' : 'w-2.5 h-2.5 bg-slate-300 group-hover:bg-slate-400')
            } />
          </a>
        ))}
        <span className="mt-1 text-xs font-semibold tracking-widest text-slate-400 [writing-mode:vertical-rl]">FEATURES</span>
      </div>

      {/* Hero — the sky (cinematic video loop over the CSS sky scene) */}
      <header className="relative overflow-hidden bg-gradient-to-b from-sky-300 via-sky-100 to-white">
        <div aria-hidden="true" className="pointer-events-none absolute inset-0">
          <div className="pj-sun absolute top-10 right-[12%] h-24 w-24 rounded-full bg-amber-300/80 blur-md" />
          <div className="pj-sun absolute top-14 right-[13.5%] h-16 w-16 rounded-full bg-amber-200" />
          <CloudShape className="pj-cloud absolute top-24 left-0" />
          <CloudShape className="pj-cloud-slow absolute top-44 left-0" style={{ animationDelay: '-40s' }} />
          <CloudShape className="pj-cloud absolute top-[62%] left-0" style={{ animationDelay: '-65s', transform: 'scale(.7)' }} />
          <svg className="pj-bird absolute top-32 left-0 text-slate-500" width="46" height="16" viewBox="0 0 46 16" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round">
            <path d="M2 10 Q 9 2 16 10 Q 23 2 30 10 Q 37 2 44 10" />
          </svg>
          <div className="pj-plane absolute top-6 left-0 text-slate-600" aria-hidden="true">
            <Plane size={30} />
          </div>
        </div>
        {/* Cinematic hero video: plays on top of the CSS sky scene (which
            acts as its poster). Any load/playback failure hides the video
            and the CSS scene stays visible — the hero is never empty.
            Reduced-motion users never get the video at all. */}
        {showVideo && (
          <video
            aria-hidden="true"
            className="pointer-events-none absolute inset-0 h-full w-full object-cover"
            src={HERO_VIDEO_URL}
            autoPlay
            muted
            loop
            playsInline
            // Avoid eagerly downloading the full hero video on mobile/slow links.
            // The browser fetches metadata first; playback can buffer progressively.
            preload="metadata"
            onError={() => setVideoFailed(true)}
            onStalled={() => setVideoFailed(true)}
          />
        )}
        {/* Silver sheen sweep across the hero (transform-only, subtle). */}
        <div aria-hidden="true" className="pj-sheen pointer-events-none absolute inset-0 overflow-hidden" />
        {/* Silver-tinted wash over the video so the dark headline stays
            readable on every frame (bright sky and darker warehouse/port
            shots), in the same silver tone as the page background. */}
        {showVideo && (
          <div aria-hidden="true" className="pointer-events-none absolute inset-0 bg-gradient-to-b from-[#eef2f7]/75 via-[#e8edf3]/40 to-[#f1f4f8]/90" />
        )}
        <div className="relative max-w-6xl mx-auto px-4 md:px-8 pt-16 pb-20 md:pt-24 md:pb-28 text-center">
          <div className="landing-hero-rise inline-flex items-center gap-2 px-4 py-2 bg-white/80 text-blue-700 rounded-full text-sm font-medium border border-blue-200 shadow-sm">
            <span className="landing-pulse-dot w-2 h-2 bg-blue-500 rounded-full" />
            {t.plj_tagline}
          </div>
          <h1 className="landing-hero-rise text-4xl md:text-6xl font-extrabold text-slate-900 leading-tight mt-6" style={{ animationDelay: '60ms' }}>
            {t.plj_hero_title}{' '}
            <span className="text-blue-600">{t.plj_hero_highlight}</span>
          </h1>
          <p className="landing-hero-rise text-lg text-slate-600 leading-relaxed max-w-2xl mx-auto mt-5" style={{ animationDelay: '120ms' }}>{t.plj_hero_desc}</p>
          <div className="landing-hero-rise flex flex-wrap items-center justify-center gap-4 pt-8" style={{ animationDelay: '180ms' }}>
            <Link href="/signup" className="min-h-11 inline-flex items-center px-8 py-4 bg-[var(--color-primary)] text-white font-bold rounded-2xl shadow-lg hover:shadow-xl hover:brightness-110 hover:-translate-y-0.5 transition-all duration-200">
              {t.plj_get_started}
              <ArrowRight size={18} className="ml-2" aria-hidden="true" />
            </Link>
            <Link href="#step-1" className="min-h-11 inline-flex items-center px-6 py-4 text-slate-600 font-medium hover:text-blue-600 transition-colors duration-200">
              {t.plj_learn_more}
              <ChevronDown size={18} className="ml-1" aria-hidden="true" />
            </Link>
          </div>
          <p className="pj-scroll-hint mt-14 text-sm font-medium text-slate-500 inline-flex flex-col items-center gap-1">
            {t.plj_scroll}
            <ChevronDown size={18} aria-hidden="true" />
          </p>
        </div>
      </header>

      {/* Step 1 — From the sky: dashboard overview */}
      <section id="step-1" className="relative overflow-hidden bg-gradient-to-b from-[#f7f9fc] via-[#edf2f7] to-[#dfe8f1]">
        <div aria-hidden="true" className="pj-parallax pointer-events-none absolute inset-0">
          <CloudShape className="pj-cloud-slow absolute top-10 left-0" style={{ animationDelay: '-70s' }} />
          <CloudShape className="pj-cloud absolute top-40 left-0" style={{ animationDelay: '-20s', transform: 'scale(.8)' }} />
        </div>
        <div className="relative max-w-6xl mx-auto px-4 md:px-8 py-20 md:py-28 grid md:grid-cols-2 gap-10 items-center">
          <div className="landing-scroll">
            <div className="inline-flex items-center gap-2 px-3 py-1.5 bg-sky-100 text-sky-700 rounded-full text-xs font-bold tracking-wide border border-sky-200">
              <Cloud size={14} aria-hidden="true" />{s1.label}
            </div>
            <h2 className="text-3xl md:text-4xl font-extrabold text-slate-900 leading-tight mt-4">{s1.title}</h2>
            <p className="text-lg text-slate-600 leading-relaxed mt-4">{s1.desc}</p>
          </div>
          <div className="landing-scroll pj-tilt relative" style={{ animationDelay: '80ms' }}>
            <div className="pj-tilt-card bg-white rounded-3xl shadow-xl border border-slate-100 p-5">
              <div className="flex items-center justify-between">
                <span className="font-bold text-slate-800">Stillastock</span>
                <span className="text-xs font-semibold text-emerald-600 bg-emerald-50 border border-emerald-100 rounded-full px-2.5 py-1">Live</span>
              </div>
              <div className="flex items-end gap-2 h-28 mt-5" aria-hidden="true">
                {[55, 80, 45, 95, 65, 100, 75].map((h, i) => (
                  <div key={i} className="pj-bar flex-1 rounded-t-lg bg-blue-500" style={{ height: `${h}%`, animationDelay: `${i * 90}ms` }} />
                ))}
              </div>
              <div className="grid grid-cols-3 gap-3 mt-5 text-center">
                <div className="bg-slate-50 rounded-xl py-3"><BarChart3 size={16} className="mx-auto text-blue-600" aria-hidden="true" /><p className="text-xs font-semibold text-slate-600 mt-1">Reports</p></div>
                <div className="bg-slate-50 rounded-xl py-3"><TrendingUp size={16} className="mx-auto text-emerald-600" aria-hidden="true" /><p className="text-xs font-semibold text-slate-600 mt-1">Profit</p></div>
                <div className="bg-slate-50 rounded-xl py-3"><TriangleAlert size={16} className="mx-auto text-amber-600" aria-hidden="true" /><p className="text-xs font-semibold text-slate-600 mt-1">Low stock</p></div>
              </div>
            </div>
            <div className="landing-float absolute -top-4 -right-2 md:-right-4 bg-white rounded-2xl shadow-lg border border-slate-100 px-3 py-2 flex items-center gap-2 text-xs font-semibold text-slate-700">
              <span className="w-2 h-2 rounded-full bg-emerald-500" /> Sale completed
            </div>
            <div className="landing-float absolute -bottom-4 -left-2 md:-left-4 bg-white rounded-2xl shadow-lg border border-slate-100 px-3 py-2 flex items-center gap-2 text-xs font-semibold text-slate-700" style={{ animationDelay: '1.2s' }}>
              <TriangleAlert size={14} className="text-amber-500" aria-hidden="true" /> Low stock alert
            </div>
          </div>
        </div>
      </section>

      {/* Step 2 — The warehouse: inventory */}
      <section id="step-2" className="relative overflow-hidden bg-gradient-to-b from-[#dfe8f1] via-[#e9ebef] to-[#d5dbe3]">
        <div className="relative max-w-6xl mx-auto px-4 md:px-8 py-20 md:py-28 grid md:grid-cols-2 gap-10 items-center">
          <div className="landing-scroll order-2 md:order-1">
            <WarehouseArt />
          </div>
          <div className="landing-scroll order-1 md:order-2" style={{ animationDelay: '80ms' }}>
            <div className="inline-flex items-center gap-2 px-3 py-1.5 bg-amber-100 text-amber-700 rounded-full text-xs font-bold tracking-wide border border-amber-200">
              <Warehouse size={14} aria-hidden="true" />{s2.label}
            </div>
            <h2 className="text-3xl md:text-4xl font-extrabold text-slate-900 leading-tight mt-4">{s2.title}</h2>
            <p className="text-lg text-slate-600 leading-relaxed mt-4">{s2.desc}</p>
          </div>
        </div>
      </section>

      {/* Step 3 — The port: suppliers & shipments */}
      <section id="step-3" className="relative overflow-hidden bg-gradient-to-b from-[#d5dbe3] via-[#e6efef] to-[#d3e5e3]">
        <div className="relative max-w-6xl mx-auto px-4 md:px-8 py-20 md:py-28 grid md:grid-cols-2 gap-10 items-center">
          <div className="landing-scroll">
            <div className="inline-flex items-center gap-2 px-3 py-1.5 bg-teal-100 text-teal-700 rounded-full text-xs font-bold tracking-wide border border-teal-200">
              <Ship size={14} aria-hidden="true" />{s3.label}
            </div>
            <h2 className="text-3xl md:text-4xl font-extrabold text-slate-900 leading-tight mt-4">{s3.title}</h2>
            <p className="text-lg text-slate-600 leading-relaxed mt-4">{s3.desc}</p>
          </div>
          <div className="landing-scroll" style={{ animationDelay: '80ms' }}>
            <SectionVideo src="/landing-distribution1.mp4" reducedMotion={reducedMotion}>
              <PortArt />
            </SectionVideo>
          </div>
        </div>
      </section>

      {/* Step 4 — The shop: POS */}
      <section id="step-4" className="relative overflow-hidden bg-gradient-to-b from-[#d3e5e3] via-[#f0ede6] to-[#e6dfcf]">
        <div className="relative max-w-6xl mx-auto px-4 md:px-8 py-20 md:py-28 grid md:grid-cols-2 gap-10 items-center">
          <div className="landing-scroll order-2 md:order-1">
            <SectionVideo src="/shop-sell.mp4" reducedMotion={reducedMotion}>
              <ShopArt />
            </SectionVideo>
            {/* POS + AI selling, second visual in the shop scene. The
                fallback card keeps the same shape when the video is not
                loaded yet, fails, or reduced motion is on. */}
            <SectionVideo src="/landing-pos.mp4" reducedMotion={reducedMotion} className="mt-4 shadow-lg">
              <div className="flex aspect-video w-full items-center justify-center gap-3 bg-gradient-to-br from-blue-50 to-slate-100">
                <span className="flex h-12 w-12 items-center justify-center rounded-2xl bg-blue-600 text-white shadow-md">
                  <Receipt size={22} aria-hidden="true" />
                </span>
                <span className="text-sm font-bold text-slate-700">POS</span>
              </div>
            </SectionVideo>
          </div>
          <div className="landing-scroll order-1 md:order-2" style={{ animationDelay: '80ms' }}>
            <div className="inline-flex items-center gap-2 px-3 py-1.5 bg-amber-100 text-amber-700 rounded-full text-xs font-bold tracking-wide border border-amber-200">
              <Store size={14} aria-hidden="true" />{s4.label}
            </div>
            <h2 className="text-3xl md:text-4xl font-extrabold text-slate-900 leading-tight mt-4">{s4.title}</h2>
            <p className="text-lg text-slate-600 leading-relaxed mt-4">{s4.desc}</p>
            <div className="flex flex-wrap gap-2 mt-6">
              <span className="inline-flex items-center gap-1.5 bg-white border border-slate-200 rounded-full px-3 py-1.5 text-xs font-semibold text-slate-600">
                <ShoppingCart size={13} className="text-blue-600" aria-hidden="true" /> POS
              </span>
              <span className="inline-flex items-center gap-1.5 bg-white border border-slate-200 rounded-full px-3 py-1.5 text-xs font-semibold text-slate-600">
                <Mic size={13} className="text-blue-600" aria-hidden="true" /> Voice POS
              </span>
              <span className="inline-flex items-center gap-1.5 bg-white border border-slate-200 rounded-full px-3 py-1.5 text-xs font-semibold text-slate-600">
                <Receipt size={13} className="text-blue-600" aria-hidden="true" /> Receipt printing
              </span>
            </div>
          </div>
        </div>
      </section>

      {/* Step 5 — The counter: finance & AI */}
      <section id="step-5" className="relative overflow-hidden bg-slate-900">
        <div aria-hidden="true" className="pointer-events-none absolute inset-0">
          <div className="absolute -top-24 left-1/4 w-96 h-96 rounded-full bg-blue-600/20 blur-3xl" />
          <div className="absolute bottom-0 right-0 w-80 h-80 rounded-full bg-violet-600/20 blur-3xl" />
        </div>
        <div className="relative max-w-6xl mx-auto px-4 md:px-8 py-20 md:py-28 grid md:grid-cols-2 gap-10 items-center">
          <div className="landing-scroll">
            <div className="inline-flex items-center gap-2 px-3 py-1.5 bg-blue-500/20 text-blue-300 rounded-full text-xs font-bold tracking-wide border border-blue-400/30">
              <Landmark size={14} aria-hidden="true" />{s5.label}
            </div>
            <h2 className="text-3xl md:text-4xl font-extrabold text-white leading-tight mt-4">{s5.title}</h2>
            <p className="text-lg text-slate-300 leading-relaxed mt-4">{s5.desc}</p>
          </div>
          <div className="landing-scroll space-y-4" style={{ animationDelay: '80ms' }}>
            <div className="grid grid-cols-2 gap-4">
              <div className="bg-white/10 backdrop-blur border border-white/15 rounded-2xl p-4">
                <div className="flex items-center gap-2 text-emerald-300 text-xs font-bold"><TrendingUp size={14} aria-hidden="true" /> Receivables</div>
                <div className="flex items-end gap-1.5 h-14 mt-3" aria-hidden="true">
                  {[40, 65, 50, 85, 70].map((h, i) => (
                    <div key={i} className="pj-bar flex-1 rounded-t bg-emerald-400" style={{ height: `${h}%`, animationDelay: `${i * 90}ms` }} />
                  ))}
                </div>
              </div>
              <div className="bg-white/10 backdrop-blur border border-white/15 rounded-2xl p-4">
                <div className="flex items-center gap-2 text-amber-300 text-xs font-bold"><Landmark size={14} aria-hidden="true" /> Payables</div>
                <div className="flex items-end gap-1.5 h-14 mt-3" aria-hidden="true">
                  {[70, 45, 80, 55, 60].map((h, i) => (
                    <div key={i} className="pj-bar flex-1 rounded-t bg-amber-400" style={{ height: `${h}%`, animationDelay: `${i * 90}ms` }} />
                  ))}
                </div>
              </div>
            </div>
            <div className="bg-white/10 backdrop-blur border border-white/15 rounded-2xl p-4 flex items-start gap-3">
              <span className="w-9 h-9 shrink-0 rounded-xl bg-blue-600 flex items-center justify-center text-white"><Bot size={18} aria-hidden="true" /></span>
              <div>
                <p className="text-sm font-semibold text-white">AI Assistant</p>
                <p className="text-sm text-slate-300 mt-1">Ask about sales, stock and expenses — by chat or voice, right inside the app.</p>
              </div>
            </div>
            <div className="flex items-center gap-3 text-xs font-semibold text-slate-400">
              <span className="inline-flex items-center gap-1.5"><Package size={13} aria-hidden="true" /> Inventory</span>
              <span className="inline-flex items-center gap-1.5"><Container size={13} aria-hidden="true" /> Shipments</span>
              <span className="inline-flex items-center gap-1.5"><BarChart3 size={13} aria-hidden="true" /> Reports</span>
            </div>
          </div>
        </div>
      </section>

      {/* Closing CTA */}
      <section className="relative overflow-hidden bg-gradient-to-b from-blue-600 to-blue-700">
        <div aria-hidden="true" className="pointer-events-none absolute inset-0">
          <CloudShape className="pj-cloud absolute top-6 left-0 opacity-60" style={{ animationDelay: '-50s' }} />
        </div>
        <div className="relative max-w-4xl mx-auto px-4 md:px-8 py-16 md:py-20 text-center">
          <h2 className="landing-scroll text-3xl md:text-4xl font-extrabold text-white leading-tight">{t.plj_cta_title}</h2>
          <p className="landing-scroll text-lg text-blue-100 mt-4" style={{ animationDelay: '80ms' }}>{t.plj_cta_desc}</p>
          <div className="landing-scroll pt-8" style={{ animationDelay: '140ms' }}>
            <Link href="/signup" className="min-h-11 inline-flex items-center px-10 py-4 bg-white text-blue-700 font-bold rounded-2xl shadow-lg hover:shadow-xl hover:-translate-y-0.5 transition-all duration-200 text-lg">
              {t.plj_start_now}
              <ArrowRight size={18} className="ml-2" aria-hidden="true" />
            </Link>
          </div>
        </div>
      </section>

      {/* Footer */}
      <footer className="bg-slate-900 text-slate-400">
        <div className="max-w-6xl mx-auto px-4 md:px-8 py-10 flex flex-col md:flex-row justify-between items-center gap-4">
          <div className="flex items-center gap-2">
            <LogoMark size={32} />
            <span className="font-bold text-white">Stillastock</span>
            <span className="text-sm hidden sm:inline">· {t.plj_footer_tag}</span>
          </div>
          <div className="flex items-center gap-6 text-sm">
            <Link href="/staff-login" className="hover:text-white transition-colors">{t.plj_staff_login}</Link>
            <Link href="/login" className="hover:text-white transition-colors">{t.plj_admin_login}</Link>
          </div>
        </div>
      </footer>
    </div>
  )
}
