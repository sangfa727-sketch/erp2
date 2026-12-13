'use client'
import { useEffect } from 'react'
import { EXTENDED_TOKENS, FONT_SIZES, PRIMARY_COLORS, STATUS_TOKENS, THEMES, type ThemeMode } from '@/lib/theme'

// ThemeApplier owns the pre-hydration palette. All token values come from the
// single canonical source in src/lib/theme.ts (THEMES / STATUS_TOKENS /
// PRIMARY_COLORS) — this file must not duplicate token values. globals.css
// :root keeps the same values only as a pre-JS fallback for first paint.
const CSS_VARIABLES: Record<string, string> = {
  bg: '--color-bg', card: '--color-card', text: '--color-text',
  textSub: '--color-text-muted', border: '--color-border',
  inputBg: '--color-input-bg', inputText: '--color-input-text', inputBorder: '--color-input-border',
  sidebar: '--color-sidebar', sidebarText: '--sidebar-text',
  sidebarHoverBg: '--sidebar-hover-bg', sidebarHoverText: '--sidebar-hover-text',
  navActive: '--sidebar-active-bg',
  sidebarBorder: '--sidebar-border', sidebarGroupText: '--sidebar-group-text',
  sidebarTitle: '--sidebar-title', sidebarIcon: '--sidebar-icon',
  surface2: '--surface-2', surface3: '--surface-3',
}

export default function ThemeApplier() {
  useEffect(() => {
    const applyStoredTheme = () => {
      try {
        const saved = localStorage.getItem('app_theme')
        const parsed = saved ? JSON.parse(saved) : {}
        const mode: ThemeMode = parsed.mode === 'dark' || parsed.mode === 'classic' ? parsed.mode : 'light'
        const theme = THEMES[mode]
        const root = document.documentElement

        root.setAttribute('data-theme', mode)
        root.style.colorScheme = mode === 'dark' ? 'dark' : 'light'
        root.style.setProperty('--color-primary', (PRIMARY_COLORS as Record<string, { hex: string }>)[parsed.primaryColor]?.hex || PRIMARY_COLORS.blue.hex)
        root.style.setProperty('--font-size-base', (FONT_SIZES as Record<string, string>)[parsed.fontSize] || FONT_SIZES.medium)

        Object.entries(CSS_VARIABLES).forEach(([key, variable]) => {
          root.style.setProperty(variable, (theme as unknown as Record<string, string>)[key])
        })
        root.style.setProperty('--sidebar-active-text', '#FFFFFF')
        // Canonical secondary-text name (used ~105x across src) + status tones.
        root.style.setProperty('--color-text-secondary', theme.textSub)
        // Every palette variable must be applied inline here. Anything left
        // to the [data-theme] stylesheet (--surface-1 and --auth-gradient
        // were missing) breaks when a page temporarily flips data-theme:
        // inline vars stay on the saved theme while stylesheet vars follow
        // the flipped attribute, producing e.g. a white login card with
        // near-white dark-theme text.
        root.style.setProperty('--surface-1', theme.card)
        root.style.setProperty('--color-text-sub', theme.textSub)
        root.style.setProperty('--color-nav-active', theme.navActive)
        Object.entries(STATUS_TOKENS[mode]).forEach(([variable, value]) => {
          root.style.setProperty(variable, value)
        })
        Object.entries(EXTENDED_TOKENS[mode]).forEach(([variable, value]) => {
          root.style.setProperty(variable, value)
        })

        document.body.style.fontSize = (FONT_SIZES as Record<string, string>)[parsed.fontSize] || FONT_SIZES.medium
        document.body.style.backgroundColor = theme.bg
        document.body.style.color = theme.text
      } catch {
        // Invalid stored preferences must not crash the application shell.
      }
    }

    applyStoredTheme()
    window.addEventListener('theme-updated', applyStoredTheme)
    window.addEventListener('storage', applyStoredTheme)
    return () => {
      window.removeEventListener('theme-updated', applyStoredTheme)
      window.removeEventListener('storage', applyStoredTheme)
    }
  }, [])

  return null
}
