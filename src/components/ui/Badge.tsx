import type { ReactNode } from 'react'

export type BadgeTone = 'success' | 'warning' | 'danger' | 'info' | 'neutral' | 'accent'

const TONES: Record<BadgeTone, { bg: string; border: string; color: string }> = {
  success: { bg: 'var(--color-success-bg)', border: 'var(--color-success-border)', color: 'var(--color-success)' },
  warning: { bg: 'var(--color-warning-bg)', border: 'var(--color-warning-border)', color: 'var(--color-warning)' },
  danger: { bg: 'var(--color-danger-bg)', border: 'var(--color-danger-border)', color: 'var(--color-danger)' },
  info: { bg: 'var(--color-info-bg)', border: 'var(--color-info-border)', color: 'var(--color-info)' },
  neutral: { bg: 'var(--surface-2)', border: 'var(--color-border)', color: 'var(--color-text-secondary)' },
  accent: { bg: 'var(--color-info-bg)', border: 'var(--color-info-border)', color: 'var(--color-primary)' },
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
      style={{ background: t.bg, border: `1px solid ${t.border}`, color: t.color }}
      className={`inline-flex items-center gap-1 rounded-full px-3 py-1 text-xs font-semibold whitespace-nowrap ${className}`}
    >
      {children}
    </span>
  )
}
