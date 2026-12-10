// /opt/erp1/src/components/ai/ChatBubble.tsx
// Stillastock AI ChatBubble v3.1 (2026-06-23)
// =============================================================================
// CHANGES from v3:
//   • NAV:{path} tag support — agent can navigate to whitelisted pages
//     (auto-execute with 600ms delay; whitelist enforced client-side)
//   • Display strips both CONFIRM and NAV tags
//   • Backward compatible: replies without NAV tag behave identically
// CHANGES from v2:
//   • Browser Web Speech API REPLACED with Gemini 2.5 Flash Native Audio
//     (~95% Burmese accuracy vs ~70% from browser STT)
//   • Voice commands during chat input:
//       - "မဟုတ်ဘူး" / "ပြန်စ" / "ဖျက်" → clear input
//       - "ပို့လိုက်" / "အတည်ပြု" → auto-send current input
//       - YES/NO words still trigger pending CONFIRM cards
//   • VAD (Voice Activity Detection) auto-stops recording on 2s silence
//   • Editable transcript: voice output goes into input box for user review
//   • Language follows the system/app language (top-bar i18n); no own switcher
//   • Modern UI: glassmorphism, smooth animations, wave-bar mic indicator,
//     refined typography and spacing
//   • PRESERVED: CONFIRM:{tool,args} parsing, /api/ai/execute flow, drag-to-move,
//     session persistence, new-chat button
// =============================================================================

'use client';

import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type CSSProperties,
} from 'react';
import { usePathname, useRouter } from 'next/navigation';
import { SpeakButton } from './SpeakButton';
import { useChatMode } from '@/hooks/useChatMode';
import {
  ModeIndicatorButton,
  MODE_CARDS,
  MODE_HEADING,
} from './ModeSelector';
import { VoiceModeChat } from './VoiceModeChat';
import { useI18n } from '@/lib/i18n';
import {
  loadSession,
  saveSession,
  addMessage,
  updateLastMessage,
  setBubbleOpen,
  setLanguage,
  getRecentHistory,
  type ChatSession,
  type ChatMessage,
} from '@/lib/chat/sessionManager';

type Lang = 'my' | 'en' | 'th';

const N8N_WEBHOOK = 'https://stailla.xyz/webhook/erp-chat';
const TRANSCRIBE_ENDPOINT = '/api/voice/gemini-transcribe';

// Recording behavior
const SILENCE_THRESHOLD = 18;   // 0-255 byte amplitude; below = silent
const SILENCE_DURATION_MS = 700; // ms of continuous silence → auto-stop
const MIN_RECORDING_MS = 450;   // don't auto-stop before this (after speech)
const MAX_RECORDING_MS = 20000; // safety cap

// Speech-onset detection (anti-noise / false-trigger fix)
const SPEECH_ONSET_THRESHOLD = 28; // higher than silence — requires real speech
const SPEECH_ONSET_WINDOW_MS = 1800; // wait this long for speech to start
const NOISE_FLOOR_FRAMES = 5;     // consecutive frames above threshold = real speech

// =============================================================================
// Localization
// =============================================================================
interface Labels {
  title: string;
  placeholder: string;
  listening: string;
  processing: string;
  live: string;
  close: string;
  sendHint: string;
  empty: string;
  errorSend: string;
  errorMic: string;
  errorTranscribe: string;
  thinking: string;
  mic: string;
  stopRec: string;
  confirm: string;
  cancel: string;
  executing: string;
  executed: string;
  cancelled: string;
  saleSuccess: string;
  purchaseSuccess: string;
  expenseSuccess: string;
  paymentSuccess: string;
  receiveSuccess: string;
  voiceCleared: string;
  voiceSent: string;
  noAudio: string;
}

const L: Record<Lang, Labels> = {
  my: {
    title: 'AI လက်ထောက်',
    placeholder: 'စာရိုက်ပါ ဒါမှမဟုတ် မိုက်ခ်ဖိပါ...',
    listening: 'နားထောင်နေ...',
    processing: 'အသံကို စစ်နေ...',
    live: 'Live',
    close: 'ပိတ်ရန်',
    sendHint: 'ပို့ရန်',
    empty: 'မင်္ဂလာပါ! စာဖြင့်ဖြစ်စေ၊ အသံဖြင့်ဖြစ်စေ မေးနိုင်ပါတယ်။',
    errorSend: 'မပို့နိုင်ပါ။ ထပ်ကြိုးစားပါ။',
    errorMic: 'မိုက်ခ်ဖွင့်လို့မရပါ။ Browser permission စစ်ပါ။',
    errorTranscribe: 'အသံ ပြောင်းလို့မရပါ။ ထပ်ပြောကြည့်ပါ။',
    thinking: 'စဉ်းစားနေ...',
    mic: 'အသံဖိ',
    stopRec: 'ရပ်ရန်',
    confirm: '✓ ဟုတ်ကဲ့',
    cancel: '✗ မဟုတ်ပါ',
    executing: 'မှတ်နေ...',
    executed: '✓ မှတ်ပြီးပါပြီ',
    cancelled: '✗ ဖျက်လိုက်ပါပြီ',
    saleSuccess: '✓ ရောင်းအား မှတ်ပြီး။ Receipt',
    purchaseSuccess: '✓ ဝယ်ယူမှတ်ပြီး။ PO',
    expenseSuccess: '✓ ကုန်ကျစရိတ်မှတ်ပြီး။',
    paymentSuccess: '✓ ငွေပေးချေမှု မှတ်ပြီး။',
    receiveSuccess: '✓ ပစ္စည်း လက်ခံပြီးပါပြီ။ PO',
    voiceCleared: '↺ ဖျက်လိုက်ပါပြီ',
    voiceSent: '➤ ပို့လိုက်ပါပြီ',
    noAudio: 'အသံ မရှင်းပါ၊ ပြန်ပြောကြည့်ပါ',
  },
  en: {
    title: 'AI Assistant',
    placeholder: 'Type or tap mic to speak...',
    listening: 'Listening...',
    processing: 'Processing audio...',
    live: 'Live',
    close: 'Close',
    sendHint: 'Send',
    empty: 'Hi! Type a message or tap the mic to speak.',
    errorSend: 'Failed to send. Try again.',
    errorMic: 'Could not open mic. Check browser permission.',
    errorTranscribe: 'Could not transcribe audio. Try again.',
    thinking: 'Thinking...',
    mic: 'Mic',
    stopRec: 'Stop',
    confirm: '✓ Yes',
    cancel: '✗ No',
    executing: 'Saving...',
    executed: '✓ Done',
    cancelled: '✗ Cancelled',
    saleSuccess: '✓ Sale recorded. Receipt',
    purchaseSuccess: '✓ Purchase recorded. PO',
    expenseSuccess: '✓ Expense recorded.',
    paymentSuccess: '✓ Payment recorded.',
    receiveSuccess: '✓ Goods received. PO',
    voiceCleared: '↺ Cleared',
    voiceSent: '➤ Sent',
    noAudio: 'No clear audio detected, please try again.',
  },
  th: {
    title: 'ผู้ช่วย AI',
    placeholder: 'พิมพ์หรือกดไมค์เพื่อพูด...',
    listening: 'กำลังฟัง...',
    processing: 'กำลังประมวลผล...',
    live: 'Live',
    close: 'ปิด',
    sendHint: 'ส่ง',
    empty: 'สวัสดี! พิมพ์ข้อความหรือกดไมค์',
    errorSend: 'ส่งไม่สำเร็จ ลองใหม่',
    errorMic: 'เปิดไมค์ไม่ได้ ตรวจสอบสิทธิ์',
    errorTranscribe: 'แปลงเสียงไม่สำเร็จ ลองใหม่',
    thinking: 'กำลังคิด...',
    mic: 'ไมค์',
    stopRec: 'หยุด',
    confirm: '✓ ใช่',
    cancel: '✗ ไม่',
    executing: 'กำลังบันทึก...',
    executed: '✓ บันทึกแล้ว',
    cancelled: '✗ ยกเลิก',
    saleSuccess: '✓ บันทึกการขาย',
    purchaseSuccess: '✓ บันทึกการซื้อ PO',
    expenseSuccess: '✓ บันทึกค่าใช้จ่าย',
    paymentSuccess: '✓ บันทึกชำระเงิน',
    receiveSuccess: '✓ รับสินค้า PO',
    voiceCleared: '↺ ล้างแล้ว',
    voiceSent: '➤ ส่งแล้ว',
    noAudio: 'เสียงไม่ชัด ลองใหม่',
  },
};

const SYSTEM_PROMPT: Record<Lang, string> = {
  my: 'သင်သည် Stillastock POS/ERP စနစ်၏ အထောက်အကူ AI ဖြစ်သည်။ စာရေးမ တစ်ယောက်ကဲ့သို့ ယဉ်ကျေးစွာ၊ တိုတောင်းစွာ၊ သဘာဝကျစွာ မြန်မာဘာသာဖြင့် ပြန်ဖြေပါ။',
  en: 'You are the Stillastock POS/ERP assistant. Reply concisely and naturally.',
  th: 'คุณคือผู้ช่วย AI ของระบบ POS/ERP Stillastock ตอบแบบกระชับและเป็นธรรมชาติ',
};

// =============================================================================
// CONFIRM parser (unchanged from v2 — DB-write contract)
// =============================================================================
const CONFIRM_RE = /CONFIRM:\s*(\{[\s\S]*?\})\s*$/m;

interface ParsedConfirm {
  tool: string;
  args: Record<string, unknown>;
}

function parseConfirmBlock(text: string): {
  display: string;
  payload: ParsedConfirm | null;
} {
  if (!text) return { display: text, payload: null };
  const match = text.match(CONFIRM_RE);
  if (!match) return { display: text, payload: null };
  try {
    const obj = JSON.parse(match[1]);
    if (typeof obj?.tool !== 'string' || typeof obj?.args !== 'object') {
      return { display: text, payload: null };
    }
    const display = text.replace(CONFIRM_RE, '').trim();
    return { display, payload: { tool: obj.tool, args: obj.args || {} } };
  } catch {
    return { display: text, payload: null };
  }
}

function buildSuccessMessage(tool: string, result: any, t: Labels): string {
  const r = result || {};
  const amt = (v: any) => (v ? ` — ${Number(v).toLocaleString()} ကျပ်` : '');
  switch (tool) {
    case 'rpc_record_sale':
      return `${t.saleSuccess} ${r.trans_no || ''}${amt(r.total_amount || r.grand_total)}`.trim();
    case 'rpc_record_purchase':
      return `${t.purchaseSuccess} ${r.po_no || ''}${amt(r.grand_total)}`.trim();
    case 'rpc_record_expense':
      return `${t.expenseSuccess}${amt(r.amount)}`;
    case 'rpc_record_ar_payment':
    case 'rpc_record_ap_payment':
      return `${t.paymentSuccess}${amt(r.amount)}`;
    case 'rpc_receive_purchase':
      return `${t.receiveSuccess} ${r.po_no || ''}`.trim();
    default:
      return t.executed;
  }
}

// =============================================================================
// NAV parser (read-only UI navigation, auto-executes 600ms after reply arrives)
// Pattern: agent appends `NAV:{"path":"/route"}` to its reply.
// Behavior: tag stripped from display; path validated against whitelist; if
// valid AND no CONFIRM tag in same reply, router.push(path) is scheduled.
// Whitelist enforces relative paths only (no external URLs, no protocol-relative).
// =============================================================================
const NAV_RE = /NAV:\s*(\{[\s\S]*?\})\s*$/m;

const NAV_WHITELIST: RegExp[] = [
  /^\/$/,
  /^\/dashboard(\/.*)?(\?.*)?$/,
  /^\/pos(\/.*)?(\?.*)?$/,
  /^\/voice-pos(\/.*)?(\?.*)?$/,
  /^\/customers(\/.*)?(\?.*)?$/,
  /^\/suppliers(\/.*)?(\?.*)?$/,
  /^\/admin(\/.*)?(\?.*)?$/,
  /^\/inventory(\/.*)?(\?.*)?$/,
  /^\/damaged-stock(\/.*)?(\?.*)?$/,
  /^\/purchases(\/.*)?(\?.*)?$/,
  /^\/grn(\/.*)?(\?.*)?$/,
  /^\/reports(\/.*)?(\?.*)?$/,
  /^\/finance(\/.*)?(\?.*)?$/,
  /^\/employees(\/.*)?(\?.*)?$/,
  /^\/expenses(\/.*)?(\?.*)?$/,
  /^\/finance\/money-flow(\/.*)?(\?.*)?$/,
  /^\/sales-return(\/.*)?(\?.*)?$/,
  /^\/shipments(\/.*)?(\?.*)?$/,
  /^\/settings(\/.*)?(\?.*)?$/,
  /^\/support(\/.*)?(\?.*)?$/,
];

function isPathAllowed(path: string): boolean {
  if (typeof path !== 'string' || !path.startsWith('/')) return false;
  if (path.startsWith('//')) return false; // block protocol-relative
  return NAV_WHITELIST.some(re => re.test(path));
}

function parseNavBlock(text: string): {
  display: string;
  path: string | null;
} {
  if (!text) return { display: text, path: null };
  const match = text.match(NAV_RE);
  if (!match) return { display: text, path: null };
  const cleaned = text.replace(NAV_RE, '').trim();
  try {
    const obj = JSON.parse(match[1]);
    const rawPath = typeof obj?.path === 'string' ? obj.path : null;
    if (!rawPath) {
      console.warn('[NAV] Missing path in tag:', match[1]);
      return { display: cleaned, path: null };
    }
    if (!isPathAllowed(rawPath)) {
      console.warn('[NAV] Rejected path (not in whitelist):', rawPath);
      return { display: cleaned, path: null };
    }
    return { display: cleaned, path: rawPath };
  } catch {
    console.warn('[NAV] Invalid JSON in NAV tag');
    return { display: cleaned, path: null };
  }
}

// =============================================================================
// Voice command patterns
// =============================================================================
// CONFIRM card YES/NO (only matches when card is pending)
const YES_WORDS = /^\s*(ဟုတ်(ကဲ့|ပါ)?|အတည်ပြု|အိုကေ|yes|ok(ay)?|confirm|y|ใช่|ตกลง)[\s။\.!]*$/i;
const NO_WORDS = /^\s*(မဟုတ်(ပါ|ဘူး|သေး)?|မလို|ပယ်ဖျက်|no|cancel|n|ไม่|ยกเลิก)[\s။\.!]*$/i;

// Input-box voice commands (work any time)
const CMD_CLEAR = /^\s*(မဟုတ်(ဘူး|သေး|ပါ)|ပြန်စ|ဖျက်(ပါ|လိုက်)?|မပို့နဲ့|ပြန်စပြောမယ်|clear|nevermind)[\s။\.!]*$/i;
const CMD_SEND  = /^\s*(ပို့(ပါ|လိုက်|ပေး)?|အတည်ပြု(ပေး)?|ပို့လိုက်ပါ|send( it)?)[\s။\.!]*$/i;

type Command = 'yes' | 'no' | 'clear' | 'send' | null;

function detectCommand(text: string, hasPendingConfirm: boolean): Command {
  const t = text.trim();
  if (!t) return null;
  if (hasPendingConfirm) {
    if (YES_WORDS.test(t)) return 'yes';
    if (NO_WORDS.test(t)) return 'no';
  }
  if (CMD_CLEAR.test(t)) return 'clear';
  if (CMD_SEND.test(t)) return 'send';
  return null;
}

// =============================================================================
// Component
// =============================================================================
export default function ChatBubble() {
  const router = useRouter();

  // System language (top-bar i18n) — the bubble follows it; no own switcher.
  const { lang: sysLang } = useI18n();

  const [session, setSession] = useState<ChatSession | null>(null);
  const [mounted, setMounted] = useState(false);
  const [inputText, setInputText] = useState('');
  const [isSending, setIsSending] = useState(false);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);
  const [confirmStatus, setConfirmStatus] = useState<
    Record<string, 'pending' | 'executing' | 'done' | 'cancelled'>
  >({});

  // Recording state
  const [recState, setRecState] = useState<'idle' | 'recording' | 'transcribing'>('idle');
  const [audioLevel, setAudioLevel] = useState(0); // 0-1 for wave bars
  const [flashMsg, setFlashMsg] = useState<string | null>(null);

  // Lock state — hide ChatBubble when screen is PIN-locked
  const [isLocked, setIsLocked] = useState(false);

  // E2a: Chat/Voice mode (persisted in localStorage)
  const [mode, setMode] = useChatMode();

  // Mode-picker pop-up: FAB tap shows the Chat/Voice choice instead of
  // opening the panel directly. Route-aware FAB lift for /voice-pos.
  const pathname = usePathname() || '';
  const [pickerOpen, setPickerOpen] = useState(false);

  // Drag state — the launcher is a floating bubble the user can drag
  // anywhere except over the sidebar (see clampBubblePos). Position is
  // persisted so it survives reloads and page changes.
  const BUBBLE_POS_KEY = 'stillastock_bubble_pos';
  const [position, setPosition] = useState({ x: 0, y: 0 });
  const [isDragging, setIsDragging] = useState(false);
  const dragStartRef = useRef({ x: 0, y: 0, posX: 0, posY: 0 });
  // Single source of truth for the tap/drag gesture (bubble-tap-fix).
  // Refs, not React state: pointermove events can arrive before the
  // post-pointerdown re-render, and a state-gated move handler drops
  // them, which made dragging work only sometimes.
  const pointerActiveRef = useRef(false);
  const draggingRef = useRef(false);
  // Mirror of `position` for the drag handlers: pointer handlers can
  // outlive renders mid-drag, so the start position must never come
  // from a stale closure.
  const positionRef = useRef({ x: 0, y: 0 });
  // When the picker last opened: the synthetic click that follows a
  // quick tap is hit-tested AFTER the picker/backdrop mount, so it can
  // land on the backdrop (picker closes instantly) or on the Voice
  // card (voice opens on a single tap). Clicks inside this window are
  // that tap's own ghost click and are ignored (see isPickerGhostClick).
  const pickerOpenedAtRef = useRef(0);
  // Set on drag end when the pointer actually moved: the click that
  // follows pointerup must not toggle the orb mic.
  const suppressTapRef = useRef(false);
  // Mobile sidebar drawer open (AppLayout dispatches
  // 'erp_sidebar_drawer_change'): while open the bubble layer drops
  // below the drawer so it never sits on top of the sidebar menu.
  const [drawerOpen, setDrawerOpen] = useState(false);
  // Fresh page load: never restore an open voice/chat UI (see the
  // reset effect below).
  const freshLoadResetRef = useRef(false);

  // Clamp the bubble inside the viewport and OUTSIDE the desktop
  // sidebar column (w-56 = 224px expanded, w-16 = 64px collapsed, at
  // the md breakpoint where the sidebar becomes a static column).
  // On mobile (<768px) the sidebar is an overlay drawer, so the full
  // width is available — the drawer-open z-index drop handles overlap.
  const clampBubblePos = useCallback(
    (x: number, y: number) => {
      const w = window.innerWidth;
      const h = window.innerHeight;
      const isDesktop = w >= 768;
      let collapsed = false;
      try {
        collapsed = localStorage.getItem('erp_sidebar_collapsed') === '1';
      } catch {}
      const minX = isDesktop ? (collapsed ? 64 : 224) + 12 : 10;
      const maxX = w - 70;
      // Bottom edge of the 60px bubble stays 16px above the viewport
      // bottom (safe-area / home-indicator clearance on mobile).
      const maxY =
        pathname === '/voice-pos' ? h - 230 : h - 76;
      return {
        x: Math.max(minX, Math.min(x, Math.max(minX, maxX))),
        y: Math.max(10, Math.min(y, Math.max(10, maxY))),
      };
    },
    [pathname],
  );

  // Recording refs
  const mediaRecorderRef = useRef<MediaRecorder | null>(null);
  const audioChunksRef = useRef<Blob[]>([]);
  const audioContextRef = useRef<AudioContext | null>(null);
  const analyserRef = useRef<AnalyserNode | null>(null);
  const mediaStreamRef = useRef<MediaStream | null>(null);
  const silenceStartRef = useRef<number>(0);
  const recordingStartRef = useRef<number>(0);
  const vadFrameRef = useRef<number | null>(null);

  const scrollRef = useRef<HTMLDivElement>(null);
  const inputRef = useRef<HTMLTextAreaElement>(null);

  // ───────────────── lifecycle ─────────────────
  useEffect(() => {
    const loaded = loadSession();
    setSession(loaded);
    setMounted(true);
    const w = window.innerWidth;
    const h = window.innerHeight;
    // Restore the user's saved bubble position (clamped to this
    // viewport + sidebar); default is the bottom-right corner.
    let restored: { x: number; y: number } | null = null;
    try {
      const raw = localStorage.getItem(BUBBLE_POS_KEY);
      if (raw) {
        const parsed = JSON.parse(raw) as { x: number; y: number };
        if (Number.isFinite(parsed.x) && Number.isFinite(parsed.y)) {
          restored = parsed;
        }
      }
    } catch {}
    setPosition(
      clampBubblePos(restored?.x ?? w - 80, restored?.y ?? h - 100),
    );
    positionRef.current = clampBubblePos(
      restored?.x ?? w - 80,
      restored?.y ?? h - 100,
    );
    // Mount-only: position restore + session load run once per page
    // load. (clampBubblePos closes over the mount-time pathname, which
    // is what the initial clamp needs; route changes are handled by
    // the /voice-pos lift effect and the sidebar reclamp effect.)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // Fresh page load: ALWAYS start closed at the FAB — never restore an
  // open voice/chat UI. Root cause of the desktop bug: a persisted
  // voice mode ('voice'/'orb' in stillastock_chat_mode) + isOpen=true
  // (in stillastock_chat_session) made the component render the voice
  // HUD/orb straight away on load, so the FAB — and the mode picker —
  // never appeared on desktop, while mobile (fresh stored state) showed
  // the picker correctly. Messages/history still persist; only the open
  // UI resets. The FAB tap → mode picker is the only entry point.
  useEffect(() => {
    if (freshLoadResetRef.current) return;
    if (!mounted || !session) return;
    freshLoadResetRef.current = true;
    if (session.isOpen) setSession(setBubbleOpen(session, false));
    if (mode === 'voice' || mode === 'orb') setMode(null);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [mounted, session, mode]);

  // Keep the bubble in sync with the position state (drag handlers
  // read this ref so they never see a stale closure mid-drag).
  useEffect(() => {
    positionRef.current = position;
  }, [position]);

  // Keep the bubble out of the sidebar column when it expands/collapses
  // (Sidebar dispatches 'erp_sidebar_collapsed_change'; storage events
  // cover cross-tab changes).
  useEffect(() => {
    const reclamp = () => setPosition((p) => clampBubblePos(p.x, p.y));
    const onCollapse = () => reclamp();
    const onStorage = (e: StorageEvent) => {
      if (e.key === 'erp_sidebar_collapsed') reclamp();
    };
    window.addEventListener('erp_sidebar_collapsed_change', onCollapse);
    window.addEventListener('storage', onStorage);
    // Viewport changes (window resize, device rotation, mobile URL bar
    // showing/hiding, visual-viewport resize): the clamped position
    // goes stale otherwise and the bubble can fall below the fold,
    // which read as "sometimes the bubble doesn't appear".
    window.addEventListener('resize', reclamp);
    window.visualViewport?.addEventListener('resize', reclamp);
    return () => {
      window.removeEventListener('erp_sidebar_collapsed_change', onCollapse);
      window.removeEventListener('storage', onStorage);
      window.removeEventListener('resize', reclamp);
      window.visualViewport?.removeEventListener('resize', reclamp);
    };
  }, [clampBubblePos]);

  // Mobile drawer: drop the bubble layer below the drawer (z-230) while
  // it is open so the bubble never sits on top of the sidebar menu.
  // The bubble stays mounted (voice keeps running); only its z-index
  // changes, and it reappears when the drawer closes.
  useEffect(() => {
    const onDrawer = (e: Event) => {
      const detail = (e as CustomEvent).detail;
      if (detail && typeof detail.open === 'boolean') {
        setDrawerOpen(detail.open);
      }
    };
    window.addEventListener('erp_sidebar_drawer_change', onDrawer);
    return () =>
      window.removeEventListener('erp_sidebar_drawer_change', onDrawer);
  }, []);

  // /voice-pos: keep the FAB above the bottom action bar (~110px tall) on
  // desktop, where the FAB is positioned from JS state. Mobile is handled
  // by the .erp2-chatbubble-launcher--voice-pos CSS rule.
  useEffect(() => {
    if (pathname !== '/voice-pos') return;
    setPosition((p) => {
      const liftY = window.innerHeight - 230;
      return p.y > liftY ? { ...p, y: liftY } : p;
    });
  }, [pathname]);

  // Escape closes the mode picker.
  useEffect(() => {
    if (!pickerOpen) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setPickerOpen(false);
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [pickerOpen]);

  // Follow the system language: whenever it changes (or a stored session
  // still carries an older language), sync session.language. Guarded so it
  // never loops — setLanguage only fires while the two differ.
  useEffect(() => {
    if (session && session.language !== sysLang) {
      setSession(setLanguage(session, sysLang));
    }
  }, [session, sysLang]);

  useEffect(() => {
    if (scrollRef.current) {
      scrollRef.current.scrollTop = scrollRef.current.scrollHeight;
    }
  }, [session?.messages.length]);

  useEffect(() => {
    if (!flashMsg) return;
    const t = setTimeout(() => setFlashMsg(null), 1500);
    return () => clearTimeout(t);
  }, [flashMsg]);

  // Lock state sync — hide ChatBubble whenever PIN lock is active
  useEffect(() => {
    // Initial: read from localStorage
    try {
      setIsLocked(localStorage.getItem('pin_lock_active') === '1');
    } catch {}

    // Same-tab updates via custom event from AppLayout
    const onLockEvent = (e: Event) => {
      const detail = (e as CustomEvent).detail;
      if (detail && typeof detail.locked === 'boolean') {
        setIsLocked(detail.locked);
      }
    };
    window.addEventListener('pin_lock_change', onLockEvent);

    // Cross-tab updates via storage events
    const onStorage = (e: StorageEvent) => {
      if (e.key === 'pin_lock_active') {
        setIsLocked(e.newValue === '1');
      }
    };
    window.addEventListener('storage', onStorage);

    return () => {
      window.removeEventListener('pin_lock_change', onLockEvent);
      window.removeEventListener('storage', onStorage);
    };
  }, []);

  // When locked, stop any active recording
  useEffect(() => {
    if (isLocked && recState === 'recording') {
      stopRecordingInternal(false);
      setRecState('idle');
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [isLocked]);

  // Cleanup recording on unmount
  useEffect(() => {
    return () => {
      stopRecordingInternal(false);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // ───────────────── pending CONFIRM card ─────────────────
  const pendingConfirm = useMemo(() => {
    if (!session) return null;
    for (let i = session.messages.length - 1; i >= 0; i--) {
      const m = session.messages[i];
      if (m.role !== 'assistant') continue;
      const status = confirmStatus[m.id] || 'pending';
      if (status !== 'pending') continue;
      const { payload } = parseConfirmBlock(m.content);
      if (payload) return { messageId: m.id, payload };
    }
    return null;
  }, [session, confirmStatus]);

  // Sprint D4b (2026-07-20): latest sendMessage ref (fn defined below) for task-chain.
  const sendMessageRef = useRef<((t: string) => void) | null>(null);
  useEffect(() => { sendMessageRef.current = sendMessage; });

  // ───────────────── CONFIRM execute / cancel ─────────────────
  const executeConfirm = useCallback(
    async (messageId: string, payload: ParsedConfirm) => {
      if (!session) return;
      setConfirmStatus(s => ({ ...s, [messageId]: 'executing' }));
      setErrorMsg(null);
      try {
        const res = await fetch('/api/ai/execute', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            tool: payload.tool,
            args: payload.args,
            language: session.language,
          }),
        });
        const data = await res.json().catch(() => ({}));
        if (!res.ok || !data.ok) {
          throw new Error(data?.error || `HTTP ${res.status}`);
        }
        const t = L[session.language];
        const updated = addMessage(session, {
          role: 'assistant',
          content: buildSuccessMessage(payload.tool, data.result, t),
          lang: session.language,
        });
        setSession(updated);
        setConfirmStatus(s => ({ ...s, [messageId]: 'done' }));
        // Sprint D5b (2026-07-21): payment-type-driven receipt auto-print.
        // Cash sale = auto-print immediately (customer takes receipt).
        // Credit sale = save to localStorage only, no auto-nav
        //   (customer receives receipt on AR settlement — Sprint D6).
        if (
          payload.tool === 'rpc_record_sale' &&
          (data.result as any)?.receipt &&
          typeof window !== 'undefined'
        ) {
          try {
            localStorage.setItem(
              'pos_last_receipt',
              JSON.stringify((data.result as any).receipt)
            );
            const paymentType = (payload.args as any)?.p_payment_type;
            if (paymentType !== 'credit') {
              setTimeout(() => {
                try { router.push('/pos/receipt?t=' + Date.now()); } catch {}
              }, 800);
            }
          } catch (e) {
            console.error('[ChatBubble] receipt post-process failed:', e);
          }
        }
        // Sprint D4b (2026-07-20): task-chain continuation after create success.
        // Gemini Flash does not auto-continue multi-step requests after a
        // create CONFIRM succeeds (D4 Rule 2 failure) — resend original message.
        if (
          (payload.tool === 'rpc_create_contact' || payload.tool === 'rpc_create_product') &&
          typeof window !== 'undefined'
        ) {
          try {
            const cIdx = updated.messages.findIndex(m => m.id === messageId);
            const lastUserMsg = cIdx > 0
              ? updated.messages.slice(0, cIdx).filter(m => m.role === 'user').slice(-1)[0]
              : null;
            // Chain only if original msg has sale/receipt intent:
            // \u101b\u1031\u102c\u1004\u103a\u1038 sell, \u101d\u101a\u103a buy,
            // \u101a\u1030 take(credit), receipt variants (bauk/phauk/pauk-cha)
            const CHAIN_RE = /\u101b\u1031\u102c\u1004\u103a\u1038|\u101d\u101a\u103a|\u101a\u1030|\u1018\u1031\u102c\u1000\u103a\u1001\u103b\u102c|\u1016\u1031\u102c\u1000\u103a\u1001\u103b\u102c|\u1015\u1031\u102b\u1000\u103a\u1001\u103b|voucher|receipt/i;
            if (lastUserMsg && CHAIN_RE.test(lastUserMsg.content)) {
              const createdName =
                (payload.args as any)?.p_contact_name || (payload.args as any)?.p_name || '';
              const continuation =
                (createdName ? createdName + ' \u1000\u102d\u102f \u1011\u100a\u103a\u1037\u1015\u103c\u102e\u1038\u1015\u103c\u102e\u104b ' : '') +
                '\u1019\u1030\u101c request \u1000\u102d\u102f \u1006\u1000\u103a\u101c\u102f\u1015\u103a\u1015\u102b: ' +
                lastUserMsg.content;
              setTimeout(() => {
                try { sendMessageRef.current?.(continuation); } catch {}
              }, 700);
            }
          } catch (e) {
            console.error('[ChatBubble] task-chain continuation failed:', e);
          }
        }
      } catch (e: any) {
        const updated = addMessage(session, {
          role: 'assistant',
          content: `${e?.message || 'Unknown error'}`,
          lang: session.language,
        });
        setSession(updated);
        setConfirmStatus(s => ({ ...s, [messageId]: 'pending' }));
      }
    },
    [session]
  );

  const cancelConfirm = useCallback(
    (messageId: string) => {
      if (!session) return;
      setConfirmStatus(s => ({ ...s, [messageId]: 'cancelled' }));
      const updated = addMessage(session, {
        role: 'assistant',
        content: L[session.language].cancelled,
        lang: session.language,
      });
      setSession(updated);
    },
    [session]
  );

  // ───────────────── send text to n8n ─────────────────
  const sendMessage = useCallback(
    async (rawText: string) => {
      if (!session || !rawText.trim() || isSending) return;

      // Sprint D3c (2026-07-04): client-side receipt intent bypass.
      // Agent hallucinates trans_no (v6.1 prompt rules alone insufficient).
      // If user asks for receipt only, navigate using localStorage.pos_last_receipt.
      if (typeof window !== 'undefined') {
        // \u1018\u1031\u102c\u1000\u103a\u1001\u103b\u102c bauk-cha
        // \u1016\u1031\u102c\u1000\u103a\u1001\u103b\u102c phauk-cha
        // \u1015\u1031\u102b\u1000\u103a\u1001\u103b     pauk-cha (STT)
        const RECEIPT_KW_RE = /\u1018\u1031\u102c\u1000\u103a\u1001\u103b\u102c|\u1016\u1031\u102c\u1000\u103a\u1001\u103b\u102c|\u1015\u1031\u102b\u1000\u103a\u1001\u103b|voucher|receipt|invoice/i;
        // \u101b\u1031\u102c\u1004\u103a\u1038 raung (sell)
        // \u101d\u101a\u103a we (buy)
        // \u1019\u103e\u1010\u103a mhat (record)
        const PRINT_INTENT_RE = /\u1011\u102f\u1010\u103a|\u1016\u103d\u1004\u103a\u1037|\u1015\u103c|print|show|open|issue/i;
        const SALE_VERB_RE = /\u101b\u1031\u102c\u1004\u103a\u1038|\u101d\u101a\u103a|\u1019\u103e\u1010\u103a|sell|buy|record/i;
        // Past reference markers: past marker (\u1010\u1032\u1037/\u1001\u1032\u1037/\u1015\u103c\u102e\u1038) or demonstrative (\u1011\u102d\u102f/\u1021\u1032\u1037\u1012\u102e/\u1001\u102f\u1014\u1000/\u1005\u1031\u102c\u1005\u1031\u102c/\u1011\u102c\u1038)
        const PAST_MARKER_RE = /\u1010\u1032\u1037|\u1001\u1032\u1037|\u1011\u102d\u102f|\u1021\u1032\u1037\u1012\u102e|\u1001\u102f\u1014\u1000|\u1005\u1031\u102c\u1005\u1031\u102c|\u1011\u102c\u1038/;
        const _trimmed = rawText.trim();
        if (_trimmed.length < 60 && RECEIPT_KW_RE.test(_trimmed) && PRINT_INTENT_RE.test(_trimmed) && (!SALE_VERB_RE.test(_trimmed) || PAST_MARKER_RE.test(_trimmed))) {
          try {
            const _raw = localStorage.getItem('pos_last_receipt');
            if (_raw) {
              const _parsed = JSON.parse(_raw);
              const _tn = _parsed?.transactionId || '';
              let _u = addMessage(session, {
                role: 'user',
                content: _trimmed,
                lang: session.language,
              });
              // "\u2705 \u1018\u1031\u102c\u1000\u103a\u1001\u103b\u102c <tn> \u1016\u103d\u1004\u103a\u1037\u1015\u1031\u1038\u1015\u102b\u1019\u101a\u103a\u104b"
              // = "\u2713 bauk-cha <tn> phwint-pay-pa-mal."
              const _ack = _tn
                ? `\u2705 \u1018\u1031\u102c\u1000\u103a\u1001\u103b\u102c ${_tn} \u1016\u103d\u1004\u103a\u1037\u1015\u1031\u1038\u1015\u102b\u1019\u101a\u103a\u104b`
                : `\u2705 \u1014\u1031\u102c\u1000\u103a\u1006\u102f\u1036\u1038 \u1018\u1031\u102c\u1000\u103a\u1001\u103b\u102c \u1016\u103d\u1004\u103a\u1037\u1015\u1031\u1038\u1015\u102b\u1019\u101a\u103a\u104b`;
              _u = addMessage(_u, {
                role: 'assistant',
                content: _ack,
                lang: session.language,
              });
              setSession(_u);
              setInputText('');
              setTimeout(() => {
                try { router.push('/pos/receipt?t=' + Date.now()); } catch {}
              }, 500);
              return;
            }
          } catch (e) {
            console.error('[ChatBubble] Sprint D3c bypass failed:', e);
          }
        }
      }

      setErrorMsg(null);
      setIsSending(true);

      let updated = addMessage(session, {
        role: 'user',
        content: rawText.trim(),
        lang: session.language,
      });
      updated = addMessage(updated, {
        role: 'assistant',
        content: '',
        lang: session.language,
      });
      setSession(updated);
      setInputText('');

      try {
        const history = getRecentHistory(updated, 20).filter(
          (m, i, arr) =>
            !(i === arr.length - 1 && m.role === 'assistant' && !m.content)
        );
        const aiRequestStartedAt = performance.now();
        const res = await fetch(N8N_WEBHOOK, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            sessionId: session.id,
            session_id: session.id, // n8n Normalize reads either
            language: session.language,
            lang: session.language, // explicit hint for n8n Normalize
            system: SYSTEM_PROMPT[session.language],
            message: rawText.trim(),
            input_mode: 'chat',
            history: history.map(m => ({ role: m.role, content: m.content })),
          }),
        });
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        const data = await res.json();
        // This measures total n8n wait (workflow + model + response transfer).
        // It does not log prompt, transcript, reply, or session identifiers.
        console.info('[ERP2 latency]', {
          phase: 'n8n_chat',
          client_ms: Math.round(performance.now() - aiRequestStartedAt),
          ok: res.ok,
          response_bytes: (() => {
            try { return new TextEncoder().encode(JSON.stringify(data)).length; }
            catch { return null; }
          })(),
        });
        const reply =
          data?.output ||
          data?.reply ||
          data?.message ||
          data?.text ||
          (typeof data === 'string' ? data : '') ||
          '...';
        const replyText = String(reply);
        setSession(updateLastMessage(updated, replyText));

        // NAV trigger — auto-navigate if reply contains NAV:{path} AND no
        // CONFIRM tag (CONFIRM takes precedence; user must resolve it first).
        const { path: navPath } = parseNavBlock(replyText);
        const { payload: confirmPayload } = parseConfirmBlock(replyText);
        if (navPath && !confirmPayload) {
          setTimeout(() => {
            try {
              router.push(navPath);
            } catch (navErr) {
              console.error('[NAV] router.push failed:', navErr);
            }
          }, 600);
        }
      } catch (e: any) {
        console.error('[ChatBubble] send failed:', e);
        setErrorMsg(L[session.language].errorSend);
        const trimmed: ChatSession = {
          ...updated,
          messages: updated.messages.slice(0, -1),
        };
        saveSession(trimmed);
        setSession(trimmed);
      } finally {
        setIsSending(false);
      }
    },
    [session, isSending, router]
  );

  // ───────────────── voice command handling ─────────────────
  const handleVoiceTranscript = useCallback(
    (transcript: string) => {
      if (!session) return;
      const t = L[session.language];
      const cmd = detectCommand(transcript, !!pendingConfirm);

      if (cmd === 'yes' && pendingConfirm) {
        executeConfirm(pendingConfirm.messageId, pendingConfirm.payload);
        return;
      }
      if (cmd === 'no' && pendingConfirm) {
        cancelConfirm(pendingConfirm.messageId);
        return;
      }
      if (cmd === 'clear') {
        setInputText('');
        setFlashMsg(t.voiceCleared);
        return;
      }
      if (cmd === 'send') {
        const current = inputText.trim();
        if (current) {
          setFlashMsg(t.voiceSent);
          sendMessage(current);
        }
        return;
      }
      // Default: append transcript to input box (editable)
      setInputText(prev => (prev ? `${prev} ${transcript}` : transcript));
    },
    [
      session,
      pendingConfirm,
      executeConfirm,
      cancelConfirm,
      inputText,
      sendMessage,
    ]
  );

  // ───────────────── recording: start / stop ─────────────────
  const stopRecordingInternal = useCallback((sendForTranscription: boolean) => {
    // Cancel VAD loop
    if (vadFrameRef.current !== null) {
      cancelAnimationFrame(vadFrameRef.current);
      vadFrameRef.current = null;
    }
    setAudioLevel(0);

    // Stop MediaRecorder
    const rec = mediaRecorderRef.current;
    if (rec && rec.state !== 'inactive') {
      try {
        rec.stop();
      } catch {}
    }
    if (!sendForTranscription) {
      // Discard chunks
      audioChunksRef.current = [];
      mediaRecorderRef.current = null;
    }
    // Release mic
    const stream = mediaStreamRef.current;
    if (stream) {
      stream.getTracks().forEach(track => track.stop());
      mediaStreamRef.current = null;
    }
    // Close audio context
    if (audioContextRef.current && audioContextRef.current.state !== 'closed') {
      audioContextRef.current.close().catch(() => {});
      audioContextRef.current = null;
    }
    analyserRef.current = null;
    silenceStartRef.current = 0;
  }, []);

  const transcribeAudio = useCallback(
    async (blob: Blob) => {
      if (!session) return;
      setRecState('transcribing');
      setErrorMsg(null);
      const t = L[session.language];
      try {
        const formData = new FormData();
        formData.append('audio', blob, 'voice.webm');
        formData.append('language', session.language);
        const transcribeStartedAt = performance.now();
        const res = await fetch(TRANSCRIBE_ENDPOINT, {
          method: 'POST',
          body: formData,
        });
        const data = await res.json().catch(() => ({}));
        // Log timings only; never log audio, transcript, session ID, or user text.
        console.info('[ERP2 latency]', {
          phase: 'transcription',
          client_ms: Math.round(performance.now() - transcribeStartedAt),
          server_ms: Number.isFinite(Number(data?.duration_ms))
            ? Number(data.duration_ms)
            : null,
          audio_bytes: blob.size,
          ok: res.ok,
        });
        if (!res.ok) throw new Error(data?.error || `HTTP ${res.status}`);
        const transcript = String(data?.transcript || '').trim();
        if (!transcript) {
          setFlashMsg(t.noAudio);
        } else {
          handleVoiceTranscript(transcript);
        }
      } catch (err: any) {
        console.error('[ChatBubble] transcribe error:', err);
        setErrorMsg(t.errorTranscribe);
      } finally {
        setRecState('idle');
      }
    },
    [session, handleVoiceTranscript]
  );

  const startRecording = useCallback(async () => {
    if (!session) return;
    const t = L[session.language];
    setErrorMsg(null);

    // Pick a supported MIME
    let mimeType = 'audio/webm;codecs=opus';
    if (!('MediaRecorder' in window)) {
      setErrorMsg(t.errorMic);
      return;
    }
    if (!MediaRecorder.isTypeSupported(mimeType)) {
      mimeType = 'audio/webm';
      if (!MediaRecorder.isTypeSupported(mimeType)) {
        mimeType = 'audio/mp4';
        if (!MediaRecorder.isTypeSupported(mimeType)) {
          mimeType = ''; // let browser pick default
        }
      }
    }

    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        audio: {
          echoCancellation: false,
          noiseSuppression: false,
          autoGainControl: true,
        },
      });
      mediaStreamRef.current = stream;

      const recorder = new MediaRecorder(
        stream,
        mimeType ? { mimeType, audioBitsPerSecond: 128000 } : { audioBitsPerSecond: 128000 }
      );
      mediaRecorderRef.current = recorder;
      audioChunksRef.current = [];

      recorder.ondataavailable = e => {
        if (e.data && e.data.size > 0) audioChunksRef.current.push(e.data);
      };
      recorder.onstop = () => {
        const chunks = audioChunksRef.current;
        const total = chunks.reduce((s, c) => s + c.size, 0);
        audioChunksRef.current = [];
        mediaRecorderRef.current = null;
        if (total < 500) {
          // Too short — likely accidental tap
          setRecState('idle');
          setFlashMsg(L[session.language].noAudio);
          return;
        }
        const blob = new Blob(chunks, {
          type: recorder.mimeType || 'audio/webm',
        });
        void transcribeAudio(blob);
      };

      // VAD setup
      const audioContext = new (window.AudioContext ||
        (window as any).webkitAudioContext)();
      audioContextRef.current = audioContext;
      const analyser = audioContext.createAnalyser();
      analyser.fftSize = 512;
      analyser.smoothingTimeConstant = 0.7;
      const source = audioContext.createMediaStreamSource(stream);
      source.connect(analyser);
      analyserRef.current = analyser;

      recorder.start(100);
      recordingStartRef.current = Date.now();
      silenceStartRef.current = 0;
      setRecState('recording');

      // VAD loop with speech-onset detection
      const dataArray = new Uint8Array(analyser.frequencyBinCount);
      let speechDetected = false;
      let consecutiveSpeechFrames = 0;
      let speechStartTime = 0;

      const tick = () => {
        if (!analyserRef.current || !mediaRecorderRef.current) return;
        analyserRef.current.getByteFrequencyData(dataArray);
        let sum = 0;
        for (let i = 0; i < dataArray.length; i++) sum += dataArray[i];
        const avg = sum / dataArray.length;
        setAudioLevel(Math.min(1, avg / 80));

        const now = Date.now();
        const elapsed = now - recordingStartRef.current;

        if (elapsed > MAX_RECORDING_MS) {
          stopRecordingInternal(true);
          return;
        }

        // ─── Phase 1: Speech-onset detection ───
        // Wait for user to actually start speaking before arming silence detection.
        // This rejects "press mic but don't speak" + background noise.
        if (!speechDetected) {
          if (avg >= SPEECH_ONSET_THRESHOLD) {
            consecutiveSpeechFrames++;
            if (consecutiveSpeechFrames >= NOISE_FLOOR_FRAMES) {
              speechDetected = true;
              speechStartTime = now;
            }
          } else {
            consecutiveSpeechFrames = 0;
          }

          // Onset window expired without speech → discard (no transcription)
          if (elapsed > SPEECH_ONSET_WINDOW_MS) {
            stopRecordingInternal(false); // false = don't send to Gemini
            setRecState('idle');
            setFlashMsg(L[session.language].noAudio);
            return;
          }
        }
        // ─── Phase 2: Silence-end detection (only after speech started) ───
        else {
          const speechElapsed = now - speechStartTime;
          if (speechElapsed > MIN_RECORDING_MS) {
            if (avg < SILENCE_THRESHOLD) {
              if (silenceStartRef.current === 0) silenceStartRef.current = now;
              else if (now - silenceStartRef.current > SILENCE_DURATION_MS) {
                stopRecordingInternal(true);
                return;
              }
            } else {
              silenceStartRef.current = 0;
            }
          }
        }

        vadFrameRef.current = requestAnimationFrame(tick);
      };
      vadFrameRef.current = requestAnimationFrame(tick);
    } catch (err) {
      console.error('[ChatBubble] mic error:', err);
      setErrorMsg(L[session.language].errorMic);
      stopRecordingInternal(false);
      setRecState('idle');
    }
  }, [session, transcribeAudio, stopRecordingInternal]);

  const toggleRecording = useCallback(() => {
    if (recState === 'recording') {
      stopRecordingInternal(true);
    } else if (recState === 'idle') {
      void startRecording();
    }
    // ignore clicks while transcribing
  }, [recState, startRecording, stopRecordingInternal]);

  // ───────────────── UI handlers ─────────────────
  // FAB tap toggles the mode picker (Chat / Voice); picking a mode opens
  // its UI — chat panel for Chat, compact orb for Voice.
  // ── Tap / drag / long-press — one interaction contract ─────────────
  // TAP (short, moved < 8px) → toggle the Chat/Voice mode picker, ALWAYS,
  // on every viewport. Tap NEVER opens voice directly.
  // DRAG (moved ≥ 8px) → move the bubble only; no picker, no voice.
  // LONG-PRESS → nothing special: the browser context menu is blocked
  // (see handleBubbleContextMenu) and a hold-release without movement
  // is just a tap. The picker is opened from pointerup, never from a
  // long-press timer or the contextmenu event.
  const TAP_MOVE_PX = 8;
  const GHOST_CLICK_MS = 250;
  const handleFabTap = () => {
    setPickerOpen((v) => {
      if (!v) pickerOpenedAtRef.current = Date.now();
      return !v;
    });
  };
  // True while the ghost click from the tap that just opened the picker
  // can still arrive: on touch browsers the synthetic click is
  // hit-tested AFTER the picker/backdrop mount, so it can land on the
  // backdrop (picker would close instantly) or on the Voice card (voice
  // would open on a single tap). A long-press suppresses that click,
  // which is why holding the bubble "worked" while a quick tap did not.
  const isPickerGhostClick = () =>
    Date.now() - pickerOpenedAtRef.current < GHOST_CLICK_MS;
  // Swallow the synthetic click that follows pointerup on the FAB: the
  // tap is fully handled by pointer events, and this click must never
  // leak through to the backdrop or a picker card underneath.
  const handleFabClick = (e: React.MouseEvent) => {
    e.preventDefault();
    e.stopPropagation();
  };
  // Long-press must never summon the browser's own context menu
  // (Android Chrome's Back/Forward/Reload/... sheet). Applied to every
  // bubble surface (FAB, picker, panel, orb, full HUD).
  const handleBubbleContextMenu = (e: React.MouseEvent) => {
    e.preventDefault();
  };
  const handlePickChat = () => {
    setPickerOpen(false);
    setMode('chat');
    if (session) setSession(setBubbleOpen(session, true));
  };
  const handlePickVoice = () => {
    setPickerOpen(false);
    setMode('orb');
    if (session) setSession(setBubbleOpen(session, true));
  };
  // Chat header "Live" button: opens the PR #52 full-screen voice HUD.
  // (The `+` button that used to sit here was New Chat — clearSession() —
  // which visibly did nothing on a short/empty session, so users read it
  // as dead. The spot is now Live; new-chat has no other entry point.)
  const handleLive = () => {
    stopRecordingInternal(false);
    setRecState('idle');
    setPickerOpen(false);
    setMode('voice');
    if (session) setSession(setBubbleOpen(session, true));
  };
  // Voice circle exit: back to FAB (mode cleared; picker stays closed).
  const handleVoiceExit = () => {
    setMode(null);
    if (session) setSession(setBubbleOpen(session, false));
  };
  // Voice → Chat (e.g. to tap-confirm a pending action): panel opens.
  const handleVoiceToChat = () => setMode('chat');
  // Header mode indicator: close the panel and offer the picker again.
  const handleSwitchMode = () => {
    handleClose();
    setPickerOpen(true);
  };
  const handleClose = () => {
    if (!session) return;
    stopRecordingInternal(false);
    setRecState('idle');
    setPickerOpen(false);
    setSession(setBubbleOpen(session, false));
  };
  const handleSubmit = (e?: React.FormEvent) => {
    e?.preventDefault();
    if (pendingConfirm) {
      if (YES_WORDS.test(inputText)) {
        setInputText('');
        executeConfirm(pendingConfirm.messageId, pendingConfirm.payload);
        return;
      }
      if (NO_WORDS.test(inputText)) {
        setInputText('');
        cancelConfirm(pendingConfirm.messageId);
        return;
      }
    }
    sendMessage(inputText);
  };
  const handleKeyDown = (e: React.KeyboardEvent<HTMLTextAreaElement>) => {
    if (e.key === 'Enter' && !e.shiftKey) {
      e.preventDefault();
      handleSubmit();
    }
  };

  // Drag handlers — ref-driven (see pointerActiveRef/draggingRef):
  // pointermove can arrive before the post-pointerdown re-render, so a
  // state-gated handler silently drops the first moves and dragging
  // feels like it works only sometimes. Returns 'none' (no active
  // pointer — e.g. a stray pointerup after a cancel), 'tap' (ended
  // without moving) or 'drag' (moved and persisted).
  const handleDragStart = (e: React.PointerEvent) => {
    if (!e.isPrimary) return;
    if (e.pointerType === 'mouse' && e.button !== 0) return;
    if (pointerActiveRef.current) return;
    pointerActiveRef.current = true;
    draggingRef.current = false;
    dragStartRef.current = {
      x: e.clientX,
      y: e.clientY,
      posX: positionRef.current.x,
      posY: positionRef.current.y,
    };
    // Capture on the element the handler is attached to (the button /
    // orb wrapper), not e.target — the target may be an inner SVG, and
    // capturing there retargets the stream to the icon.
    try {
      (e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
    } catch {}
  };
  const handleDragMove = (e: React.PointerEvent) => {
    if (!pointerActiveRef.current) return;
    const dx = e.clientX - dragStartRef.current.x;
    const dy = e.clientY - dragStartRef.current.y;
    if (
      !draggingRef.current &&
      Math.hypot(dx, dy) > TAP_MOVE_PX
    ) {
      draggingRef.current = true;
      setIsDragging(true);
    }
    if (!draggingRef.current) return;
    const nx = dragStartRef.current.posX + dx;
    const ny = dragStartRef.current.posY + dy;
    // Sidebar-aware clamp: the bubble can never be dragged over the
    // desktop sidebar column (or off the viewport).
    const p = clampBubblePos(nx, ny);
    positionRef.current = p;
    setPosition(p);
  };
  const handleDragEnd = (
    e: React.PointerEvent,
  ): 'none' | 'tap' | 'drag' => {
    if (!pointerActiveRef.current) return 'none';
    pointerActiveRef.current = false;
    try {
      (e.currentTarget as HTMLElement).releasePointerCapture(e.pointerId);
    } catch {}
    const wasDrag = draggingRef.current;
    draggingRef.current = false;
    setIsDragging(false);
    if (!wasDrag) return 'tap';
    // A real drag (not a tap) must not toggle the orb mic via the
    // click that follows pointerup: set the suppress flag and clear
    // it after the click has passed (100ms — a 0ms timer can fire
    // before the click on some browsers).
    suppressTapRef.current = true;
    setTimeout(() => {
      suppressTapRef.current = false;
    }, 100);
    // Persist the resting position (clamped) so it survives reloads
    // and page changes.
    try {
      localStorage.setItem(BUBBLE_POS_KEY, JSON.stringify(positionRef.current));
    } catch {}
    return 'drag';
  };
  // Pointer cancelled (browser took over: long-press context menu,
  // system gesture, scroll takeover) or capture lost: reset the drag
  // state WITHOUT toggling anything or persisting. Without this, a
  // cancelled pointer left isDragging stuck true and later drags/taps
  // behaved erratically — another "sometimes works" source.
  const handleDragCancel = (e: React.PointerEvent) => {
    pointerActiveRef.current = false;
    draggingRef.current = false;
    setIsDragging(false);
    try {
      (e.currentTarget as HTMLElement).releasePointerCapture(e.pointerId);
    } catch {}
  };

  // ───────────────── render ─────────────────
  if (!mounted || !session) return null;
  if (isLocked) return null;
  const t = L[session.language];
  const hasMessages = session.messages.length > 0;
  // Mascot mood: while an assistant reply is still empty (the user gave
  // it a task and the stream hasn't started), the robot shows its
  // "working" face (happy closed eyes); otherwise it idles and blinks.
  const isWorking = session.messages.some(
    (m) => m.role === 'assistant' && !m.content.trim(),
  );

  // Mode-picker anchor: the picker's BOTTOM edge sits a small gap above
  // the FAB (bottom-anchored), so it can never creep over the bubble no
  // matter how tall the picker actually renders — long labels wrap and
  // make it taller than the assumed height, and the old top-anchored
  // math let the bottom edge slide over the FAB, so the robot could not
  // be tapped again to dismiss the menu. The FAB stays fully visible
  // and tappable to close the picker. If the bubble sits near the top
  // (no room above), the picker goes BELOW the FAB with the same gap,
  // and it is never clamped back up over the FAB.
  const pickerW = 248;
  const pickerH = 190; // conservative: actual ~158-192 with wrapped labels
  const pickerGap = 10;
  const pickerX = Math.max(
    12,
    Math.min(position.x - 94, window.innerWidth - pickerW - 12),
  );
  const pickerBelow = position.y - pickerGap < pickerH + 12;
  // Below the FAB: same 10px gap. Deliberately NOT clamped upward —
  // clamping the picker up to fit a short viewport is what let it
  // slide over the FAB. If the viewport is too short the picker's
  // bottom may run past the edge instead, but the FAB stays clear.
  const pickerTop = pickerBelow
    ? position.y + 60 + pickerGap
    : undefined;
  const pickerBottom = pickerBelow
    ? undefined
    : window.innerHeight - position.y + pickerGap;

  // Voice-orb anchor: the orb sits exactly where the FAB was, so the
  // bubble never jumps when switching to Voice mode. Anchored by
  // right/bottom (like the old corner pinning) so its reply pop-up
  // grows leftward/upward and stays inside the viewport.
  const orbAnchor = {
    right: Math.max(12, window.innerWidth - position.x - 60),
    bottom: Math.max(12, window.innerHeight - position.y - 60),
  };

  // Bubble layer z-index: below the mobile sidebar drawer (z-230) and
  // its backdrop (z-229) while the drawer is open, so the bubble never
  // sits on top of the sidebar menu. It stays mounted (voice keeps
  // running) and reappears when the drawer closes.
  const bubbleZ = drawerOpen ? 100 : 9999;

  if (!session.isOpen) {
    return (
      <>
      <button
        onPointerDown={handleDragStart}
        onPointerMove={handleDragMove}
        onPointerUp={(e) => {
          if (handleDragEnd(e) === 'tap') handleFabTap();
        }}
        onPointerCancel={handleDragCancel}
        onLostPointerCapture={handleDragCancel}
        onClick={handleFabClick}
        onContextMenu={handleBubbleContextMenu}
        className={
          'erp2-chatbubble-launcher' +
          (pathname === '/voice-pos'
            ? ' erp2-chatbubble-launcher--voice-pos'
            : '')
        }
        style={{
          position: 'fixed',
          left: position.x,
          top: position.y,
          zIndex: bubbleZ,
          width: 60,
          height: 60,
          borderRadius: '50%',
          border: 'none',
          cursor: isDragging ? 'grabbing' : 'grab',
          background: 'var(--color-primary)',
          boxShadow:
            '0 10px 30px rgba(15, 23, 42, 0.25), 0 4px 8px rgba(0,0,0,0.1)',
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'center',
          touchAction: 'none',
          userSelect: 'none',
          WebkitTouchCallout: 'none',
          animation: hasMessages ? 'cbPulse 2.5s infinite' : 'none',
        }}
        aria-label={t.title}
      >
        <RobotIcon mood={isWorking ? 'working' : 'idle'} />
        {hasMessages && (
          <span
            style={{
              position: 'absolute',
              top: 4,
              right: 4,
              width: 14,
              height: 14,
              borderRadius: '50%',
              background: '#10b981',
              border: '2px solid white',
              boxShadow: '0 0 0 2px rgba(16, 185, 129, 0.3)',
            }}
          />
        )}
      </button>
        {/* Mode picker pop-up: Chat / Voice stacked above the FAB. Outside
            tap or Escape closes it; picking a mode opens its UI. */}
        {pickerOpen && (
          <>
            <div
              aria-hidden="true"
              onClick={(e) => {
                // Ghost click from the tap that opened the picker: the
                // tap's own click must not close the picker it just
                // opened (see isPickerGhostClick).
                if (isPickerGhostClick()) {
                  e.preventDefault();
                  e.stopPropagation();
                  return;
                }
                setPickerOpen(false);
              }}
              style={{
                position: 'fixed',
                inset: 0,
                zIndex: drawerOpen ? 99 : 9998,
                background: 'transparent',
              }}
            />
            <div
              role="menu"
              aria-label={MODE_HEADING[session.language]}
              className="erp2-chatbubble-picker"
              onContextMenu={handleBubbleContextMenu}
              style={{
                position: 'fixed',
                left: pickerX,
                ...(pickerBelow ? { top: pickerTop } : { bottom: pickerBottom }),
                zIndex: bubbleZ,
                width: 248,
                background: 'var(--color-card)',
                border: '1px solid var(--color-border)',
                borderRadius: 16,
                boxShadow:
                  '0 16px 40px rgba(0,0,0,0.20), 0 4px 12px rgba(0,0,0,0.08)',
                padding: 8,
              }}
            >
              <div
                style={{
                  padding: '6px 10px 8px',
                  fontSize: 13,
                  fontWeight: 600,
                  color: 'var(--color-text-muted)',
                }}
              >
                {MODE_HEADING[session.language]}
              </div>
              {MODE_CARDS.map((card) => (
                <button
                  key={card.mode}
                  role="menuitem"
                  onClick={(e) => {
                    // Same ghost-click guard as the backdrop: the tap
                    // that opened the picker must not also pick a mode.
                    if (isPickerGhostClick()) {
                      e.preventDefault();
                      e.stopPropagation();
                      return;
                    }
                    card.mode === 'chat'
                      ? handlePickChat()
                      : handlePickVoice();
                  }}
                  style={{
                    display: 'flex',
                    alignItems: 'center',
                    gap: 12,
                    width: '100%',
                    padding: '10px 12px',
                    borderRadius: 12,
                    border: 'none',
                    cursor: 'pointer',
                    background: 'transparent',
                    textAlign: 'left',
                  }}
                  onMouseEnter={(e) => {
                    (e.currentTarget as HTMLElement).style.background =
                      'var(--color-surface-2, rgba(0,0,0,0.04))';
                  }}
                  onMouseLeave={(e) => {
                    (e.currentTarget as HTMLElement).style.background =
                      'transparent';
                  }}
                >
                  <span
                    style={{
                      width: 36,
                      height: 36,
                      borderRadius: 10,
                      background:
                        'color-mix(in srgb, var(--color-primary) 12%, transparent)',
                      display: 'flex',
                      alignItems: 'center',
                      justifyContent: 'center',
                      flexShrink: 0,
                    }}
                  >
                    <card.icon
                      width={18}
                      height={18}
                      style={{ color: 'var(--color-primary)' }}
                      aria-hidden="true"
                    />
                  </span>
                  <span style={{ minWidth: 0 }}>
                    <span
                      style={{
                        display: 'block',
                        fontSize: 14,
                        fontWeight: 600,
                        color: 'var(--color-text)',
                      }}
                    >
                      {card.title[session.language]}
                    </span>
                    <span
                      style={{
                        display: 'block',
                        fontSize: 12,
                        lineHeight: 1.4,
                        color: 'var(--color-text-muted)',
                      }}
                    >
                      {card.desc[session.language]}
                    </span>
                  </span>
                </button>
              ))}
            </div>
          </>
        )}
      </>
    );
  }

  // Voice mode (orb): compact 60px circle at the FAB's current spot —
  // the app stays fully visible and usable underneath. Same voice
  // pipeline as the full HUD (VoiceModeChat variant="orb"). The orb is
  // draggable with the same handlers as the FAB (tap still toggles the
  // mic; a drag never does). Rendered by the global ChatBubbleGate,
  // so it survives page changes.
  if (mode === 'orb') {
    return (
      <VoiceModeChat
        variant="orb"
        liftAboveVoicePosBar={pathname === '/voice-pos'}
        orbAnchor={orbAnchor}
        layerZIndex={bubbleZ}
        onOrbDragStart={handleDragStart}
        onOrbDragMove={handleDragMove}
        onOrbDragEnd={handleDragEnd}
        onOrbDragCancel={handleDragCancel}
        orbSuppressTapRef={suppressTapRef}
        onExit={handleVoiceExit}
        onSwitchToChat={handleVoiceToChat}
        lang={session.language}
        session={session}
        sendMessage={sendMessage}
        isSending={isSending}
        errorMsg={errorMsg}
        pendingConfirm={pendingConfirm}
        executeConfirm={executeConfirm}
        cancelConfirm={cancelConfirm}
      />
    );
  }

  // Voice mode (full): PR #52 circular live-voice HUD (full-screen scrim).
  // Reached only from the chat header "Live" button now.
  if (mode === 'voice') {
    return (
      <VoiceModeChat
        onExit={handleVoiceExit}
        onSwitchToChat={handleVoiceToChat}
        lang={session.language}
        session={session}
        sendMessage={sendMessage}
        isSending={isSending}
        errorMsg={errorMsg}
        pendingConfirm={pendingConfirm}
        executeConfirm={executeConfirm}
        cancelConfirm={cancelConfirm}
      />
    );
  }

  return (
    <div
      className="erp2-chatbubble-panel"
      onContextMenu={handleBubbleContextMenu}
      style={{
        position: 'fixed',
        right: 20,
        bottom: 20,
        zIndex: bubbleZ,
        width: 'min(420px, calc(100vw - 24px))',
        height: 'min(640px, calc(100dvh - 40px))',
        background: 'var(--color-card, rgba(255,255,255,0.98))',
        backdropFilter: 'blur(20px)',
        WebkitBackdropFilter: 'blur(20px)',
        borderRadius: 20,
        boxShadow:
          '0 25px 60px rgba(0,0,0,0.25), 0 10px 20px rgba(0,0,0,0.08)',
        display: 'flex',
        flexDirection: 'column',
        overflow: 'hidden',
        border: '1px solid var(--color-border, rgba(0,0,0,0.06))',
        animation: 'cbSlideUp 200ms ease-out',
      }}
    >
      {/* Header */}
      <div
        style={{
          padding: '14px 18px',
          background: 'var(--color-primary)',
          color: 'white',
          display: 'flex',
          alignItems: 'center',
          gap: 12,
          position: 'relative',
        }}
      >
        <div className="w-9 h-9 rounded-full bg-[rgba(255,255,255,0.18)] backdrop-blur-[10px] flex items-center justify-center"

        >
          <RobotIcon small mood={isWorking ? 'working' : 'idle'} />
        </div>
        <div className="flex-1 min-w-0">
          <div className="text-[15px] font-semibold tracking-[0.2px]">
            {t.title}
          </div>
          <div className="text-xs opacity-80 mt-px">
            Stillastock ERP
          </div>
        </div>
        <ModeIndicatorButton mode={mode} onReset={handleSwitchMode} />
        <button
          onClick={handleLive}
          title={t.live}
          aria-label={t.live}
          className="flex items-center gap-1.5 h-10 px-3 rounded-full border-0 cursor-pointer text-white text-[13px] font-semibold transition-colors duration-micro bg-[rgba(255,255,255,0.18)] hover:bg-[rgba(255,255,255,0.28)]"
        >
          <span
            aria-hidden="true"
            className="w-2 h-2 rounded-full bg-[#ff6b6b] shrink-0"
            style={{ boxShadow: '0 0 0 3px rgba(255,107,107,0.25)' }}
          />
          {t.live}
        </button>
        <IconButton onClick={handleClose} title={t.close}>
          <CloseIcon />
        </IconButton>
      </div>

      {/* Messages */}
      <div
        ref={scrollRef}
        style={{
          flex: 1,
          overflowY: 'auto',
          padding: '14px 14px 10px',
          display: 'flex',
          flexDirection: 'column',
          gap: 10,
          background:
            'linear-gradient(180deg, var(--color-bg, #fafbfc) 0%, var(--color-bg, #f5f6f9) 100%)',
        }}
      >
        {!hasMessages && (
          <div className="text-center text-ink opacity-85 py-8 px-4 text-sm leading-[1.6]"

          >
            {t.empty}
          </div>
        )}
        {session.messages.map(m => (
          <MessageBubble
            key={m.id}
            msg={m}
            thinkingLabel={t.thinking}
            confirmStatus={confirmStatus[m.id] || 'pending'}
            onConfirm={p => executeConfirm(m.id, p)}
            onCancel={() => cancelConfirm(m.id)}
            labels={t}
          />
        ))}
      </div>

      {/* Status banner */}
      {(recState !== 'idle' || errorMsg || flashMsg) && (
        <div
          className={
            errorMsg
              ? 'bg-danger-bg text-danger'
              : recState === 'transcribing'
              ? 'bg-warning-bg text-warning'
              : flashMsg
              ? 'bg-success-bg text-success'
              : 'bg-info-bg text-info'
          }
          style={{
            padding: '8px 14px',
            fontSize: 12,
            fontWeight: 500,
            borderTop: '1px solid var(--color-border, #e5e7eb)',
            display: 'flex',
            alignItems: 'center',
            gap: 8,
          }}
        >
          {recState === 'recording' && (
            <>
              <WaveBars level={audioLevel} />
              <span>{t.listening}</span>
            </>
          )}
          {recState === 'transcribing' && (
            <>
              <Spinner />
              <span>{t.processing}</span>
            </>
          )}
          {errorMsg && <span>{errorMsg}</span>}
          {flashMsg && recState === 'idle' && !errorMsg && (
            <span>{flashMsg}</span>
          )}
        </div>
      )}

      {/* Input */}
      <form className="p-3 pb-[max(12px,env(safe-area-inset-bottom))] border-t border-line bg-surface-1 flex gap-2 items-end"
        onSubmit={handleSubmit}

      >
        <textarea className="flex-1 resize-none border-[1.5px] border-line rounded-[14px] py-2.5 px-3.5 text-sm leading-normal bg-canvas text-ink max-h-25 font-inherit outline-none transition-colors duration-micro"
          ref={inputRef}
          value={inputText}
          onChange={e => setInputText(e.target.value)}
          onKeyDown={handleKeyDown}
          placeholder={t.placeholder}
          rows={1}
          disabled={isSending}

          onFocus={e => (e.currentTarget.style.borderColor = 'var(--color-primary)')}
          onBlur={e =>
            (e.currentTarget.style.borderColor =
              'var(--color-border, #e5e7eb)')
          }
        />
        <button
          type="button"
          onClick={toggleRecording}
          disabled={isSending}
          title={recState === 'recording' ? t.stopRec : t.mic}
          aria-label={recState === 'recording' ? t.stopRec : t.mic}
          style={{
            width: 44,
            height: 44,
            borderRadius: 14,
            border: 'none',
            cursor: 'pointer',
            background:
              recState === 'recording'
                ? 'var(--color-danger)'
                : recState === 'transcribing'
                ? 'var(--color-warning)'
                : 'var(--color-primary)',
            color: 'white',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            flexShrink: 0,
            boxShadow:
              recState === 'recording'
                ? '0 0 0 4px color-mix(in srgb, var(--color-danger) 20%, transparent)'
                : '0 4px 8px color-mix(in srgb, var(--color-primary) 25%, transparent)',
            transition: 'box-shadow 0.2s, background 0.2s',
            animation: recState === 'recording' ? 'cbMicPulse 1.2s infinite' : 'none',
          }}
        >
          {recState === 'recording' ? <StopIcon /> : <MicIcon />}
        </button>
        <button
          type="submit"
          disabled={!inputText.trim() || isSending}
          title={t.sendHint}
          aria-label={t.sendHint}
          style={{
            width: 44,
            height: 44,
            borderRadius: 14,
            border: 'none',
            cursor: inputText.trim() && !isSending ? 'pointer' : 'not-allowed',
            background:
              inputText.trim() && !isSending
                ? 'var(--color-primary)'
                : 'var(--color-border, #d1d5db)',
            color: 'white',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            flexShrink: 0,
            boxShadow:
              inputText.trim() && !isSending
                ? '0 4px 8px color-mix(in srgb, var(--color-primary) 25%, transparent)'
                : 'none',
            transition: 'background 0.2s',
          }}
        >
          <SendIcon />
        </button>
      </form>
    </div>
  );
}

// =============================================================================
// Sub-components
// =============================================================================
function MessageBubble({
  msg,
  thinkingLabel,
  confirmStatus,
  onConfirm,
  onCancel,
  labels,
}: {
  msg: ChatMessage;
  thinkingLabel: string;
  confirmStatus: 'pending' | 'executing' | 'done' | 'cancelled';
  onConfirm: (payload: ParsedConfirm) => void;
  onCancel: () => void;
  labels: Labels;
}) {
  const isUser = msg.role === 'user';
  const isEmpty = !msg.content.trim();
  const { display, payload } = isUser
    ? { display: msg.content, payload: null }
    : (() => {
        // Strip NAV tag first, then parse CONFIRM (keeps CONFIRM card behavior intact)
        const navStripped = parseNavBlock(msg.content).display;
        return parseConfirmBlock(navStripped);
      })();

  return (
    <div
      style={{
        alignSelf: isUser ? 'flex-end' : 'flex-start',
        maxWidth: '88%',
        padding: payload ? '12px 14px' : '10px 14px',
        borderRadius: 16,
        background: isUser
          ? 'var(--color-primary)'
          : 'var(--color-card, #ffffff)',
        color: isUser ? 'white' : 'var(--color-text, #111827)',
        fontSize: 14,
        lineHeight: 1.55,
        whiteSpace: 'pre-wrap',
        wordBreak: 'break-word',
        boxShadow: isUser
          ? '0 4px 10px rgba(37, 99, 235, 0.25)'
          : '0 1px 3px rgba(0,0,0,0.06), 0 1px 2px rgba(0,0,0,0.04)',
        border: isUser ? 'none' : '1px solid var(--color-border, #e5e7eb)',
        animation: 'cbMsgIn 0.2s ease-out',
      }}
    >
      {isEmpty ? (
        <span className="opacity-60 italic">
          <TypingDots /> {thinkingLabel}
        </span>
      ) : (
        <>
          {display}
          {!isUser && !payload && (
            <div className="mt-1.5 ml--1">
              <SpeakButton text={display} messageId={msg.id} />
            </div>
          )}
          {payload && (
            <div className="mt-3 pt-2.5 border-t border-[rgba(0,0,0,0.06)] flex gap-2 items-center"

            >
              {confirmStatus === 'pending' && (
                <>
                  <button
                    onClick={() => onConfirm(payload)}
                    style={confirmBtnStyle(true)}
                  >
                    {labels.confirm}
                  </button>
                  <button onClick={onCancel} style={confirmBtnStyle(false)}>
                    {labels.cancel}
                  </button>
                </>
              )}
              {confirmStatus === 'executing' && (
                <span className="text-[13px] text-[#6b7280]">
                  <Spinner small /> {labels.executing}
                </span>
              )}
              {confirmStatus === 'done' && (
                <span className="text-[13px] text-[#10b981] font-semibold">
                  {labels.executed}
                </span>
              )}
              {confirmStatus === 'cancelled' && (
                <span className="text-[13px] opacity-60">
                  {labels.cancelled}
                </span>
              )}
            </div>
          )}
        </>
      )}
    </div>
  );
}

function confirmBtnStyle(primary: boolean): CSSProperties {
  return {
    padding: '7px 14px',
    borderRadius: 10,
    border: 'none',
    cursor: 'pointer',
    fontSize: 13,
    fontWeight: 600,
    background: primary
      ? 'linear-gradient(135deg, #10b981, #059669)'
      : 'var(--color-bg, #f3f4f6)',
    color: primary ? 'white' : 'var(--color-text, #374151)',
    boxShadow: primary ? '0 2px 6px rgba(16,185,129,0.3)' : 'none',
    transition: 'transform 0.1s, box-shadow 0.1s',
  };
}

function IconButton({
  children,
  onClick,
  title,
}: {
  children: React.ReactNode;
  onClick: () => void;
  title: string;
}) {
  return (
    <button className="bg-[rgba(255,255,255,0.18)] border-0 rounded-lg w-10 h-10 min-w-10 min-h-10 cursor-pointer text-white flex items-center justify-center transition-colors duration-micro"
      onClick={onClick}
      title={title}
      aria-label={title}

      onMouseEnter={e =>
        (e.currentTarget.style.background = 'rgba(255,255,255,0.28)')
      }
      onMouseLeave={e =>
        (e.currentTarget.style.background = 'rgba(255,255,255,0.18)')
      }
    >
      {children}
    </button>
  );
}

function WaveBars({ level }: { level: number }) {
  // 5 bars with staggered amplitude based on level
  const bars = [0.6, 0.9, 1.0, 0.85, 0.65];
  return (
    <div className="inline-flex gap-[3px] items-center h-4"

    >
      {bars.map((mult, i) => {
        const h = Math.max(4, Math.min(16, level * mult * 16 + 3));
        return (
          <span
            key={i}
            style={{
              display: 'inline-block',
              width: 3,
              height: h,
              background: 'currentColor',
              borderRadius: 2,
              transition: 'height 0.06s linear',
            }}
          />
        );
      })}
    </div>
  );
}

function Spinner({ small }: { small?: boolean } = {}) {
  const size = small ? 12 : 14;
  return (
    <span
      style={{
        display: 'inline-block',
        width: size,
        height: size,
        border: '2px solid currentColor',
        borderTopColor: 'transparent',
        borderRadius: '50%',
        animation: 'cbSpin 0.7s linear infinite',
        verticalAlign: 'middle',
      }}
    />
  );
}

function TypingDots() {
  return (
    <span className="inline-flex gap-[3px]">
      <Dot delay={0} />
      <Dot delay={0.15} />
      <Dot delay={0.3} />
    </span>
  );
}

function Dot({ delay }: { delay: number }) {
  return (
    <span
      style={{
        display: 'inline-block',
        width: 6,
        height: 6,
        borderRadius: '50%',
        background: 'currentColor',
        animation: `cbDot 1s ${delay}s infinite`,
      }}
    />
  );
}

// ───────────────── Inline SVG icons ─────────────────
// RobotIcon — AI Assistant mascot (FAB + chat header).
// Cute head-only robot, drawn to match the reference picture: white
// squircle head, big black visor display, glowing ring eyes with a
// highlight dot, soft pink blush, small thin smile, side nubs, tiny
// feet. The icon fills the FAB (56px in the 60px button, tight
// viewBox cropped to the drawing) so the robot reads big and the blue
// shows only as a thin rim; the header avatar gets the 30px size.
// Moods: idle blinks (eyes squash shut every ~4.5s via cbBlink);
// working (an assistant reply is still empty — the user just gave it
// a task) swaps the rings for happy closed eyes and a wider smile.
// Every part is a solid fill, so the silhouette stays fully opaque
// on the primary FAB (see PR #56: the old outline-only icon was
// literally see-through). The small variant drops the glass highlight
// and blush — at 30px they muddy the face.
function RobotIcon({
  small = false,
  mood = 'idle',
}: {
  small?: boolean;
  mood?: 'idle' | 'working';
}) {
  const size = small ? 30 : 56;
  const working = mood === 'working';
  const blink = {
    transformBox: 'fill-box',
    transformOrigin: 'center',
    animation: 'cbBlink 4.5s ease-in-out infinite',
  } as const;
  return (
    <svg
      width={size}
      height={size}
      viewBox="1.6 2.9 20.8 18.3"
      aria-hidden="true"
    >
      {/* side nubs */}
      <rect x="2.1" y="8.4" width="1.6" height="3.8" rx="0.8" fill="white" />
      <rect x="20.3" y="8.4" width="1.6" height="3.8" rx="0.8" fill="white" />
      {/* head */}
      <rect x="3.6" y="3.4" width="16.8" height="15.2" rx="5.5" fill="white" />
      {/* visor (big black display) */}
      <rect x="5.2" y="5.4" width="13.6" height="11" rx="4.5" fill="#14181f" />
      {/* glass highlight */}
      {!small && (
        <ellipse
          cx="8.4"
          cy="7.4"
          rx="2.4"
          ry="1"
          fill="white"
          opacity={0.14}
          transform="rotate(-28 8.4 7.4)"
        />
      )}
      {working ? (
        <>
          {/* happy closed eyes */}
          <path
            d="M7.6 10.6Q9.3 8.4 11 10.6"
            fill="none"
            stroke="white"
            strokeWidth={1.6}
            strokeLinecap="round"
          />
          <path
            d="M13 10.6Q14.7 8.4 16.4 10.6"
            fill="none"
            stroke="white"
            strokeWidth={1.6}
            strokeLinecap="round"
          />
        </>
      ) : (
        <>
          {/* ring eyes (blink) */}
          <g style={blink}>
            <circle
              cx="9.3"
              cy="10.2"
              r="2.5"
              fill="none"
              stroke="#9be7ff"
              strokeWidth={1}
              opacity={0.35}
            />
            <circle
              cx="9.3"
              cy="10.2"
              r="2"
              fill="none"
              stroke="white"
              strokeWidth={1.5}
            />
            <circle cx="10.1" cy="9.4" r="0.55" fill="white" />
          </g>
          <g style={blink}>
            <circle
              cx="14.7"
              cy="10.2"
              r="2.5"
              fill="none"
              stroke="#9be7ff"
              strokeWidth={1}
              opacity={0.35}
            />
            <circle
              cx="14.7"
              cy="10.2"
              r="2"
              fill="none"
              stroke="white"
              strokeWidth={1.5}
            />
            <circle cx="15.5" cy="9.4" r="0.55" fill="white" />
          </g>
        </>
      )}
      {/* blush */}
      {!small && (
        <>
          <ellipse
            cx="8"
            cy="13.2"
            rx="1.25"
            ry="0.75"
            fill="#ffc7dd"
            opacity={working ? 0.65 : 0.5}
          />
          <ellipse
            cx="16"
            cy="13.2"
            rx="1.25"
            ry="0.75"
            fill="#ffc7dd"
            opacity={working ? 0.65 : 0.5}
          />
        </>
      )}
      {/* smile (small, thin, white — a thick arc read as a monkey face) */}
      <path
        d={working ? 'M10.7 13.5Q12 14.8 13.3 13.5' : 'M10.9 13.6Q12 14.6 13.1 13.6'}
        fill="none"
        stroke="white"
        strokeWidth={0.9}
        strokeLinecap="round"
      />
      {/* feet */}
      <rect x="8.2" y="18.4" width="2.6" height="1.9" rx="0.95" fill="white" />
      <rect x="13.2" y="18.4" width="2.6" height="1.9" rx="0.95" fill="white" />
    </svg>
  );
}
function MicIcon() {
  return (
    <svg
      width={20}
      height={20}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={2.2}
      strokeLinecap="round"
      strokeLinejoin="round"
    >
      <rect x="9" y="3" width="6" height="11" rx="3" />
      <path d="M5 11v1a7 7 0 0 0 14 0v-1" />
      <path d="M12 19v3M8 22h8" />
    </svg>
  );
}
function StopIcon() {
  return (
    <svg width={18} height={18} viewBox="0 0 24 24" fill="currentColor">
      <rect x="6" y="6" width="12" height="12" rx="2" />
    </svg>
  );
}
function SendIcon() {
  return (
    <svg
      width={20}
      height={20}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={2.2}
      strokeLinecap="round"
      strokeLinejoin="round"
    >
      <path d="M3 11l18-7-7 18-3-8-8-3z" />
    </svg>
  );
}
function CloseIcon() {
  return (
    <svg
      width={16}
      height={16}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={2.5}
      strokeLinecap="round"
    >
      <path d="M6 6l12 12M18 6L6 18" />
    </svg>
  );
}

// =============================================================================
// Inject keyframes (runs once)
// =============================================================================
if (
  typeof document !== 'undefined' &&
  !document.getElementById('chatbubble-v3-keyframes')
) {
  const style = document.createElement('style');
  style.id = 'chatbubble-v3-keyframes';
  style.textContent = `
    @keyframes cbDot {
      0%, 60%, 100% { opacity: 0.3; transform: translateY(0); }
      30% { opacity: 1; transform: translateY(-3px); }
    }
    @keyframes cbSpin {
      to { transform: rotate(360deg); }
    }
    @keyframes cbPulse {
      0%, 100% { transform: scale(1); box-shadow: 0 10px 30px rgba(15,23,42,0.25), 0 4px 8px rgba(0,0,0,0.1); }
      50% { transform: scale(1.05); box-shadow: 0 14px 40px rgba(15,23,42,0.3), 0 6px 12px rgba(0,0,0,0.12); }
    }
    @keyframes cbMicPulse {
      0%, 100% { box-shadow: 0 0 0 4px color-mix(in srgb, var(--color-danger) 20%, transparent); }
      50% { box-shadow: 0 0 0 8px color-mix(in srgb, var(--color-danger) 35%, transparent); }
    }
    @keyframes cbSlideUp {
      from { transform: translateY(20px); opacity: 0; }
      to   { transform: translateY(0);    opacity: 1; }
    }
    /* Mode-picker pop-up: same 200ms pop as the panel; voice circle rings
       pulse outward while listening (driven by CSS, not audio level). */
    @keyframes cbPickerIn {
      from { transform: translateY(8px) scale(0.96); opacity: 0; }
      to   { transform: translateY(0) scale(1); opacity: 1; }
    }
    @keyframes cbVoiceRing {
      from { transform: scale(1); opacity: 0.45; }
      to   { transform: scale(1.7); opacity: 0; }
    }
    @keyframes cbVoiceBar {
      0%, 100% { transform: scaleY(0.3); }
      50% { transform: scaleY(1); }
    }
    /* Mascot blink: the ring eyes squash shut for a beat every ~4.5s.
       transform-box: fill-box keeps the squash centred on each eye. */
    @keyframes cbBlink {
      0%, 90%, 100% { transform: scaleY(1); }
      93%, 96% { transform: scaleY(0.08); }
    }
    .erp2-chatbubble-picker { animation: cbPickerIn 200ms ease-out both; }
    .erp2-voicecircle { animation: cbPickerIn 200ms ease-out both; }
    /* Voice orb (voice-orb-live): same 200ms pop as the picker/panel.
       The pop-up replays it per reply (keyed by message id) so a new
       reply visibly replaces the old one. */
    .erp2-voiceorb { animation: cbPickerIn 200ms ease-out both; }
    .erp2-voiceorb-pop { animation: cbPickerIn 200ms ease-out both; }
    /* Mobile: compact bottom-sheet interaction.
       NOTE (bubble-tap-fix): the launcher must NOT be pinned with
       left/right/top/bottom !important here — that overrode the inline
       drag position, so on mobile the bubble visually never moved when
       dragged (while the picker/orb anchors used the changed state
       position), and touch-action: manipulation permitted the browser's
       long-press context menu. Position comes from JS state (clamped
       with 16px bottom clearance); /voice-pos lift is handled by the
       JS clamp (maxY = h-230). */
    @media (max-width: 640px) {
      .erp2-chatbubble-launcher {
        width: 56px !important;
        height: 56px !important;
        touch-action: none !important;
        -webkit-touch-callout: none !important;
      }
      .erp2-chatbubble-panel {
        left: 0 !important;
        right: 0 !important;
        bottom: 0 !important;
        width: 100vw !important;
        height: min(86dvh, 720px) !important;
        max-height: calc(100dvh - env(safe-area-inset-top)) !important;
        border-radius: 20px 20px 0 0 !important;
        border-left: 0 !important;
        border-right: 0 !important;
        border-bottom: 0 !important;
      }
      .erp2-chatbubble-panel form {
        padding-bottom: max(12px, env(safe-area-inset-bottom)) !important;
      }
    }

    @keyframes cbMsgIn {
      from { transform: translateY(6px); opacity: 0; }
      to   { transform: translateY(0);   opacity: 1; }
    }

    @media (prefers-reduced-motion: reduce) {
      .erp2-chatbubble-launcher, .erp2-chatbubble-panel, .erp2-chatbubble-panel *, .erp2-chatbubble-picker, .erp2-voicecircle, .erp2-voicecircle *, .erp2-voiceorb, .erp2-voiceorb * { animation: none !important; transition: none !important; }
    }
  `;
  document.head.appendChild(style);
}
