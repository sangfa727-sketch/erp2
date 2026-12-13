'use client'
import Link from 'next/link'
import { useEffect, useState } from 'react'
import {
  ArrowRight, BarChart3, Bot, CheckCircle2, Landmark, Mail, Mic,
  Package, Receipt, ShoppingCart, Sparkles, TrendingUp, TriangleAlert,
  Users, Zap,
} from 'lucide-react'

/* Landing copy lives here (not the global i18n JSON) because the page is a
   standalone light marketing page with its own language switcher. Every
   language object must keep the exact same fields. All claims describe
   modules that actually exist in the app: POS (+ voice POS), inventory
   (GRN / damaged stock / sales returns / shipments), finance (AR/AP,
   bank accounts, money flow, expenses), customers & suppliers with credit
   balances, reports (sales, gross profit on the dashboard, low-stock
   alerts), staff management, and the in-app voice + AI assistant. */
const content = {
  en: {
    tagline: 'Smart POS & ERP System',
    hero_title: 'Manage your business',
    hero_highlight: 'Smarter than ever.',
    hero_desc: 'All-in-one POS & ERP system designed for local businesses. Control stock, accounting, and sales — all in one place.',
    get_started: 'Get Started',
    learn_more: 'Learn more',
    login: 'Login',
    strip_label: 'Everything in one place',
    modules: ['POS', 'Inventory', 'Finance', 'Reports', 'Staff', 'AI Assistant'],
    preview_title: "Today's overview",
    preview_revenue: 'Revenue',
    preview_products: 'Products',
    preview_receivables: 'Receivables',
    preview_expenses: 'Expenses',
    preview_top_products: 'Top Products',
    preview_sale: 'Sale completed',
    preview_stock: 'Low stock alert',
    features_title: 'Everything you need to run your business',
    features_desc: 'Powerful features designed for local businesses',
    features: [
      { title: 'Smart POS', desc: 'Fast checkout with customer tracking, price editing, and receipt printing — even hands-free with voice POS.' },
      { title: 'Inventory Control', desc: 'Real-time stock tracking with GRN, damaged stock, sales returns, and shipment management.' },
      { title: 'Finance & Accounting', desc: 'Track money in and out — receivables, payables, bank accounts, money flow, and expenses.' },
      { title: 'Customers & Suppliers', desc: 'Manage customers and suppliers with credit balance tracking on every account.' },
      { title: 'Reports & Analytics', desc: 'Sales reports, gross profit on your dashboard, and low-stock alerts in real time.' },
      { title: 'AI Assistant', desc: 'Ask about sales, stock, and expenses by chat or voice — your AI assistant built right into the app.' },
    ],
    how_title: 'From opening to closing, in three steps',
    how_desc: 'No complicated setup. Start selling the same day.',
    steps: [
      { title: 'Set up your shop', desc: 'Create your account, add your products and prices, and invite your staff.' },
      { title: 'Sell with POS', desc: 'Check out customers in seconds, print receipts, and record every sale automatically.' },
      { title: 'See profit & stock', desc: 'Watch revenue, profit, and stock levels on your dashboard — and let AI answer the rest.' },
    ],
    ai_title: 'Meet your AI Business Assistant',
    ai_desc: 'Ask your AI assistant about sales, stock, and expenses — anytime, right inside the app.',
    ai_points: [
      'Ask about sales, stock & expenses',
      'Chat or speak, hands-free at the counter',
      'Built into the app — no extra setup',
    ],
    cta_title: 'Ready to get started?',
    cta_desc: 'Join businesses already using Stillastock to manage their operations.',
    start_now: "Start Now — It's Free",
    staff_login: 'Staff Login',
    admin_login: 'Admin Login',
    footer_tag: 'Smart POS & ERP for Local Businesses',
  },
  my: {
    tagline: 'သေချာတဲ့ POS & ERP စနစ်',
    hero_title: 'သင့်စီးပွားရေးကို',
    hero_highlight: 'ပိုမိုထိရောက်စွာ စီမံပါ။',
    hero_desc: 'ဒေသခံစီးပွားရေးများအတွက် ဒီဇိုင်းထုတ်ထားသော all-in-one POS & ERP စနစ်။ ကုန်ပစ္စည်း၊ စာရင်းကိုင်၊ ရောင်းအားများကို တစ်နေရာတည်းမှ ထိန်းချုပ်ပါ။',
    get_started: 'စတင်သုံးမည်',
    learn_more: 'ပိုမိုကြည့်မည်',
    login: 'ဝင်မည်',
    strip_label: 'အားလုံး တစ်နေရာတည်း',
    modules: ['POS', 'ကုန်ပစ္စည်း', 'ဘဏ္ဍာရေး', 'အစီရင်ခံစာ', 'ဝန်ထမ်း', 'AI အကူ'],
    preview_title: 'ယနေ့ အကျဉ်းချုပ်',
    preview_revenue: 'ဝင်ငွေ',
    preview_products: 'ကုန်ပစ္စည်း',
    preview_receivables: 'ရရန် အကြွေး',
    preview_expenses: 'ကုန်ကျစရိတ်',
    preview_top_products: 'အရောင်းရဆုံး ကုန်ပစ္စည်း',
    preview_sale: 'ရောင်းချမှု ပြီးပါပြီ',
    preview_stock: 'ကုန်ပစ္စည်း နည်းနေသည်',
    features_title: 'စီးပွားရေးလုပ်ဆောင်ရန် လိုအပ်သမျှ',
    features_desc: 'ဒေသခံစီးပွားရေးများအတွက် ရည်ရွယ်ပြုလုပ်ထားသည်',
    features: [
      { title: 'POS စနစ်', desc: 'Customer tracking၊ ဈေးနှုန်းပြင်ဆင်မှုနှင့် ဘောက်ချာပုံနှိပ်ခြင်းပါ မြန်ဆန်သော checkout — အသံဖြင့် POS သုံးလို့လည်း ရသည်။' },
      { title: 'ကုန်ပစ္စည်းထိန်းချုပ်မှု', desc: 'GRN၊ ပျက်စီးသောကုန်ပစ္စည်း၊ ရောင်းအားပြန်အမ်းနှင့် ပို့ဆောင်မှုစနစ်ဖြင့် real-time ကုန်လက်ကျန် tracking။' },
      { title: 'ဘဏ္ဍာရေး & စာရင်းကိုင်', desc: 'ဝင်ငွေထွက်ငွေ အကုန်လုံး — ရရန် အကြွေး၊ ပေးရန် အကြွေး၊ ဘဏ်အကောင့်၊ ငွေစီးဆင်းမှုနှင့် ကုန်ကျစရိတ်များ။' },
      { title: 'ဖောက်သည် & ပေးသွင်းသူ', desc: 'ကြွေးကျန်ငွေ tracking ဖြင့် ဖောက်သည်နှင့် ပေးသွင်းသူများ စီမံမည်။' },
      { title: 'အစီရင်ခံစာ & ခွဲခြမ်းစိတ်ဖြာမှု', desc: 'ရောင်းအားအစီရင်ခံစာ၊ dashboard ပေါ်က အမြတ်နှင့် ကုန်ပစ္စည်းနည်းနေကြောင်း သတိပေးချက်တွေ real-time ဖြင့်။' },
      { title: 'AI အကူအညီ', desc: 'ရောင်းချမှု၊ ကုန်လက်ကျန်၊ ကုန်ကျစရိတ်တွေကို စာရိုက်မေးနိုင်သလို အသံဖြင့်လည်း မေးနိုင်သည် — app ထဲမှာ တပ်ဆင်ပြီးသား AI အကူအညီ။' },
    ],
    how_title: 'ဆိုင်ဖွင့်ချိန်ကနေ ပိတ်ချိန်အထိ၊ အဆင့် ၃ ဆင့်တည်း',
    how_desc: 'ရှုပ်ထွေးတဲ့ setup မလိုဘူး။ ဒီနေ့ပဲ ရောင်းလို့ရပြီ။',
    steps: [
      { title: 'ဆိုင်ကို စတင်သတ်မှတ်ပါ', desc: 'အကောင့်ဖွင့်ပြီး ကုန်ပစ္စည်းနဲ့ ဈေးနှုန်းတွေ ထည့်ပါ၊ ဝန်ထမ်းတွေကို ဖိတ်ခေါ်ပါ။' },
      { title: 'POS နဲ့ ရောင်းချပါ', desc: 'ဖောက်သည်တွေကို စက္ကန့်ပိုင်းအတွင်း ငွေရှင်းပေးပါ၊ ဘောက်ချာထုတ်ပါ၊ ရောင်းချမှုတိုင်းကို အလိုအလျောက် မှတ်တမ်းတင်ပါ။' },
      { title: 'အမြတ်နဲ့ ကုန်လက်ကျန်ကို ကြည့်ပါ', desc: 'ဝင်ငွေ၊ အမြတ်နဲ့ ကုန်လက်ကျန်ကို dashboard မှာ ကြည့်ပါ — ကျန်တာကို AI က ဖြေပေးပါလိမ့်မယ်။' },
    ],
    ai_title: 'AI စီးပွားရေးအကူအညီကို တွေ့ဆုံပါ',
    ai_desc: 'ရောင်းချမှု၊ ကုန်လက်ကျန်၊ ကုန်ကျစရိတ်တွေကို AI ကနေ မေးမြန်းနိုင်ပါသည် — app ထဲမှာပဲ၊ အချိန်မရွေး။',
    ai_points: [
      'ရောင်းအား၊ ကုန်လက်ကျန်နဲ့ ကုန်ကျစရိတ် မေးနိုင်သည်',
      'စာရိုက်မေးနိုင်သလို အသံဖြင့်လည်း မေးနိုင်သည်',
      'App ထဲမှာ တပ်ဆင်ပြီးသား — သီးသန့် setup မလို',
    ],
    cta_title: 'စတင်ရန် အဆင်သင့်ဖြစ်ပြီလား?',
    cta_desc: 'Stillastock ကို သုံးပြီး စီးပွားရေးကို ထိရောက်စွာ စီမံနေသော လုပ်ငန်းများနှင့် ပူးပေါင်းပါ။',
    start_now: 'ယခုစတင်မည် — အခမဲ့',
    staff_login: 'Staff ဝင်မည်',
    admin_login: 'Admin ဝင်မည်',
    footer_tag: 'ဒေသခံစီးပွားရေးများအတွက် Smart POS & ERP',
  },
  th: {
    tagline: 'ระบบ POS & ERP อัจฉริยะ',
    hero_title: 'จัดการธุรกิจของคุณ',
    hero_highlight: 'อย่างชาญฉลาดกว่าเดิม',
    hero_desc: 'ระบบ POS & ERP แบบครบวงจร ออกแบบมาสำหรับธุรกิจท้องถิ่น ควบคุมสต็อก บัญชี และยอดขาย ทั้งหมดในที่เดียว',
    get_started: 'เริ่มต้นใช้งาน',
    learn_more: 'เรียนรู้เพิ่มเติม',
    login: 'เข้าสู่ระบบ',
    strip_label: 'ทุกอย่างในที่เดียว',
    modules: ['POS', 'สินค้าคงคลัง', 'การเงิน', 'รายงาน', 'พนักงาน', 'ผู้ช่วย AI'],
    preview_title: 'ภาพรวมวันนี้',
    preview_revenue: 'รายได้',
    preview_products: 'สินค้า',
    preview_receivables: 'ลูกหนี้',
    preview_expenses: 'ค่าใช้จ่าย',
    preview_top_products: 'สินค้าขายดี',
    preview_sale: 'ขายสำเร็จแล้ว',
    preview_stock: 'สินค้าใกล้หมด',
    features_title: 'ทุกสิ่งที่คุณต้องการในการดำเนินธุรกิจ',
    features_desc: 'ฟีเจอร์อันทรงพลังสำหรับธุรกิจท้องถิ่น',
    features: [
      { title: 'POS อัจฉริยะ', desc: 'ชำระเงินรวดเร็วพร้อมติดตามลูกค้า แก้ไขราคา และพิมพ์ใบเสร็จ — ใช้เสียงสั่งงานได้ด้วย Voice POS' },
      { title: 'ควบคุมสินค้าคงคลัง', desc: 'ติดตามสต็อกแบบเรียลไทม์ด้วย GRN สินค้าเสียหาย การคืนสินค้า และการจัดการจัดส่ง' },
      { title: 'การเงินและบัญชี', desc: 'ติดตามเงินเข้าและออกทั้งหมด — ลูกหนี้ เจ้าหนี้ บัญชีธนาคาร กระแสเงินสด และค่าใช้จ่าย' },
      { title: 'ลูกค้าและซัพพลายเออร์', desc: 'จัดการลูกค้าและซัพพลายเออร์พร้อมติดตามยอดเครดิตของทุกบัญชี' },
      { title: 'รายงานและการวิเคราะห์', desc: 'รายงานยอดขาย กำไรขั้นต้นบนแดชบอร์ด และการแจ้งเตือนสินค้าใกล้หมดแบบเรียลไทม์' },
      { title: 'ผู้ช่วย AI', desc: 'ถามเรื่องยอดขาย สต็อก และค่าใช้จ่ายได้ทั้งพิมพ์และพูด — ผู้ช่วย AI ที่อยู่ในแอปแล้ว' },
    ],
    how_title: 'ตั้งแต่เปิดร้านถึงปิดร้าน ใน 3 ขั้นตอน',
    how_desc: 'ไม่ต้องตั้งค่าซับซ้อน เริ่มขายได้ตั้งแต่วันนี้',
    steps: [
      { title: 'ตั้งค่าร้านของคุณ', desc: 'สร้างบัญชี เพิ่มสินค้าและราคา แล้วเชิญพนักงานของคุณ' },
      { title: 'ขายด้วย POS', desc: 'ชำระเงินให้ลูกค้าในไม่กี่วินาที พิมพ์ใบเสร็จ และบันทึกทุกการขายโดยอัตโนมัติ' },
      { title: 'ดูกำไรและสต็อก', desc: 'ดูรายได้ กำไร และสต็อกบนแดชบอร์ด — ส่วนที่เหลือถาม AI ได้เลย' },
    ],
    ai_title: 'พบกับ AI ผู้ช่วยธุรกิจของคุณ',
    ai_desc: 'ถาม AI เกี่ยวกับยอดขาย สต็อก และค่าใช้จ่าย ได้ทุกเมื่อ ในแอป',
    ai_points: [
      'ถามเรื่องยอดขาย สต็อก และค่าใช้จ่าย',
      'พิมพ์หรือพูดก็ได้ สะดวกที่เคาน์เตอร์',
      'อยู่ในแอปแล้ว — ไม่ต้องติดตั้งเพิ่ม',
    ],
    cta_title: 'พร้อมเริ่มต้นแล้วหรือยัง?',
    cta_desc: 'เข้าร่วมกับธุรกิจที่ใช้ Stillastock ในการจัดการการดำเนินงานแล้ว',
    start_now: 'เริ่มเลย — ฟรี',
    staff_login: 'เข้าสู่ระบบพนักงาน',
    admin_login: 'เข้าสู่ระบบผู้ดูแล',
    footer_tag: 'Smart POS & ERP สำหรับธุรกิจท้องถิ่น',
  },
}

const LANGS = [
  { code: 'en', label: 'EN' },
  { code: 'my', label: 'မြန်မာ' },
  { code: 'th', label: 'ไทย' },
]

const FEATURE_ICONS = [ShoppingCart, Package, Landmark, Users, BarChart3, Bot]
const FEATURE_TINTS = [
  'bg-blue-50 text-blue-600 border-blue-100',
  'bg-emerald-50 text-emerald-600 border-emerald-100',
  'bg-amber-50 text-amber-600 border-amber-100',
  'bg-violet-50 text-violet-600 border-violet-100',
  'bg-rose-50 text-rose-600 border-rose-100',
  'bg-sky-50 text-sky-600 border-sky-100',
]
const MODULE_ICONS = [ShoppingCart, Package, Landmark, BarChart3, Users, Bot]
const PREVIEW_CARDS = [
  { labelKey: 'preview_revenue', val: 'K 632,000', icon: TrendingUp, bar: 'bg-blue-500' },
  { labelKey: 'preview_products', val: '124 SKUs', icon: Package, bar: 'bg-emerald-500' },
  { labelKey: 'preview_receivables', val: 'K 120,000', icon: Mail, bar: 'bg-amber-500' },
  { labelKey: 'preview_expenses', val: 'K 2,099', icon: Receipt, bar: 'bg-rose-500' },
] as const

export default function LandingPage() {
  const [lang, setLang] = useState<'en'|'my'|'th'>('my')
  const c = content[lang]

  useEffect(() => {
    const saved = localStorage.getItem('app_lang') as 'en'|'my'|'th'|null
    if (saved && ['en','my','th'].includes(saved)) setLang(saved)
    const root = document.documentElement
    // Classic landing is a fixed light design, but the forced light theme
    // must not leak into the next page: restore the saved theme on unmount,
    // otherwise dark-theme users get a mixed palette on /login and beyond.
    const prevTheme = root.getAttribute('data-theme')
    const prevColorScheme = root.style.colorScheme
    root.setAttribute('data-theme', 'light')
    root.style.colorScheme = 'light'
    return () => {
      if (prevTheme) root.setAttribute('data-theme', prevTheme)
      else root.removeAttribute('data-theme')
      root.style.colorScheme = prevColorScheme
    }
  }, [])

  const switchLang = (l: 'en'|'my'|'th') => {
    setLang(l)
    localStorage.setItem('app_lang', l)
  }

  return (
    <div className="min-h-screen font-sans scheme-light bg-slate-50 text-[#0f172a]">

      {/* Nav */}
      <nav className="flex justify-between items-center px-4 md:px-8 py-4 sticky top-0 z-50 bg-white/85 backdrop-blur-md border-b border-slate-100">
        <div className="flex items-center gap-2">
          <div className="w-9 h-9 bg-blue-600 rounded-xl flex items-center justify-center text-white font-bold text-lg shadow-sm">S</div>
          <span className="text-xl font-bold text-slate-800">Stillastock</span>
        </div>
        <div className="flex items-center gap-2 md:gap-4">
          {/* Lang switcher */}
          <div className="flex items-center gap-1 bg-slate-100 rounded-xl p-1" role="group" aria-label="Language">
            {LANGS.map(l => (
              <button key={l.code} onClick={() => switchLang(l.code as any)}
                className={"min-h-8 px-2.5 py-1 rounded-lg text-xs font-semibold transition-all duration-150 " + (lang === l.code ? "bg-white shadow text-blue-600" : "text-slate-500 hover:text-slate-700")}>
                {l.label}
              </button>
            ))}
          </div>
          <Link href="/signup" className="hidden sm:block text-slate-600 hover:text-blue-600 text-sm font-medium transition-colors">{c.get_started}</Link>
          <Link href="/login" className="min-h-11 px-4 py-2 bg-[var(--color-primary)] text-white text-sm font-semibold rounded-xl hover:brightness-110 transition-all shadow-sm inline-flex items-center">
            {c.login}
            <ArrowRight size={15} className="ml-1" aria-hidden="true" />
          </Link>
        </div>
      </nav>

      {/* Hero */}
      <section className="relative overflow-hidden">
        <div aria-hidden="true" className="pointer-events-none absolute inset-0">
          <div className="absolute -top-24 -left-24 w-96 h-96 rounded-full bg-blue-200/40 blur-3xl" />
          <div className="absolute top-40 -right-24 w-96 h-96 rounded-full bg-sky-200/40 blur-3xl" />
          <div className="absolute bottom-0 left-1/3 w-72 h-72 rounded-full bg-indigo-100/50 blur-3xl" />
        </div>
        <div className="relative max-w-6xl mx-auto px-4 md:px-8 pt-12 pb-16 md:pt-20 md:pb-24 flex flex-col md:flex-row items-center gap-10 md:gap-12">
          <div className="md:w-1/2 space-y-6">
            <div className="landing-hero-rise inline-flex items-center gap-2 px-4 py-2 bg-blue-50 text-blue-700 rounded-full text-sm font-medium border border-blue-200">
              <span className="landing-pulse-dot w-2 h-2 bg-blue-500 rounded-full" />
              {c.tagline}
            </div>
            <h1 className="landing-hero-rise text-3xl md:text-5xl font-extrabold text-slate-900 leading-tight" style={{ animationDelay: '60ms' }}>
              {c.hero_title}{' '}
              <span className="text-blue-600">{c.hero_highlight}</span>
            </h1>
            <p className="landing-hero-rise text-lg text-slate-500 leading-relaxed" style={{ animationDelay: '120ms' }}>{c.hero_desc}</p>
            <div className="landing-hero-rise flex flex-wrap items-center gap-4 pt-2" style={{ animationDelay: '180ms' }}>
              <Link href="/signup" className="min-h-11 inline-flex items-center px-8 py-4 bg-[var(--color-primary)] text-white font-bold rounded-2xl shadow-lg hover:shadow-xl hover:brightness-110 hover:-translate-y-0.5 transition-all duration-200">
                {c.get_started}
                <ArrowRight size={18} className="ml-2" aria-hidden="true" />
              </Link>
              <Link href="#features" className="min-h-11 inline-flex items-center px-6 py-4 text-slate-600 font-medium hover:text-blue-600 transition-colors duration-200">
                {c.learn_more}
              </Link>
            </div>
            <div className="landing-hero-rise pt-2" style={{ animationDelay: '240ms' }}>
              <p className="text-xs font-semibold uppercase tracking-widest text-slate-400 mb-3">{c.strip_label}</p>
              <div className="flex flex-wrap gap-2">
                {c.modules.map((m, i) => {
                  const ModIcon = MODULE_ICONS[i]
                  return (
                    <span key={m} className="inline-flex items-center gap-1.5 px-3 py-1.5 bg-white border border-slate-200 rounded-full text-xs font-semibold text-slate-600 shadow-sm">
                      <ModIcon size={13} className="text-blue-600" aria-hidden="true" />
                      {m}
                    </span>
                  )
                })}
              </div>
            </div>
          </div>

          {/* Dashboard preview */}
          <div className="md:w-1/2 w-full landing-hero-rise relative" style={{ animationDelay: '150ms' }}>
            <div className="bg-white rounded-3xl shadow-2xl border border-slate-100 overflow-hidden p-4">
              <div className="bg-slate-800 rounded-2xl p-4 space-y-3">
                <div className="flex items-center gap-2 mb-1">
                  <div className="w-3 h-3 rounded-full bg-red-400" />
                  <div className="w-3 h-3 rounded-full bg-yellow-400" />
                  <div className="w-3 h-3 rounded-full bg-green-400" />
                  <div className="flex-1 flex items-center px-3 bg-slate-700 rounded-full h-5 ml-2">
                    <span className="text-slate-300 text-xs font-medium truncate">{c.preview_title}</span>
                  </div>
                </div>
                <div className="grid grid-cols-2 gap-2">
                  {PREVIEW_CARDS.map((card) => {
                    const CardIcon = card.icon
                    return (
                      <div key={card.labelKey} className="bg-slate-700 rounded-xl p-3">
                        <div className="flex items-center justify-between mb-2">
                          <div className={"w-6 h-1 " + card.bar + " rounded-full"} />
                          <CardIcon size={14} className="text-slate-400" aria-hidden="true" />
                        </div>
                        <p className="text-slate-400 text-xs">{(c as any)[card.labelKey]}</p>
                        <p className="text-white font-bold text-sm mt-1">{card.val}</p>
                      </div>
                    )
                  })}
                </div>
                <div className="bg-slate-700 rounded-xl p-3 mt-2">
                  <p className="text-slate-400 text-xs mb-2">{c.preview_top_products}</p>
                  {['Product A', 'Product B', 'Product C'].map((p, i) => (
                    <div key={i} className="flex items-center gap-2 mb-1.5">
                      <div className="flex-1 bg-slate-600 rounded-full h-2 overflow-hidden">
                        <div className="landing-bar bg-blue-500 h-2 rounded-full" style={{ width: `${80 - i * 20}%`, animationDelay: `${300 + i * 120}ms` }} />
                      </div>
                      <span className="text-slate-400 text-xs w-16 text-right">{p}</span>
                    </div>
                  ))}
                </div>
              </div>
            </div>
            {/* Floating chips */}
            <div className="landing-float absolute -left-2 md:-left-6 top-8 hidden sm:flex items-center gap-2 bg-white rounded-2xl shadow-lg border border-slate-100 px-3 py-2">
              <CheckCircle2 size={16} className="text-emerald-500 flex-shrink-0" aria-hidden="true" />
              <span className="text-xs font-semibold text-slate-700">{c.preview_sale}</span>
            </div>
            <div className="landing-float absolute -right-2 md:-right-4 bottom-10 hidden sm:flex items-center gap-2 bg-white rounded-2xl shadow-lg border border-slate-100 px-3 py-2" style={{ animationDelay: '1.2s' }}>
              <TriangleAlert size={16} className="text-amber-500 flex-shrink-0" aria-hidden="true" />
              <span className="text-xs font-semibold text-slate-700">{c.preview_stock}</span>
            </div>
          </div>
        </div>
      </section>

      {/* Features */}
      <section id="features" className="py-20 bg-[#ffffff]">
        <div className="max-w-6xl mx-auto px-4 md:px-8">
          <div className="landing-scroll text-center mb-14">
            <h2 className="text-2xl md:text-3xl font-bold text-slate-900 mb-3">{c.features_title}</h2>
            <p className="text-slate-500">{c.features_desc}</p>
          </div>
          <div className="grid grid-cols-1 sm:grid-cols-2 md:grid-cols-3 gap-4 md:gap-6">
            {c.features.map((f, i) => {
              const FIcon = FEATURE_ICONS[i]
              return (
                <div key={i} className="landing-scroll p-6 rounded-2xl border border-slate-100 bg-white hover:shadow-lg hover:-translate-y-1 transition-all duration-200">
                  <div className={"w-11 h-11 rounded-xl border flex items-center justify-center mb-4 " + FEATURE_TINTS[i]}>
                    <FIcon size={20} aria-hidden="true" />
                  </div>
                  <h3 className="font-bold text-slate-800 mb-2">{f.title}</h3>
                  <p className="text-slate-500 text-sm leading-relaxed">{f.desc}</p>
                </div>
              )
            })}
          </div>
        </div>
      </section>

      {/* How it works */}
      <section className="py-20 bg-slate-50">
        <div className="max-w-6xl mx-auto px-4 md:px-8">
          <div className="landing-scroll text-center mb-14">
            <h2 className="text-2xl md:text-3xl font-bold text-slate-900 mb-3">{c.how_title}</h2>
            <p className="text-slate-500">{c.how_desc}</p>
          </div>
          <div className="relative grid grid-cols-1 md:grid-cols-3 gap-8 md:gap-6">
            <div aria-hidden="true" className="hidden md:block absolute top-6 left-[18%] right-[18%] h-px bg-slate-200" />
            {c.steps.map((s, i) => (
              <div key={i} className="landing-scroll relative text-center md:text-left">
                <div className="relative z-10 w-12 h-12 mx-auto md:mx-0 rounded-2xl bg-blue-600 text-white font-bold text-lg flex items-center justify-center shadow-md mb-4">
                  {i + 1}
                </div>
                <h3 className="font-bold text-slate-800 mb-2">{s.title}</h3>
                <p className="text-slate-500 text-sm leading-relaxed max-w-sm mx-auto md:mx-0">{s.desc}</p>
              </div>
            ))}
          </div>
        </div>
      </section>

      {/* AI Section */}
      <section className="relative py-20 bg-gradient-to-br from-blue-600 via-blue-700 to-indigo-800 overflow-hidden">
        <div aria-hidden="true" className="pointer-events-none absolute inset-0">
          <div className="absolute -top-20 right-10 w-72 h-72 rounded-full bg-white/10 blur-3xl" />
          <div className="absolute -bottom-24 left-10 w-72 h-72 rounded-full bg-indigo-400/20 blur-3xl" />
        </div>
        <div className="landing-scroll relative max-w-4xl mx-auto px-4 md:px-8 text-center">
          <div className="w-16 h-16 mx-auto mb-6 rounded-3xl bg-white/15 border border-white/25 flex items-center justify-center shadow-lg">
            <Bot size={30} className="text-white" aria-hidden="true" />
          </div>
          <h2 className="text-2xl md:text-3xl font-bold text-white mb-4">{c.ai_title}</h2>
          <p className="text-blue-100 text-lg mb-8 leading-relaxed max-w-2xl mx-auto">{c.ai_desc}</p>
          <div className="flex flex-wrap justify-center gap-2 md:gap-3">
            {c.ai_points.map((p, i) => {
              const PIcon = [Sparkles, Mic, Zap][i]
              return (
                <span key={i} className="inline-flex items-center gap-2 px-4 py-2.5 bg-white/15 text-white rounded-full text-sm font-medium border border-white/25">
                  <PIcon size={15} aria-hidden="true" />
                  {p}
                </span>
              )
            })}
          </div>
        </div>
      </section>

      {/* CTA */}
      <section className="py-20 bg-slate-50">
        <div className="landing-scroll max-w-2xl mx-auto px-4 md:px-8 text-center">
          <h2 className="text-3xl font-bold text-slate-900 mb-4">{c.cta_title}</h2>
          <p className="text-slate-500 mb-8">{c.cta_desc}</p>
          <Link href="/signup" className="min-h-11 inline-flex items-center px-10 py-4 bg-[var(--color-primary)] text-white font-bold rounded-2xl shadow-lg hover:shadow-xl hover:brightness-110 hover:-translate-y-0.5 transition-all duration-200 text-lg">
            {c.start_now}
            <ArrowRight size={18} className="ml-2" aria-hidden="true" />
          </Link>
        </div>
      </section>

      {/* Footer */}
      <footer className="text-slate-400 py-10 px-8 bg-slate-900">
        <div className="max-w-6xl mx-auto flex flex-col md:flex-row justify-between items-center gap-4">
          <div className="flex items-center gap-2">
            <div className="w-7 h-7 bg-blue-600 rounded-lg flex items-center justify-center text-white font-bold text-sm">S</div>
            <span className="text-white font-semibold">Stillastock</span>
          </div>
          <p className="text-sm text-center">© 2026 Stillastock. {c.footer_tag}.</p>
          <div className="flex gap-6 text-sm">
            <Link href="/staff-login" className="hover:text-white transition-colors">{c.staff_login}</Link>
            <Link href="/login" className="hover:text-white transition-colors">{c.admin_login}</Link>
          </div>
        </div>
      </footer>
    </div>
  )
}
