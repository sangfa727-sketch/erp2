export type ThemeMode = 'light' | 'dark' | 'classic'
export type PrimaryColor = 'blue' | 'green' | 'purple' | 'orange' | 'red' | 'teal'
export type FontSize = 'small' | 'medium' | 'large'

export interface AppTheme {
  mode: ThemeMode
  primaryColor: PrimaryColor
  fontSize: FontSize
}

export const DEFAULT_THEME: AppTheme = {
  mode: 'light',
  primaryColor: 'blue',
  fontSize: 'medium',
}

export const PRIMARY_COLORS: Record<PrimaryColor, { bg: string; hover: string; text: string; light: string; hex: string }> = {
  blue:   { bg: 'bg-blue-600',   hover: 'hover:bg-blue-700',   text: 'text-blue-600',   light: 'bg-blue-50',   hex: '#2563eb' },
  green:  { bg: 'bg-green-600',  hover: 'hover:bg-green-700',  text: 'text-green-600',  light: 'bg-green-50',  hex: '#16a34a' },
  purple: { bg: 'bg-purple-600', hover: 'hover:bg-purple-700', text: 'text-purple-600', light: 'bg-purple-50', hex: '#9333ea' },
  orange: { bg: 'bg-orange-500', hover: 'hover:bg-orange-600', text: 'text-orange-500', light: 'bg-orange-50', hex: '#f97316' },
  red:    { bg: 'bg-red-600',    hover: 'hover:bg-red-700',    text: 'text-red-600',    light: 'bg-red-50',    hex: '#dc2626' },
  teal:   { bg: 'bg-teal-600',   hover: 'hover:bg-teal-700',   text: 'text-teal-600',   light: 'bg-teal-50',   hex: '#0d9488' },
}

export const FONT_SIZES: Record<FontSize, string> = {
  small:  '14px',
  medium: '15px',
  large:  '17px',
}

export const THEMES: Record<ThemeMode, {
  bg: string; sidebar: string; card: string; border: string
  text: string; textSub: string; inputBg: string; navActive: string
  inputText: string; inputBorder: string; sidebarText: string; sidebarHoverBg: string
  sidebarHoverText: string; sidebarBorder: string; sidebarGroupText: string
  sidebarTitle: string; sidebarIcon: string; surface2: string; surface3: string
}> = {
  light: {
    bg: '#F6F8FB', sidebar: '#F8FAFC', card: '#FFFFFF', border: '#D9E1EC',
    text: '#172033', textSub: '#526176', inputBg: '#FFFFFF', inputText: '#172033',
    inputBorder: '#AAB7C8', navActive: '#2563eb', sidebarText: '#334155',
    sidebarHoverBg: '#E2E8F0', sidebarHoverText: '#0F172A', sidebarBorder: '#CBD5E1',
    sidebarGroupText: '#475569', sidebarTitle: '#0F172A', sidebarIcon: '#475569',
    surface2: '#EEF2F7', surface3: '#E2E8F0',
  },
  dark: {
    bg: '#0B1120', sidebar: '#070D19', card: '#111B2E', border: '#334155',
    text: '#F1F5F9', textSub: '#B6C2D2', inputBg: '#0F172A', inputText: '#F8FAFC',
    inputBorder: '#64748B', navActive: '#2563eb', sidebarText: '#DCE6F2',
    sidebarHoverBg: '#172033', sidebarHoverText: '#FFFFFF', sidebarBorder: '#263449',
    sidebarGroupText: '#B6C2D2', sidebarTitle: '#FFFFFF', sidebarIcon: '#B6C2D2',
    surface2: '#0F172A', surface3: '#172033',
  },
  classic: {
    bg: '#F5F0E8', sidebar: '#33241B', card: '#FEFCF8', border: '#D4B896',
    text: '#2C1A0E', textSub: '#6B5140', inputBg: '#FEFCF8', inputText: '#2C1A0E',
    inputBorder: '#A88C70', navActive: '#8B4513', sidebarText: '#F1E2D3',
    sidebarHoverBg: '#5C4033', sidebarHoverText: '#FEFCF8', sidebarBorder: '#5C4033',
    sidebarGroupText: '#D0B59D', sidebarTitle: '#FEFCF8', sidebarIcon: '#D0B59D',
    surface2: '#EDE8DE', surface3: '#E4D8C8',
  },
}

/* Status tones per mode — the SINGLE canonical TypeScript source of truth.
   ThemeApplier.tsx imports this (it must not duplicate these values).
   globals.css :root / [data-theme] keeps the same values only as a pre-JS
   fallback for first paint; if a value changes here, mirror it there. */
export const STATUS_TOKENS: Record<ThemeMode, Record<string, string>> = {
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

export function applyTheme(theme: AppTheme) {
  const t = THEMES[theme.mode]
  const p = PRIMARY_COLORS[theme.primaryColor]
  const root = document.documentElement

  root.setAttribute('data-theme', theme.mode)
  root.style.colorScheme = theme.mode === 'dark' ? 'dark' : 'light'
  root.style.setProperty('--color-bg', t.bg)
  root.style.setProperty('--color-sidebar', t.sidebar)
  root.style.setProperty('--color-card', t.card)
  root.style.setProperty('--color-border', t.border)
  root.style.setProperty('--color-text', t.text)
  root.style.setProperty('--color-text-muted', t.textSub)
  root.style.setProperty('--color-text-sub', t.textSub)
  // --color-text-secondary is the canonical name used across src (~105 uses);
  // it must always be defined, or muted text silently inherits the body color.
  root.style.setProperty('--color-text-secondary', t.textSub)
  Object.entries(STATUS_TOKENS[theme.mode]).forEach(([variable, value]) =>
    root.style.setProperty(variable, value))
  root.style.setProperty('--color-input-bg', t.inputBg)
  root.style.setProperty('--color-input-text', t.inputText)
  root.style.setProperty('--color-input-border', t.inputBorder)
  root.style.setProperty('--color-nav-active', t.navActive)
  root.style.setProperty('--sidebar-text', t.sidebarText)
  root.style.setProperty('--sidebar-hover-bg', t.sidebarHoverBg)
  root.style.setProperty('--sidebar-hover-text', t.sidebarHoverText)
  root.style.setProperty('--sidebar-active-bg', t.navActive)
  root.style.setProperty('--sidebar-active-text', '#FFFFFF')
  root.style.setProperty('--sidebar-border', t.sidebarBorder)
  root.style.setProperty('--sidebar-group-text', t.sidebarGroupText)
  root.style.setProperty('--sidebar-title', t.sidebarTitle)
  root.style.setProperty('--sidebar-icon', t.sidebarIcon)
  root.style.setProperty('--surface-1', t.card)
  root.style.setProperty('--surface-2', t.surface2)
  root.style.setProperty('--surface-3', t.surface3)
  root.style.setProperty('--color-primary', p.hex)
  root.style.setProperty('--font-size-base', FONT_SIZES[theme.fontSize])

  document.body.style.fontSize = FONT_SIZES[theme.fontSize]
  document.body.style.backgroundColor = t.bg
  document.body.style.color = t.text
}

export function loadTheme(): AppTheme {
  if (typeof window === 'undefined') return DEFAULT_THEME
  try {
    const saved = localStorage.getItem('app_theme')
    if (saved) return { ...DEFAULT_THEME, ...JSON.parse(saved) }
  } catch {}
  return DEFAULT_THEME
}

export function saveTheme(theme: AppTheme) {
  localStorage.setItem('app_theme', JSON.stringify(theme))
  applyTheme(theme)
}
