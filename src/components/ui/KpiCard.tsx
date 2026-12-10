'use client'
import Link from 'next/link'
import { ArrowDownRight, ArrowUpRight, Minus, type LucideIcon } from 'lucide-react'

export type KpiTone = 'success' | 'info' | 'warning' | 'danger' | 'accent' | 'neutral'

const TONE_VARS: Record<KpiTone, { color: string; bg: string }> = {
  success: { color: 'var(--color-success)', bg: 'var(--color-success-bg)' },
  info: { color: 'var(--color-info)', bg: 'var(--color-info-bg)' },
  warning: { color: 'var(--color-warning)', bg: 'var(--color-warning-bg)' },
  danger: { color: 'var(--color-danger)', bg: 'var(--color-danger-bg)' },
  accent: { color: 'var(--color-primary)', bg: 'var(--color-info-bg)' },
  neutral: { color: 'var(--color-text-secondary)', bg: 'var(--surface-2)' },
}

export interface KpiCardProps {
  label: string
  value: string
  sub: string
  href: string
  icon: LucideIcon
  tone?: KpiTone
  /** Percent change vs the previous period (e.g. 12.5 or -4). Null hides it. */
  delta?: number | null
  /** Text shown instead of a percentage when there is no previous baseline
      (e.g. "New") — a fake +100% would be misleading. */
  deltaText?: string
  deltaLabel?: string
  /** True when the direction is good (for expenses a negative delta is good). */
  deltaGood?: boolean
  /** Lightweight sparkline values (oldest → newest). */
  sparkline?: number[]
}

/** Shared dashboard KPI card: icon + value + delta + sparkline, all theme-var driven (dark-safe). */
export default function KpiCard({
  label, value, sub, href, icon: Icon, tone = 'neutral',
  delta = null, deltaText, deltaLabel, deltaGood, sparkline,
}: KpiCardProps) {
  const toneVars = TONE_VARS[tone]
  const showDelta = typeof delta === 'number' && Number.isFinite(delta)
  const showDeltaText = !showDelta && typeof deltaText === 'string' && deltaText.length > 0
  const good = deltaGood ?? (showDelta ? (delta as number) >= 0 : true)
  const DeltaIcon = !showDelta ? Minus : (delta as number) > 0 ? ArrowUpRight : (delta as number) < 0 ? ArrowDownRight : Minus

  let sparkPath = ''
  let sparkArea = ''
  if (sparkline && sparkline.length > 1) {
    const max = Math.max(...sparkline, 1)
    const min = Math.min(...sparkline, 0)
    const span = max - min || 1
    const pts = sparkline.map((v, i) => {
      const x = (i / (sparkline.length - 1)) * 100
      const y = 26 - ((v - min) / span) * 22
      return [x, y] as const
    })
    sparkPath = pts.map(([x, y], i) => `${i === 0 ? 'M' : 'L'}${x.toFixed(1)},${y.toFixed(1)}`).join(' ')
    sparkArea = `${sparkPath} L100,28 L0,28 Z`
  }

  return (
    <Link
      href={href}
      className="material-control rounded-xl p-3.5 md:p-4 block transition-transform duration-150 hover:-translate-y-0.5"
      style={{ background: 'var(--surface-1)', borderColor: 'var(--color-border)' }}
    >
      <div className="flex items-start justify-between gap-2">
        <div className="text-xs font-semibold uppercase tracking-wide" style={{ color: 'var(--color-text-secondary)' }}>
          {label}
        </div>
        <span
          aria-hidden="true"
          className="flex h-9 w-9 shrink-0 items-center justify-center rounded-lg"
          style={{ background: toneVars.bg, color: toneVars.color }}
        >
          <Icon size={18} strokeWidth={2} aria-hidden="true" />
        </span>
      </div>
      <div className="mt-1 text-lg md:text-xl font-bold truncate" style={{ color: 'var(--color-text)' }}>
        {value}
      </div>
      <div className="mt-0.5 flex items-center justify-between gap-2">
        <div className="text-xs truncate" style={{ color: 'var(--color-text-secondary)' }}>{sub}</div>
        {(showDelta || showDeltaText) && (
          <span
            className="inline-flex shrink-0 items-center gap-0.5 rounded-full px-1.5 py-0.5 text-xs font-semibold"
            style={{
              background: good ? 'var(--color-success-bg)' : 'var(--color-danger-bg)',
              color: good ? 'var(--color-success)' : 'var(--color-danger)',
            }}
            title={deltaLabel}
          >
            {showDelta && <DeltaIcon size={12} aria-hidden="true" />}
            {showDelta ? `${(delta as number) > 0 ? '+' : ''}${(delta as number).toFixed(1)}%` : deltaText}
          </span>
        )}
      </div>
      {sparkPath && (
        <svg
          aria-hidden="true"
          viewBox="0 0 100 28"
          preserveAspectRatio="none"
          className="mt-2 h-7 w-full"
        >
          <path d={sparkArea} fill={toneVars.color} fillOpacity={0.1} />
          <path d={sparkPath} fill="none" stroke={toneVars.color} strokeWidth={1.5} strokeLinecap="round" />
        </svg>
      )}
    </Link>
  )
}
