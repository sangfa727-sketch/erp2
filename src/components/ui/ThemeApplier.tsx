'use client'
import { useEffect } from 'react'

type ThemeMode = 'light' | 'dark' | 'classic'

const COLORS: Record<string, string> = {
  blue: '#2563eb', green: '#16a34a', purple: '#9333ea',
  orange: '#f97316', red: '#dc2626', teal: '#0d9488',
}
const FONT_SIZES: Record<string, string> = { small: '14px', medium: '15px', large: '17px' }

// Single runtime palette contract. Keep the pre-hydration bootstrap in app/layout.tsx
// aligned with these values; all components should consume semantic CSS variables.
const THEMES: Record<ThemeMode, Record<string, string>> = {
  light: {
    bg: '#F6F8FB', card: '#FFFFFF', text: '#172033', muted: '#526176',
    border: '#D9E1EC', inputBg: '#FFFFFF', inputText: '#172033', inputBorder: '#AAB7C8',
    sidebar: '#F8FAFC', sidebarText: '#334155', sidebarHoverBg: '#E2E8F0',
    sidebarHoverText: '#0F172A', sidebarActiveBg: '#2563eb', sidebarActiveText: '#FFFFFF',
    sidebarBorder: '#CBD5E1', sidebarGroupText: '#475569', sidebarTitle: '#0F172A',
    sidebarIcon: '#475569', surface2: '#EEF2F7', surface3: '#E2E8F0',
  },
  dark: {
    bg: '#0B1120', card: '#111B2E', text: '#F1F5F9', muted: '#B6C2D2',
    border: '#334155', inputBg: '#0F172A', inputText: '#F8FAFC', inputBorder: '#64748B',
    sidebar: '#070D19', sidebarText: '#DCE6F2', sidebarHoverBg: '#172033',
    sidebarHoverText: '#FFFFFF', sidebarActiveBg: '#2563eb', sidebarActiveText: '#FFFFFF',
    sidebarBorder: '#263449', sidebarGroupText: '#B6C2D2', sidebarTitle: '#FFFFFF',
    sidebarIcon: '#B6C2D2', surface2: '#0F172A', surface3: '#172033',
  },
  classic: {
    bg: '#F5F0E8', card: '#FEFCF8', text: '#2C1A0E', muted: '#6B5140',
    border: '#D4B896', inputBg: '#FEFCF8', inputText: '#2C1A0E', inputBorder: '#A88C70',
    sidebar: '#33241B', sidebarText: '#F1E2D3', sidebarHoverBg: '#5C4033',
    sidebarHoverText: '#FEFCF8', sidebarActiveBg: '#8B4513', sidebarActiveText: '#FFFFFF',
    sidebarBorder: '#5C4033', sidebarGroupText: '#D0B59D', sidebarTitle: '#FEFCF8',
    sidebarIcon: '#D0B59D', surface2: '#EDE8DE', surface3: '#E4D8C8',
  },
}

const STATUS_TOKENS: Record<ThemeMode, Record<string, string>> = {
  light: {
    '--color-success': '#15803d', '--color-success-bg': '#dcfce7', '--color-success-border': '#86efac',
    '--color-warning': '#b45309', '--color-warning-bg': '#fef3c7', '--color-warning-border': '#fcd34d',
    '--color-danger': '#b91c1c', '--color-danger-bg': '#fee2e2', '--color-danger-border': '#fca5a5',
    '--color-info': '#1d4ed8', '--color-info-bg': '#dbeafe', '--color-info-border': '#93c5fd',
  },
  dark: {
    '--color-success': '#4ade80', '--color-success-bg': 'rgba(34,197,94,.16)', '--color-success-border': 'rgba(74,222,128,.35)',
    '--color-warning': '#fbbf24', '--color-warning-bg': 'rgba(245,158,11,.16)', '--color-warning-border': 'rgba(251,191,36,.35)',
    '--color-danger': '#f87171', '--color-danger-bg': 'rgba(239,68,68,.16)', '--color-danger-border': 'rgba(248,113,113,.35)',
    '--color-info': '#60a5fa', '--color-info-bg': 'rgba(59,130,246,.16)', '--color-info-border': 'rgba(96,165,250,.35)',
  },
  classic: {
    '--color-success': '#166534', '--color-success-bg': '#dcfce7', '--color-success-border': '#86efac',
    '--color-warning': '#92400e', '--color-warning-bg': '#fef3c7', '--color-warning-border': '#fcd34d',
    '--color-danger': '#991b1b', '--color-danger-bg': '#fee2e2', '--color-danger-border': '#fca5a5',
    '--color-info': '#1e40af', '--color-info-bg': '#dbeafe', '--color-info-border': '#93c5fd',
  },
}

const CSS_VARIABLES: Record<string, string> = {
  bg: '--color-bg', card: '--color-card', text: '--color-text',
  muted: '--color-text-muted', border: '--color-border',
  inputBg: '--color-input-bg', inputText: '--color-input-text', inputBorder: '--color-input-border',
  sidebar: '--color-sidebar', sidebarText: '--sidebar-text',
  sidebarHoverBg: '--sidebar-hover-bg', sidebarHoverText: '--sidebar-hover-text',
  sidebarActiveBg: '--sidebar-active-bg', sidebarActiveText: '--sidebar-active-text',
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
        root.style.setProperty('--color-primary', COLORS[parsed.primaryColor] || COLORS.blue)
        root.style.setProperty('--font-size-base', FONT_SIZES[parsed.fontSize] || FONT_SIZES.medium)

        Object.entries(CSS_VARIABLES).forEach(([key, variable]) => {
          root.style.setProperty(variable, theme[key])
        })
        // Canonical secondary-text name (used ~105x across src) + status tones.
        root.style.setProperty('--color-text-secondary', theme.muted)
        Object.entries(STATUS_TOKENS[mode]).forEach(([variable, value]) => {
          root.style.setProperty(variable, value)
        })

        document.body.style.fontSize = FONT_SIZES[parsed.fontSize] || FONT_SIZES.medium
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
