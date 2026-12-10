// /opt/erp1/src/components/ai/ModeSelector.tsx
// Sprint E2a — Mode selector overlay + Voice Mode placeholder + header indicator
// =============================================================================
// Renders as absolute-positioned overlay inside ChatBubble panel (below header).
// Header offset: 64px (matches purple gradient header padding + content height).
// =============================================================================
'use client';

import type { CSSProperties } from 'react';
import { MessageCircle, Mic } from 'lucide-react'
import type { LucideIcon } from 'lucide-react'
import type { ChatMode } from '@/hooks/useChatMode';

type Lang = 'my' | 'en' | 'th';

const HEADER_OFFSET = 64;

// =============================================================================
// ModeSelector — 2-card popup
// =============================================================================
interface ModeSelectorProps {
  onSelect: (mode: 'chat' | 'voice') => void;
  lang: Lang;
}

interface Card {
  mode: 'chat' | 'voice';
  icon: LucideIcon;
  accent: string;
  title: Record<Lang, string>;
  desc: Record<Lang, string>;
}

const CARDS: Card[] = [
  {
    mode: 'chat',
    icon: MessageCircle,
    accent: '#6366f1',
    title: { my: 'Chat Mode', en: 'Chat Mode', th: 'Chat Mode' },
    desc: {
      my: 'စာသားနဲ့ AI ကို ဆက်သွယ်ပါ။ Voice mic နဲ့ speak button နှစ်ခုလုံး ရ။',
      en: 'Text-based chat with AI. Voice mic + speak buttons available.',
      th: 'แชทกับ AI ด้วยข้อความ พร้อมไมค์เสียงและปุ่มพูด',
    },
  },
  {
    mode: 'voice',
    icon: Mic,
    accent: '#ec4899',
    title: { my: 'Voice Mode', en: 'Voice Mode', th: 'Voice Mode' },
    desc: {
      my: 'အသံနဲ့ ဆက်သွယ်ပါ။ စက်ဝိုင်းလေးအဖြစ် ပေါ်နေပြီး screen ကို ဆက်သုံးနိုင်ပါတယ်။',
      en: 'Talk by voice. Stays as a small orb so you can keep using the app.',
      th: 'สื่อสารด้วยเสียง อยู่ในรูปแบบวงกลมเล็กๆ ขณะใช้งานแอปต่อได้',
    },
  },
];

const HEADING: Record<Lang, string> = {
  my: 'Mode ရွေးပါ',
  en: 'Choose a mode',
  th: 'เลือกโหมด',
};

// Reused by the ChatBubble mode-picker pop-up (same titles/descs, one source).
export const MODE_HEADING = HEADING;
export const MODE_CARDS = CARDS;

export function ModeSelector({ onSelect, lang }: ModeSelectorProps) {
  return (
    <div style={overlayStyle}>
      <div className="text-[15px] font-semibold text-[#374151] mb-2 tracking-[0.2px]"

      >
        {HEADING[lang]}
      </div>
      {CARDS.map((card) => (
        <button
          key={card.mode}
          onClick={() => onSelect(card.mode)}
          className="mode-card w-full max-w-[340px] p-[14px_16px] bg-white rounded-[14px] flex items-center gap-3.5 cursor-pointer shadow-[0_2px_6px_rgba(0,0,0,0.05)] font-inherit"
          style={{ '--accent': card.accent, border: `2px solid ${card.accent}30` } as CSSProperties}
        >
          <card.icon className="w-8 h-8 shrink-0" style={{ color: card.accent }} aria-hidden="true" />
          <div className="flex-1 min-w-0 text-left">
            <div
              style={{
                fontSize: 15,
                fontWeight: 600,
                color: card.accent,
                marginBottom: 3,
              }}
            >
              {card.title[lang]}
            </div>
            <div className="text-xs leading-[1.45] text-[#6b7280]"

            >
              {card.desc[lang]}
            </div>
          </div>
        </button>
      ))}
    </div>
  );
}

// =============================================================================
// VoiceModePlaceholder — E2a stub, replaced in E2b
// =============================================================================
interface VoicePlaceholderProps {
  onExit: () => void;
  lang: Lang;
}

const PLACEHOLDER_TEXT: Record<
  Lang,
  { heading: string; body: string; back: string }
> = {
  my: {
    heading: 'Voice Mode',
    body: 'Sprint E2b မှာ ဆက်လုပ်ပါမယ်။ ဒီအခန်းက placeholder ဖြစ်ပါတယ်။',
    back: '← Mode ပြန်ရွေး',
  },
  en: {
    heading: 'Voice Mode',
    body: 'Under construction (Sprint E2b). This is a placeholder.',
    back: '← Back to mode select',
  },
  th: {
    heading: 'Voice Mode',
    body: 'กำลังพัฒนา (Sprint E2b) นี่คือตัวยึดพื้นที่',
    back: '← กลับไปเลือกโหมด',
  },
};

export function VoiceModePlaceholder({ onExit, lang }: VoicePlaceholderProps) {
  const t = PLACEHOLDER_TEXT[lang];
  return (
    <div style={overlayStyle}>
      <div className="text-[28px] font-bold text-[#ec4899]">
        <Mic className="inline w-7 h-7 mr-2 align-[-4px]" aria-hidden="true" />{t.heading}
      </div>
      <div className="text-[13px] text-[#6b7280] text-center leading-[1.55] max-w-75"

      >
        {t.body}
      </div>
      <button className="mt-3 py-[9px] px-4.5 min-h-11 bg-transparent border border-line rounded-sm text-[13px] text-[#374151] cursor-pointer font-inherit transition-all duration-micro hover:bg-surface-2"
        onClick={onExit}
      >
        {t.back}
      </button>
    </div>
  );
}

// =============================================================================
// ModeIndicatorButton — small header button showing current mode + reset
// =============================================================================
interface ModeIndicatorButtonProps {
  mode: ChatMode;
  onReset: () => void;
}

export function ModeIndicatorButton({
  mode,
  onReset,
}: ModeIndicatorButtonProps) {
  if (!mode) return null;
  const IndicatorIcon = mode === 'voice' ? Mic : MessageCircle;
  const title = mode === 'voice' ? 'Voice Mode — switch' : 'Chat Mode — switch';
  return (
    <button className="w-9 h-9 rounded-full bg-[rgba(255,255,255,0.18)] hover:bg-[rgba(255,255,255,0.3)] border-0 text-white cursor-pointer flex items-center justify-center text-sm p-0 transition-colors duration-micro"
      onClick={onReset}
      title={title}
      aria-label={title}
    >
      <IndicatorIcon size={16} aria-hidden="true" />
    </button>
  );
}

// =============================================================================
// Shared styles
// =============================================================================
const overlayStyle: CSSProperties = {
  position: 'absolute',
  left: 0,
  right: 0,
  top: HEADER_OFFSET,
  bottom: 0,
  background:
    'linear-gradient(180deg, var(--color-bg, #fafbfc) 0%, var(--color-bg, #f5f6f9) 100%)',
  padding: '24px 18px',
  display: 'flex',
  flexDirection: 'column',
  gap: 12,
  alignItems: 'center',
  justifyContent: 'center',
  zIndex: 10,
};

