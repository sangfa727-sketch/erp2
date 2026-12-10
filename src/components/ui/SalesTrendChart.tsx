'use client'

export interface TrendPoint {
  label: string
  value: number
}

const W = 600
const H = 180
const PAD_X = 8
const PAD_TOP = 14
const PAD_BOTTOM = 26

function fmt(n: number): string {
  if (n >= 1000000) return `${(n / 1000000).toFixed(1)}M`
  if (n >= 1000) return `${(n / 1000).toFixed(0)}K`
  return String(Math.round(n))
}

/** Lightweight dependency-free SVG area chart (no chart library, no extra bundle). */
export default function SalesTrendChart({ data, ariaLabel }: { data: TrendPoint[]; ariaLabel: string }) {
  const values = data.map(d => d.value)
  const max = Math.max(...values, 1)
  const total = values.reduce((s, v) => s + v, 0)
  if (data.length === 0 || total <= 0) return null

  const x = (i: number) => PAD_X + (i / Math.max(data.length - 1, 1)) * (W - PAD_X * 2)
  const y = (v: number) => PAD_TOP + (1 - v / max) * (H - PAD_TOP - PAD_BOTTOM)
  const line = data.map((d, i) => `${i === 0 ? 'M' : 'L'}${x(i).toFixed(1)},${y(d.value).toFixed(1)}`).join(' ')
  const area = `${line} L${x(data.length - 1).toFixed(1)},${H - PAD_BOTTOM} L${x(0).toFixed(1)},${H - PAD_BOTTOM} Z`
  // Keep at most ~7 x labels so they never overlap on mobile.
  const labelStep = Math.max(1, Math.ceil(data.length / 7))

  return (
    <svg
      role="img"
      aria-label={ariaLabel}
      viewBox={`0 0 ${W} ${H}`}
      preserveAspectRatio="none"
      className="h-44 w-full"
    >
      <defs>
        <linearGradient id="dash-trend-fill" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stopColor="var(--color-primary)" stopOpacity="0.18" />
          <stop offset="100%" stopColor="var(--color-primary)" stopOpacity="0" />
        </linearGradient>
      </defs>
      {[0, 0.5, 1].map(frac => (
        <g key={frac}>
          <line
            x1={PAD_X} x2={W - PAD_X}
            y1={y(max * frac)} y2={y(max * frac)}
            stroke="var(--color-border)" strokeWidth="1" strokeDasharray={frac === 0 ? '' : '3 4'}
          />
          <text
            x={W - PAD_X} y={y(max * frac) - 4}
            textAnchor="end" fontSize="10"
            fill="var(--color-text-secondary)"
          >
            {fmt(max * frac)}
          </text>
        </g>
      ))}
      <path d={area} fill="url(#dash-trend-fill)" />
      <path d={line} fill="none" stroke="var(--color-primary)" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" />
      {data.map((d, i) => (
        <circle key={i} cx={x(i)} cy={y(d.value)} r={i === data.length - 1 ? 3.5 : 2.5} fill="var(--color-primary)" stroke="var(--color-card)" strokeWidth="1" />
      ))}
      {data.map((d, i) =>
        i % labelStep === 0 || i === data.length - 1 ? (
          <text
            key={i} x={x(i)} y={H - 8}
            textAnchor="middle" fontSize="10"
            fill="var(--color-text-secondary)"
          >
            {d.label}
          </text>
        ) : null,
      )}
    </svg>
  )
}
