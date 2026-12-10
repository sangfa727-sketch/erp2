// /opt/erp1/src/components/ai/VoiceModeChat.tsx
// Sprint E2d + E2f -- Voice Mode with TTS auto-play + voice confirm
// =============================================================================
// FLOW (fully voice-driven conversation loop):
//   mic click (idle)
//     -> status='listening' + startRecording (VAD auto-stop at 2s silence)
//     -> transcript ready
//     -> status='thinking'
//     -> IF pendingConfirm AND YES_WORDS.test AND payload is SAFE (whitelist):
//          -> executeConfirm(...) -> status='idle'
//        ELSE IF pendingConfirm AND NO_WORDS.test:
//          -> cancelConfirm(...) -> status='idle'
//        ELSE IF pendingConfirm AND payload is DESTRUCTIVE:
//          -> show hint 'use Chat Mode tap-confirm' + sendMessage(transcript)
//        ELSE:
//          -> sendMessage(transcript)
//     -> observer: isSending true->false + last assistant has content
//        -> status='speaking' + useTTS.speak(strippedText)
//     -> TTS ends (playingId non-null -> null transition):
//        -> IF new pendingConfirm exists (agent asked confirmation):
//             -> status='listening' + auto-startRecording (voice loop continues)
//           ELSE:
//             -> status='idle' (user taps mic to continue)
//
// SAFETY (Session 5 rule):
//   Voice confirm ONLY for additive ops (record/add/create RPCs).
//   Destructive ops (delete/update/edit/remove) require Chat Mode tap-confirm.
//
// BUG FIX from E2c:
//   stripTags strips 'CONFIRM:' to end-of-string (nested JSON payload safe).
// =============================================================================
'use client';

import { useEffect, useRef, useState, type CSSProperties, type PointerEvent as ReactPointerEvent } from 'react';
import type { ChatSession } from '@/lib/chat/sessionManager';
import { useVoiceRecording } from '@/hooks/useVoiceRecording';
import { useTTSStreamer } from '@/hooks/useTTSStreamer';

type Lang = 'my' | 'en' | 'th';
export type VoiceStatus = 'idle' | 'listening' | 'thinking' | 'speaking';

// Match ChatBubble.tsx line 317-318 exactly for parity
const YES_WORDS =
  /^\s*(ဟုတ်(ကဲ့|ပါ)?|အတည်ပြု|အိုကေ|yes|ok(ay)?|confirm|y|ใช่|ตกลง)[\s။\.!]*$/i;
const NO_WORDS =
  /^\s*(မဟုတ်(ပါ|ဘူး|သေး)?|မလို|ပယ်ဖျက်|no|cancel|n|ไม่|ยกเลิก)[\s။\.!]*$/i;

// Additive-only ops safe for voice confirm.
// Anything else (delete/update/edit) requires Chat Mode tap-confirm.
const SAFE_TOOL_PATTERN = /^rpc_(record|add|create|save|insert)_/i;

// Mirrors ChatBubble.tsx internal ParsedConfirm (not exported).
// Shape must remain in sync with parseConfirmBlock() output.
interface ParsedConfirm {
  tool: string;
  args: Record<string, unknown>;
}

interface PendingConfirm {
  messageId: string;
  payload: ParsedConfirm;
}

interface VoiceModeChatProps {
  onExit: () => void;
  onSwitchToChat: () => void;
  lang: Lang;
  session: ChatSession;
  sendMessage: (text: string) => Promise<void>;
  isSending: boolean;
  errorMsg: string | null;
  pendingConfirm: PendingConfirm | null;
  executeConfirm: (
    messageId: string,
    payload: ParsedConfirm,
  ) => Promise<void>;
  cancelConfirm: (messageId: string) => void;
  /**
   * Presentation only — the voice pipeline (recording / transcribe /
   * dispatch / TTS / voice-confirm) is identical in both variants.
   * - 'full': PR #52 circular live-voice HUD (full-screen scrim).
   * - 'orb': compact 60px circle pinned to the bottom-right corner; the
   *   app stays fully visible and usable underneath. Replies show in a
   *   single pop-up above the orb (replace, never stack).
   */
  variant?: 'full' | 'orb';
  /** Lift the orb above the /voice-pos bottom action bar (~110px). */
  liftAboveVoicePosBar?: boolean;
  /**
   * Orb anchor (right/bottom offsets): the orb sits exactly where the
   * FAB was instead of the default bottom-right corner. Takes
   * precedence over the corner pinning + lift when provided.
   */
  orbAnchor?: { right: number; bottom: number };
  /** Layer z-index — drops below the mobile sidebar drawer while open. */
  layerZIndex?: number;
  /** Drag handlers shared with the FAB, so the orb is draggable too. */
  onOrbDragStart?: (e: ReactPointerEvent) => void;
  onOrbDragMove?: (e: ReactPointerEvent) => void;
  onOrbDragEnd?: (e: ReactPointerEvent) => void;
  /** Pointer cancelled / capture lost: reset drag state, toggle nothing. */
  onOrbDragCancel?: (e: ReactPointerEvent) => void;
  /** Set on drag end: the click following a drag must not toggle the mic. */
  orbSuppressTapRef?: React.MutableRefObject<boolean>;
}

const TRANSCRIBE_ENDPOINT = '/api/voice/gemini-transcribe';

// =============================================================================
// Labels
// =============================================================================
const STATUS_LABEL: Record<Lang, Record<VoiceStatus, string>> = {
  my: {
    idle: 'အသင့်',
    listening: 'နားထောင်နေသည်',
    thinking: 'တွေးနေသည်',
    speaking: 'ပြောနေသည်',
  },
  en: {
    idle: 'Ready',
    listening: 'Listening',
    thinking: 'Thinking',
    speaking: 'Speaking',
  },
  th: {
    idle: 'พร้อม',
    listening: 'กำลังฟัง',
    thinking: 'กำลังคิด',
    speaking: 'กำลังพูด',
  },
};

const STATUS_COLOR: Record<VoiceStatus, string> = {
  idle: 'var(--color-text-muted)',
  listening: 'var(--color-danger)',
  thinking: 'var(--color-primary)',
  speaking: 'var(--color-success)',
};

interface LabelSet {
  close: string;
  switchToChat: string;
  hint: string;
  tapToStart: string;
  tapToStop: string;
  youSaid: string;
  aiResponse: string;
  emptyPrompt: string;
  micDenied: string;
  noSpeech: string;
  transcribeFail: string;
  recorderUnsupported: string;
  destructiveWarning: string;
  awaitingConfirm: string;
}

const LABELS: Record<Lang, LabelSet> = {
  my: {
    close: 'ပိတ်ပါ',
    switchToChat: 'Chat Mode မှာ အတည်ပြုရန်',
    hint: 'အသံဖြင့် ERP ကို ဆက်သွယ်ပါ။ Mic နှိပ်ပြီး ပြောပါ။',
    tapToStart: 'စတင်ရန်နှိပ်ပါ',
    tapToStop: 'ရပ်ရန်နှိပ်ပါ',
    youSaid: 'သင်ပြောသည်',
    aiResponse: 'AI တုံ့ပြန်ချက်',
    emptyPrompt: 'Mic ကိုနှိပ်ပြီး စတင်ပါ',
    micDenied: 'Mic ခွင့်ပြုချက် လိုအပ်ပါသည်',
    noSpeech: 'အသံ မကြားရပါ။ ပြန်ကြိုးစားပါ။',
    transcribeFail: 'အသံပြောင်းရာတွင် ပြဿနာရှိသည်',
    recorderUnsupported: 'Browser က audio recording ကို မထောက်ပံ့ပါ',
    destructiveWarning:
      'ဖျက်/ပြင်ခြင်း အတွက် Chat Mode ကနေ button နှိပ်ပေးပါ။',
    awaitingConfirm: 'ဟုတ် / မဟုတ် ဖြေပါ',
  },
  en: {
    close: 'Close',
    switchToChat: 'Confirm in Chat Mode',
    hint: 'Speak to interact with ERP. Tap the mic to begin.',
    tapToStart: 'Tap to start',
    tapToStop: 'Tap to stop',
    youSaid: 'You said',
    aiResponse: 'AI response',
    emptyPrompt: 'Tap the mic to begin',
    micDenied: 'Microphone permission required',
    noSpeech: 'No speech detected. Try again.',
    transcribeFail: 'Transcription failed',
    recorderUnsupported: 'Browser does not support audio recording',
    destructiveWarning: 'For delete/edit ops, use Chat Mode tap-confirm.',
    awaitingConfirm: 'Say yes or no',
  },
  th: {
    close: 'ปิด',
    switchToChat: 'ยืนยันในโหมดแชท',
    hint: 'พูดเพื่อสั่งงาน ERP แตะไมค์เพื่อเริ่มต้น',
    tapToStart: 'แตะเพื่อเริ่ม',
    tapToStop: 'แตะเพื่อหยุด',
    youSaid: 'คุณพูดว่า',
    aiResponse: 'AI ตอบว่า',
    emptyPrompt: 'แตะไมค์เพื่อเริ่มต้น',
    micDenied: 'ต้องได้รับอนุญาตให้ใช้ไมโครโฟน',
    noSpeech: 'ไม่พบเสียงพูด กรุณาลองอีกครั้ง',
    transcribeFail: 'การแปลงเสียงล้มเหลว',
    recorderUnsupported: 'เบราว์เซอร์ไม่รองรับการบันทึกเสียง',
    destructiveWarning: 'สำหรับการลบ/แก้ไข ใช้ Chat Mode แตะยืนยัน',
    awaitingConfirm: 'ตอบใช่หรือไม่ใช่',
  },
};

// =============================================================================
// Helpers
// =============================================================================
function stripTags(text: string): string {
  let out = text;
  // Strip NAV blocks (single-line JSON, no nesting expected)
  out = out.replace(/NAV:\{[^}]*\}/g, '');
  // Strip everything from CONFIRM: to end-of-message.
  // Agent convention: CONFIRM: appears at message tail; body is human-readable,
  // trailing JSON payload is machine-only. Nested braces in payload safe.
  const cIdx = out.indexOf('CONFIRM:');
  if (cIdx >= 0) out = out.substring(0, cIdx);
  return out.trim();
}

function isVoiceConfirmSafe(payload: ParsedConfirm): boolean {
  return SAFE_TOOL_PATTERN.test(payload.tool);
}


// =============================================================================
// Main component
// =============================================================================
export function VoiceModeChat({
  onExit,
  onSwitchToChat,
  lang,
  session,
  sendMessage,
  isSending,
  errorMsg,
  pendingConfirm,
  executeConfirm,
  cancelConfirm,
  variant = 'full',
  liftAboveVoicePosBar = false,
  orbAnchor,
  layerZIndex = 9999,
  onOrbDragStart,
  onOrbDragMove,
  onOrbDragEnd,
  onOrbDragCancel,
  orbSuppressTapRef,
}: VoiceModeChatProps) {
  const [status, setStatus] = useState<VoiceStatus>('idle');
  const [voiceError, setVoiceError] = useState<string | null>(null);
  const [voiceInfo, setVoiceInfo] = useState<string | null>(null);
  // Orb only: id of the AI reply the user dismissed with the pop-up X.
  // A new reply (new id) shows again automatically; the pop-up is a
  // single slot, so replies replace — never stack.
  const [dismissedReplyId, setDismissedReplyId] = useState<string | null>(null);

  const labels = LABELS[lang];
  const {
    isRecording,
    error: recError,
    startRecording,
    stopRecording,
    reset: resetRecError,
  } = useVoiceRecording();
  const { speak, stop: stopTTS, playingId } = useTTSStreamer({ voice: 'Kore' });

  // Session-derived transcripts (unified with Chat Mode)
  const messages = session.messages;
  const lastUserMsg = [...messages]
    .reverse()
    .find((m) => m.role === 'user' && m.content && m.content.trim());
  const lastAssistantMsg = [...messages]
    .reverse()
    .find((m) => m.role === 'assistant' && m.content && m.content.trim());
  const lastUserText = lastUserMsg?.content ?? '';
  const lastAiText = lastAssistantMsg ? stripTags(lastAssistantMsg.content) : '';

  // Refs for cross-effect coordination
  const waitingForAiRef = useRef(false);
  const prevIsSendingRef = useRef(isSending);
  const wasPlayingRef = useRef(false);
  const spokenMessageIdRef = useRef<string | null>(null);
  const runVoiceCaptureRef = useRef<() => void>(() => {});

  // -----------------------------------------------------------------
  // Observer 1: isSending true->false + we were waiting -> speak response
  // -----------------------------------------------------------------
  useEffect(() => {
    if (prevIsSendingRef.current && !isSending && waitingForAiRef.current) {
      waitingForAiRef.current = false;
      const last = [...messages]
        .reverse()
        .find((m) => m.role === 'assistant' && m.content);
      if (last && last.content && spokenMessageIdRef.current !== last.id) {
        const clean = stripTags(last.content);
        if (clean) {
          spokenMessageIdRef.current = last.id;
          // Full text passed to streamer -- chunks in parallel, plays
          // in order. First audio ~3s regardless of total length.
          void speak(clean, last.id);
        } else {
          setStatus('idle');
        }
      } else {
        setStatus('idle');
      }
    }
    prevIsSendingRef.current = isSending;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [isSending]);

  // -----------------------------------------------------------------
  // Observer 2: TTS playback finished (playingId non-null -> null)
  // -> if pendingConfirm exists, auto-restart listening (voice loop)
  // -----------------------------------------------------------------
  useEffect(() => {
    if (playingId !== null && !wasPlayingRef.current) {
      // Audio actually started playing -- transition to speaking now
      wasPlayingRef.current = true;
      setStatus('speaking');
    } else if (playingId === null && wasPlayingRef.current) {
      wasPlayingRef.current = false;
      // TTS finished -- always return to idle.
      // Auto-restart REMOVED (E2d3): stale pendingConfirm + garbage
      // STT caused runaway loops (AI kept responding without user).
      // User taps mic manually to reply (predictable, no loops).
      setStatus('idle');
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [playingId]);

  // -----------------------------------------------------------------
  // Recording error -> label
  // -----------------------------------------------------------------
  useEffect(() => {
    if (!recError) return;
    let msg = '';
    if (recError === 'mic_denied') msg = labels.micDenied;
    else if (recError === 'no_speech') msg = labels.noSpeech;
    else if (recError === 'recorder_unsupported')
      msg = labels.recorderUnsupported;
    else msg = labels.transcribeFail;
    setVoiceError(msg);
    setVoiceInfo(null);
    setStatus('idle');
    resetRecError();
  }, [recError, labels, resetRecError]);

  // ChatBubble errorMsg
  useEffect(() => {
    if (errorMsg && waitingForAiRef.current) {
      setVoiceError(errorMsg);
      waitingForAiRef.current = false;
      setStatus('idle');
    }
  }, [errorMsg]);

  // -----------------------------------------------------------------
  // Cleanup on unmount: stop TTS if playing (recording cleanup is in hook)
  // -----------------------------------------------------------------
  useEffect(() => {
    return () => {
      stopTTS();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // -----------------------------------------------------------------
  // Transcribe blob
  // -----------------------------------------------------------------
  const transcribeBlob = async (blob: Blob): Promise<string | null> => {
    try {
      const fd = new FormData();
      fd.append('audio', blob, 'voice.webm');
      fd.append('language', lang);
      const res = await fetch(TRANSCRIBE_ENDPOINT, {
        method: 'POST',
        body: fd,
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(data?.error || `HTTP ${res.status}`);
      const transcript = String(data?.transcript || '').trim();
      return transcript || null;
    } catch (e) {
      console.error('[VoiceMode] transcribe failed:', e);
      return null;
    }
  };

  // -----------------------------------------------------------------
  // Voice capture flow (recording -> transcribe -> dispatch)
  // -----------------------------------------------------------------
  const runVoiceCapture = async () => {
    setVoiceError(null);
    // status was set to 'listening' before invocation

    const blob = await startRecording();
    if (!blob) {
      setStatus('idle');
      setVoiceInfo(null);
      return;
    }

    setStatus('thinking');
    setVoiceInfo(null);
    const transcript = await transcribeBlob(blob);
    if (!transcript) {
      setVoiceError(labels.transcribeFail);
      setStatus('idle');
      return;
    }

    // Voice confirm dispatch
    if (pendingConfirm) {
      const isYes = YES_WORDS.test(transcript);
      const isNo = NO_WORDS.test(transcript);
      const isSafe = isVoiceConfirmSafe(pendingConfirm.payload);

      if ((isYes || isNo) && !isSafe) {
        // Destructive op -- refuse voice confirm per safety rule
        setVoiceError(labels.destructiveWarning);
        setStatus('idle');
        return;
      }
      if (isYes && isSafe) {
        executeConfirm(pendingConfirm.messageId, pendingConfirm.payload);
        setStatus('idle');
        return;
      }
      if (isNo) {
        cancelConfirm(pendingConfirm.messageId);
        setStatus('idle');
        return;
      }
      // Fall through: user said something else -> treat as new query
    }

    // Normal send
    waitingForAiRef.current = true;
    try {
      await sendMessage(transcript);
    } catch (e) {
      console.error('[VoiceMode] sendMessage failed:', e);
      waitingForAiRef.current = false;
      setVoiceError(labels.transcribeFail);
      setStatus('idle');
    }
  };

  // Keep ref current for TTS-done observer
  useEffect(() => {
    runVoiceCaptureRef.current = () => {
      void runVoiceCapture();
    };
  });

  // -----------------------------------------------------------------
  // Mic button handler
  // -----------------------------------------------------------------
  const handleMicClick = () => {
    if (status === 'thinking' || status === 'speaking') return;

    if (status === 'listening') {
      // Manual stop -> onstop resolves promise -> flow continues
      stopRecording();
      return;
    }

    // idle -> start
    setVoiceError(null);
    setVoiceInfo(null);
    setStatus('listening');
    void runVoiceCapture();
  };

  const statusText = STATUS_LABEL[lang][status];
  const statusColor = STATUS_COLOR[status];
  const isActive = status !== 'idle';

  const promptText = (() => {
    if (voiceError) return voiceError;
    if (voiceInfo && status === 'listening') return voiceInfo;
    if (status === 'idle') return labels.emptyPrompt;
    if (status === 'listening') return labels.tapToStop;
    return statusText;
  })();

  const promptColor = voiceError
    ? 'var(--color-danger)'
    : voiceInfo && status === 'listening'
      ? 'var(--color-primary)'
      : 'var(--color-text-muted)';

  // ── Orb variant ───────────────────────────────────────────────────────────
  // Same pipeline, compact presentation: a ~60px circle pinned to the
  // bottom-right corner. The wrapper is pointer-events:none so the app
  // underneath stays fully visible and usable; only the orb + pop-up
  // take taps. The reply slot above the orb holds exactly ONE card: a
  // new reply replaces the old one, and starting new speech hides it
  // until the next reply arrives (never stacked).
  if (variant === 'orb') {
    const lastAssistantId = lastAssistantMsg?.id ?? null;
    const replyVisible =
      lastAssistantId !== null &&
      lastAssistantId !== dismissedReplyId &&
      lastAiText !== '' &&
      (status === 'idle' || status === 'speaking');
    const showHint = status === 'idle' && !lastAiText && !voiceError;
    return (
      <div
        className="erp2-voiceorb"
        onContextMenu={(e) => e.preventDefault()}
        style={{
          position: 'fixed',
          // Anchored at the FAB's spot when provided (right/bottom so the
          // reply pop-up grows leftward/upward, inside the viewport);
          // otherwise the default bottom-right corner pinning + lift.
          ...(orbAnchor
            ? { right: orbAnchor.right, bottom: orbAnchor.bottom }
            : {
                right: 'max(16px, env(safe-area-inset-right))',
                bottom: liftAboveVoicePosBar
                  ? 'calc(118px + max(16px, env(safe-area-inset-bottom)))'
                  : 'max(16px, env(safe-area-inset-bottom))',
              }),
          zIndex: layerZIndex,
          display: 'flex',
          flexDirection: 'column',
          alignItems: 'flex-end',
          gap: 8,
          pointerEvents: 'none',
        }}
      >
        {/* Reply / status slot: exactly one card, replaced per reply. */}
        <div
          style={{
            pointerEvents: 'auto',
            maxWidth: 'min(300px, calc(100vw - 32px))',
          }}
        >
          {voiceError ? (
            <div
              key="orb-error"
              className="erp2-voiceorb-pop"
              role="status"
              style={orbPillStyle('var(--color-danger)')}
            >
              <span>{voiceError}</span>
            </div>
          ) : replyVisible ? (
            <div
              key={lastAssistantId}
              className="erp2-voiceorb-pop"
              role="status"
              style={orbReplyStyle(statusColor)}
            >
              <div style={orbReplyTextStyle}>{lastAiText}</div>
              {/* Destructive-op safety: the confirm stays visible until
                  resolved in Chat Mode — no dismiss X while it is pending. */}
              {!pendingConfirm && (
                <button
                  onClick={() => setDismissedReplyId(lastAssistantId)}
                  aria-label={labels.close}
                  style={orbPopDismissStyle}
                >
                  <CloseIcon small />
                </button>
              )}
              {pendingConfirm && (
                <button onClick={onSwitchToChat} style={orbChatModeStyle}>
                  {labels.switchToChat}
                </button>
              )}
            </div>
          ) : status === 'listening' || status === 'thinking' || status === 'speaking' ? (
            <div
              key={`orb-${status}`}
              className="erp2-voiceorb-pop"
              role="status"
              style={orbPillStyle(statusColor)}
            >
              <OrbWaveBars color={statusColor} />
              <span>{statusText}</span>
            </div>
          ) : showHint ? (
            <div
              key="orb-hint"
              className="erp2-voiceorb-pop"
              role="status"
              style={orbPillStyle('var(--color-text-muted)')}
            >
              <span>{labels.tapToStart}</span>
            </div>
          ) : null}
        </div>

        {/* Orb: 60px mic circle + pulsing rings while listening + X badge.
            Draggable with the FAB's handlers; a drag's trailing click is
            swallowed in capture phase so it never toggles the mic. */}
        <div
          style={{
            position: 'relative',
            pointerEvents: 'auto',
            touchAction: 'none',
            userSelect: 'none',
            WebkitTouchCallout: 'none',
            cursor: 'grab',
          }}
          onPointerDown={onOrbDragStart}
          onPointerMove={onOrbDragMove}
          onPointerUp={onOrbDragEnd}
          onPointerCancel={onOrbDragCancel}
          onLostPointerCapture={onOrbDragCancel}
          onContextMenu={(e) => e.preventDefault()}
          onClickCapture={(e) => {
            if (orbSuppressTapRef?.current) {
              e.preventDefault();
              e.stopPropagation();
            }
          }}
        >
          {status === 'listening' && (
            <>
              <span style={orbRingStyle(0)} />
              <span style={orbRingStyle(1)} />
            </>
          )}
          <button
            onClick={handleMicClick}
            disabled={status === 'thinking' || status === 'speaking'}
            style={orbMicStyle(status)}
            aria-label={
              status === 'listening' ? labels.tapToStop : labels.tapToStart
            }
          >
            <MicIcon small />
          </button>
          <button
            onClick={onExit}
            aria-label={labels.close}
            style={orbCloseBadgeStyle}
          >
            <CloseIcon small />
          </button>
        </div>

        {/* Suppress unused-var warning: exposed for future wave animation */}
        <span className="hidden" data-recording={isRecording ? '1' : '0'} />
      </div>
    );
  }

  // Circular live-voice HUD: fixed full-screen overlay (scrim + centered
  // circle), NOT a rectangular panel. Close (X) is top-right, 44px.
  return (
    <div
      style={{ ...containerStyle, zIndex: layerZIndex }}
      className="erp2-voicecircle"
      role="dialog"
      aria-label={statusText}
      onContextMenu={(e) => e.preventDefault()}
    >
      <button
        onClick={onExit}
        aria-label={labels.close}
        style={closeButtonStyle}
      >
        <CloseIcon />
      </button>

      <div style={statusPillStyle(statusColor)}>
        <span style={statusDotStyle(statusColor, isActive)} />
        {statusText}
      </div>

      {/* Circle: pulsing rings while listening + mic */}
      <div style={circleWrapStyle}>
        {status === 'listening' && (
          <>
            <span style={voiceRingStyle(0)} />
            <span style={voiceRingStyle(1)} />
          </>
        )}
        <button
          onClick={handleMicClick}
          disabled={status === 'thinking' || status === 'speaking'}
          style={micButtonStyle(status)}
          aria-label={
            status === 'listening' ? labels.tapToStop : labels.tapToStart
          }
        >
          <MicIcon />
        </button>
      </div>

      <div style={waveContainerStyle}>
        {isActive && (
          <div className="flex gap-1 items-center">
            {[0, 1, 2, 3, 4].map((i) => (
              <div key={i} style={waveBarStyle(statusColor, i)} />
            ))}
          </div>
        )}
      </div>

      <div
        style={{
          ...promptStyle,
          color: promptColor,
        }}
      >
        {promptText}
      </div>

      {/* Compact transcripts (last exchange only) */}
      <div style={transcriptStyle}>
        <div style={transcriptRowStyle}>
          <div style={transcriptLabelStyle}>{labels.youSaid}</div>
          <div style={transcriptContentStyle}>
            {lastUserText || <EmptyDash />}
          </div>
        </div>
        <div style={transcriptRowStyle}>
          <div style={transcriptLabelStyle}>{labels.aiResponse}</div>
          <div style={transcriptContentStyle}>
            {lastAiText || <EmptyDash />}
          </div>
        </div>
      </div>

      {/* Pending confirm: tap-confirm lives in Chat Mode (safety rule). */}
      {pendingConfirm && (
        <button onClick={onSwitchToChat} style={switchToChatStyle}>
          {labels.switchToChat}
        </button>
      )}

      <div style={hintStyle}>{labels.hint}</div>

      {/* Suppress unused-var warning: exposed for future E2e wave animation */}
      <span className="hidden" data-recording={isRecording ? '1' : '0'} />
    </div>
  );
}

// =============================================================================
// Sub-components
// =============================================================================
function MicIcon({ small = false }: { small?: boolean } = {}) {
  const size = small ? 24 : 36;
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 24 24"
      fill="none"
      xmlns="http://www.w3.org/2000/svg"
    >
      <path
        d="M12 2C10.343 2 9 3.343 9 5V11C9 12.657 10.343 14 12 14C13.657 14 15 12.657 15 11V5C15 3.343 13.657 2 12 2Z"
        fill="currentColor"
      />
      <path
        d="M5 11C5 14.866 8.134 18 12 18C15.866 18 19 14.866 19 11"
        stroke="currentColor"
        strokeWidth="2"
        strokeLinecap="round"
      />
      <path
        d="M12 18V22"
        stroke="currentColor"
        strokeWidth="2"
        strokeLinecap="round"
      />
      <path
        d="M8 22H16"
        stroke="currentColor"
        strokeWidth="2"
        strokeLinecap="round"
      />
    </svg>
  );
}

function EmptyDash() {
  return (
    <span style={{ color: 'var(--color-text-muted)' }} className="italic">
      —
    </span>
  );
}

function CloseIcon({ small = false }: { small?: boolean } = {}) {
  const size = small ? 12 : 20;
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 24 24"
      fill="none"
      xmlns="http://www.w3.org/2000/svg"
      aria-hidden="true"
    >
      <path
        d="M6 6l12 12M18 6L6 18"
        stroke="currentColor"
        strokeWidth="2"
        strokeLinecap="round"
      />
    </svg>
  );
}

// =============================================================================
// Styles
// =============================================================================
const containerStyle: CSSProperties = {
  position: 'fixed',
  inset: 0,
  zIndex: 9998,
  background: 'rgba(15, 23, 42, 0.45)',
  backdropFilter: 'blur(6px)',
  WebkitBackdropFilter: 'blur(6px)',
  display: 'flex',
  flexDirection: 'column',
  alignItems: 'center',
  justifyContent: 'center',
  padding: '24px 16px calc(24px + env(safe-area-inset-bottom))',
  gap: 16,
};

const closeButtonStyle: CSSProperties = {
  position: 'fixed',
  top: 'max(16px, env(safe-area-inset-top))',
  right: 'max(16px, env(safe-area-inset-right))',
  width: 44,
  height: 44,
  borderRadius: '50%',
  border: '1px solid var(--color-border)',
  background: 'var(--color-card)',
  color: 'var(--color-text)',
  cursor: 'pointer',
  display: 'flex',
  alignItems: 'center',
  justifyContent: 'center',
  boxShadow: '0 4px 16px rgba(0,0,0,0.15)',
  zIndex: 1,
};

const circleWrapStyle: CSSProperties = {
  position: 'relative',
  width: 88,
  height: 88,
  display: 'flex',
  alignItems: 'center',
  justifyContent: 'center',
  flexShrink: 0,
};

function voiceRingStyle(delay: number): CSSProperties {
  return {
    position: 'absolute',
    inset: 0,
    borderRadius: '50%',
    border: '2px solid var(--color-danger)',
    opacity: 0.45,
    animation: `cbVoiceRing 1.8s ease-out ${delay * 0.9}s infinite`,
    pointerEvents: 'none',
  };
}

function statusPillStyle(color: string): CSSProperties {
  return {
    display: 'flex',
    alignItems: 'center',
    gap: 6,
    padding: '5px 12px',
    background: `color-mix(in srgb, ${color} 10%, transparent)`,
    border: `1px solid color-mix(in srgb, ${color} 25%, transparent)`,
    borderRadius: 999,
    fontSize: 12,
    color,
    fontWeight: 600,
    transition: 'all 0.2s',
  };
}

function statusDotStyle(color: string, isActive: boolean): CSSProperties {
  return {
    width: 6,
    height: 6,
    borderRadius: '50%',
    background: color,
    animation: isActive ? 'cbPulse 1.2s ease-in-out infinite' : 'none',
  };
}

const waveContainerStyle: CSSProperties = {
  height: 32,
  display: 'flex',
  alignItems: 'center',
};

function waveBarStyle(color: string, idx: number): CSSProperties {
  const heights = [10, 18, 26, 18, 10];
  return {
    width: 4,
    height: heights[idx],
    background: color,
    borderRadius: 2,
    opacity: 0.7,
    transformOrigin: 'center',
    animation: `cbVoiceBar 0.9s ease-in-out ${idx * 0.12}s infinite`,
  };
}

function micButtonStyle(status: VoiceStatus): CSSProperties {
  const disabled = status === 'thinking' || status === 'speaking';
  const listening = status === 'listening';
  return {
    width: 88,
    height: 88,
    borderRadius: '50%',
    border: 'none',
    // System theme: primary solid; danger red while live-listening
    // (same convention as the Voice POS page mic).
    background: listening ? 'var(--color-danger)' : 'var(--color-primary)',
    color: 'white',
    cursor: disabled ? 'wait' : 'pointer',
    display: 'flex',
    alignItems: 'center',
    justifyContent: 'center',
    boxShadow: listening
      ? '0 0 0 8px color-mix(in srgb, var(--color-danger) 20%, transparent), 0 8px 24px color-mix(in srgb, var(--color-danger) 40%, transparent)'
      : '0 6px 20px color-mix(in srgb, var(--color-primary) 35%, transparent)',
    transition: 'all 0.2s ease',
    padding: 0,
    fontFamily: 'inherit',
    opacity: disabled ? 0.85 : 1,
    position: 'relative',
    zIndex: 1,
  };
}

// =============================================================================
// Orb variant styles (compact presentation — same pipeline as the full HUD)
// =============================================================================
function OrbWaveBars({ color }: { color: string }) {
  return (
    <span
      className="inline-flex items-center"
      style={{ gap: 2, height: 14 }}
      aria-hidden="true"
    >
      {[0, 1, 2, 3, 4].map((i) => (
        <span
          key={i}
          style={{
            display: 'inline-block',
            width: 3,
            height: [6, 10, 14, 10, 6][i],
            background: color,
            borderRadius: 2,
            opacity: 0.85,
            transformOrigin: 'center',
            animation: `cbVoiceBar 0.9s ease-in-out ${i * 0.12}s infinite`,
          }}
        />
      ))}
    </span>
  );
}

function orbRingStyle(delay: number): CSSProperties {
  return {
    position: 'absolute',
    inset: 0,
    borderRadius: '50%',
    border: '2px solid var(--color-danger)',
    opacity: 0.45,
    animation: `cbVoiceRing 1.8s ease-out ${delay * 0.9}s infinite`,
    pointerEvents: 'none',
  };
}

function orbMicStyle(status: VoiceStatus): CSSProperties {
  const disabled = status === 'thinking' || status === 'speaking';
  const listening = status === 'listening';
  return {
    width: 60,
    height: 60,
    borderRadius: '50%',
    border: 'none',
    // Same convention as the full HUD mic: primary solid, danger red
    // while live-listening.
    background: listening ? 'var(--color-danger)' : 'var(--color-primary)',
    color: 'white',
    cursor: disabled ? 'wait' : 'pointer',
    display: 'flex',
    alignItems: 'center',
    justifyContent: 'center',
    boxShadow: listening
      ? '0 0 0 6px color-mix(in srgb, var(--color-danger) 20%, transparent), 0 8px 24px color-mix(in srgb, var(--color-danger) 40%, transparent)'
      : '0 6px 20px color-mix(in srgb, var(--color-primary) 35%, transparent)',
    transition: 'background 0.2s ease, box-shadow 0.2s ease',
    padding: 0,
    fontFamily: 'inherit',
    opacity: disabled ? 0.85 : 1,
    position: 'relative',
    zIndex: 1,
  };
}

const orbCloseBadgeStyle: CSSProperties = {
  position: 'absolute',
  top: -4,
  right: -4,
  width: 22,
  height: 22,
  borderRadius: '50%',
  border: '1px solid var(--color-border)',
  background: 'var(--color-card)',
  color: 'var(--color-text-muted)',
  cursor: 'pointer',
  display: 'flex',
  alignItems: 'center',
  justifyContent: 'center',
  boxShadow: '0 2px 8px rgba(0,0,0,0.18)',
  zIndex: 2,
  padding: 0,
};

function orbPillStyle(color: string): CSSProperties {
  return {
    display: 'flex',
    alignItems: 'center',
    gap: 6,
    padding: '6px 12px',
    background: 'var(--color-card)',
    border: '1px solid var(--color-border)',
    borderRadius: 999,
    fontSize: 12,
    color,
    fontWeight: 600,
    boxShadow: '0 12px 32px rgba(0,0,0,0.20), 0 4px 10px rgba(0,0,0,0.08)',
  };
}

function orbReplyStyle(color: string): CSSProperties {
  return {
    position: 'relative',
    background: 'var(--color-card)',
    border: '1px solid var(--color-border)',
    borderLeft: `3px solid ${color}`,
    borderRadius: 14,
    padding: '10px 32px 10px 12px',
    boxShadow: '0 12px 32px rgba(0,0,0,0.20), 0 4px 10px rgba(0,0,0,0.08)',
  };
}

const orbReplyTextStyle: CSSProperties = {
  fontSize: 13,
  lineHeight: 1.55,
  color: 'var(--color-text)',
  whiteSpace: 'pre-wrap',
  wordBreak: 'break-word',
  // A long AI summary stays a compact pop-up, never a tall panel.
  maxHeight: 180,
  overflowY: 'auto',
};

const orbPopDismissStyle: CSSProperties = {
  position: 'absolute',
  top: 6,
  right: 6,
  width: 24,
  height: 24,
  borderRadius: '50%',
  border: 'none',
  background: 'transparent',
  color: 'var(--color-text-muted)',
  cursor: 'pointer',
  display: 'flex',
  alignItems: 'center',
  justifyContent: 'center',
  padding: 0,
};

const orbChatModeStyle: CSSProperties = {
  marginTop: 8,
  width: '100%',
  minHeight: 40,
  borderRadius: 10,
  border: 'none',
  background: 'var(--color-primary)',
  color: 'white',
  fontSize: 13,
  fontWeight: 600,
  cursor: 'pointer',
  fontFamily: 'inherit',
};

const promptStyle: CSSProperties = {
  fontSize: 13,
  color: 'var(--color-text-muted)',
  textAlign: 'center',
  minHeight: 18,
  fontWeight: 500,
  padding: '0 8px',
  maxWidth: 360,
};

const transcriptStyle: CSSProperties = {
  display: 'flex',
  flexDirection: 'column',
  gap: 8,
  padding: '10px 12px',
  background: 'var(--color-card)',
  border: '1px solid var(--color-border)',
  borderRadius: 10,
  width: '100%',
  maxWidth: 360,
  boxSizing: 'border-box',
};

const transcriptRowStyle: CSSProperties = {
  display: 'flex',
  flexDirection: 'column',
  gap: 2,
};

const transcriptLabelStyle: CSSProperties = {
  fontSize: 9,
  color: 'var(--color-text-muted)',
  fontWeight: 700,
  textTransform: 'uppercase',
  letterSpacing: 0.6,
};

const transcriptContentStyle: CSSProperties = {
  fontSize: 13,
  color: 'var(--color-text)',
  lineHeight: 1.4,
  minHeight: 18,
  whiteSpace: 'pre-wrap',
  wordBreak: 'break-word',
};

const switchToChatStyle: CSSProperties = {
  padding: '10px 18px',
  minHeight: 44,
  borderRadius: 12,
  border: 'none',
  background: 'var(--color-primary)',
  color: 'white',
  fontSize: 14,
  fontWeight: 600,
  cursor: 'pointer',
  fontFamily: 'inherit',
};

const hintStyle: CSSProperties = {
  fontSize: 10,
  color: 'var(--color-text-muted)',
  textAlign: 'center',
  lineHeight: 1.4,
  maxWidth: 360,
};
