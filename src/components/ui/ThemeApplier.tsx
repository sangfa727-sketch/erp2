'use client'
import { useEffect } from 'react'

export default function ThemeApplier() {
  useEffect(() => {
    const applyStoredTheme = () => {
      try {
        const saved = localStorage.getItem('app_theme')
        const theme = saved
          ? JSON.parse(saved)
          : { mode: 'light', primaryColor: 'blue', fontSize: 'medium' }

        const colors: Record<string, string> = {
          blue: '#2563eb', green: '#16a34a', purple: '#9333ea',
          orange: '#f97316', red: '#dc2626', teal: '#0d9488',
        }
        const fonts: Record<string, string> = {
          small: '13px', medium: '15px', large: '17px',
        }

        // Keep this palette in sync with the pre-hydration theme bootstrap in app/layout.tsx.
        const themes = {
          light: {
            bg: '#f9fafb', card: '#ffffff', text: '#111827', border: '#e5e7eb',
            sidebar: '#F8FAFC', sidebarText: '#334155', sidebarHoverBg: '#E2E8F0',
            sidebarHoverText: '#0F172A', sidebarActiveBg: '#0D9488', sidebarActiveText: '#FFFFFF',
            sidebarBorder: '#CBD5E1', sidebarGroupText: '#475569', sidebarTitle: '#0F172A',
            sidebarIcon: '#475569',
          },
          dark: {
            bg: '#0b1120', card: '#111827', text: '#f8fafc', border: '#263449',
            sidebar: '#070d19', sidebarText: '#CBD5E1', sidebarHoverBg: '#172033',
            sidebarHoverText: '#FFFFFF', sidebarActiveBg: '#0D9488', sidebarActiveText: '#FFFFFF',
            sidebarBorder: '#263449', sidebarGroupText: '#94A3B8', sidebarTitle: '#FFFFFF',
            sidebarIcon: '#94A3B8',
          },
          classic: {
            bg: '#f5f0e8', card: '#fefcf8', text: '#2c1a0e', border: '#d4b896',
            sidebar: '#33241b', sidebarText: '#e8d5c4', sidebarHoverBg: '#5c4033',
            sidebarHoverText: '#fefcf8', sidebarActiveBg: '#8b4513', sidebarActiveText: '#FFFFFF',
            sidebarBorder: '#5c4033', sidebarGroupText: '#a0836e', sidebarTitle: '#fefcf8',
            sidebarIcon: '#a0836e',
          },
        }
        const mode = Object.prototype.hasOwnProperty.call(themes, theme.mode) ? theme.mode : 'light'
        const t = themes[mode as keyof typeof themes]
        const root = document.documentElement
        root.setAttribute('data-theme', mode)

        root.style.setProperty('--color-primary', colors[theme.primaryColor] || '#2563eb')
        root.style.setProperty('--color-bg', t.bg)
        root.style.setProperty('--color-card', t.card)
        root.style.setProperty('--color-text', t.text)
        root.style.setProperty('--color-border', t.border)
        root.style.setProperty('--color-sidebar', t.sidebar)
        root.style.setProperty('--sidebar-text', t.sidebarText)
        root.style.setProperty('--sidebar-hover-bg', t.sidebarHoverBg)
        root.style.setProperty('--sidebar-hover-text', t.sidebarHoverText)
        root.style.setProperty('--sidebar-active-bg', t.sidebarActiveBg)
        root.style.setProperty('--sidebar-active-text', t.sidebarActiveText)
        root.style.setProperty('--sidebar-border', t.sidebarBorder)
        root.style.setProperty('--sidebar-group-text', t.sidebarGroupText)
        root.style.setProperty('--sidebar-title', t.sidebarTitle)
        root.style.setProperty('--sidebar-icon', t.sidebarIcon)

        document.body.style.fontSize = fonts[theme.fontSize] || '15px'
        document.body.style.backgroundColor = t.bg
        document.body.style.color = t.text
      } catch (error) {
        // Leave the safe pre-hydration light palette in place if saved settings are malformed.
      }
    }

    applyStoredTheme()
    window.addEventListener('theme-updated', applyStoredTheme)
    return () => window.removeEventListener('theme-updated', applyStoredTheme)
  }, [])
  return null
}
