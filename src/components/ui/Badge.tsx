import type { ReactNode } from 'react'

export type BadgeTone = 'success' | 'warning' | 'danger' | 'info' | 'neutral' | 'accent'

const TONES: Record<BadgeTone, { bg: string; border: string; color: string }> = {
  success: { bg: 'bg-success-bg', border: 'border-success-border', color: 'text-success' },
  warning: { bg: 'bg-warning-bg', border: 'border-warning-border', color: 'text-warning' },
  danger: { bg: 'bg-danger-bg', border: 'border-danger-border', color: 'text-danger' },
  info: { bg: 'bg-info-bg', border: 'border-info-border', color: 'text-info' },
  neutral: { bg: 'bg-surface-2', border: 'border-line', color: 'text-ink-secondary' },
  accent: { bg: 'bg-info-bg', border: 'border-info-border', color: 'text-primary' },
}

/** Shared ERP badge (P1 design system): status tones from the token system. */
export default function Badge({ tone = 'neutral', children, className = '' }: {
  tone?: BadgeTone
  children: ReactNode
  className?: string
}) {
  const t = TONES[tone]
  return (
    <span
      className={`inline-flex items-center gap-1 rounded-full px-3 py-1 text-xs font-semibold whitespace-nowrap border ${t.bg} ${t.border} ${t.color} ${className}`}
    >
      {children}
    </span>
  )
}
