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
  small:  '13px',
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
    inputBorder: '#AAB7C8', navActive: '#0D9488', sidebarText: '#334155',
    sidebarHoverBg: '#E2E8F0', sidebarHoverText: '#0F172A', sidebarBorder: '#CBD5E1',
    sidebarGroupText: '#475569', sidebarTitle: '#0F172A', sidebarIcon: '#475569',
    surface2: '#EEF2F7', surface3: '#E2E8F0',
  },
  dark: {
    bg: '#0B1120', sidebar: '#070D19', card: '#111B2E', border: '#334155',
    text: '#F1F5F9', textSub: '#B6C2D2', inputBg: '#0F172A', inputText: '#F8FAFC',
    inputBorder: '#64748B', navActive: '#0D9488', sidebarText: '#DCE6F2',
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
