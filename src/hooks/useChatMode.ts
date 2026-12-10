// /opt/erp1/src/hooks/useChatMode.ts
// Sprint E2a — Chat/Voice mode selection persisted in localStorage
// =============================================================================
// null  = fresh state, selector will show
// 'chat' = existing ChatBubble UI (default post-selection for text users)
// 'voice' = Voice Mode full-screen HUD (PR #52; reached from the chat
//           header "Live" button, not from the mode picker)
// 'orb'  = compact voice orb (voice-orb-live): small circle pinned to the
//           bottom-right corner; the app stays fully visible and usable.
// =============================================================================
'use client';

import { useCallback, useEffect, useState } from 'react';

export type ChatMode = 'chat' | 'voice' | 'orb' | null;

const STORAGE_KEY = 'stillastock_chat_mode';

export function useChatMode(): [ChatMode, (mode: ChatMode) => void] {
  const [mode, setModeState] = useState<ChatMode>(null);

  // Hydrate from localStorage on mount (SSR-safe).
  // Fresh-load rule (bubble-tap-fix): NEVER restore a voice UI
  // ('voice'/'orb') — only 'chat' may hydrate. A stored voice mode
  // would render the voice HUD/orb straight away on load, before the
  // FAB/picker can appear, and the tap-to-pick entry point would be
  // lost. Voice is only entered by an in-session user action (the
  // mode picker or the chat header "Live" button). A stale stored
  // voice value is cleared so it can never come back.
  useEffect(() => {
    try {
      const stored = localStorage.getItem(STORAGE_KEY);
      if (stored === 'chat') {
        setModeState(stored);
      } else if (stored === 'voice' || stored === 'orb') {
        localStorage.removeItem(STORAGE_KEY);
      }
    } catch {
      // localStorage disabled / private mode — silent fallback to null
    }
  }, []);

  const setMode = useCallback((next: ChatMode) => {
    setModeState(next);
    try {
      if (next === null) {
        localStorage.removeItem(STORAGE_KEY);
      } else {
        localStorage.setItem(STORAGE_KEY, next);
      }
    } catch {
      // ignore — state still updates in-memory
    }
  }, []);

  return [mode, setMode];
}
