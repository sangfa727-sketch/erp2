'use client'

import React from 'react'
import { useI18n } from '@/lib/i18n'
import { Landmark, WalletCards } from 'lucide-react'

export type MoneyFlowDirection = 'in' | 'out'

export interface MoneyFlowOption {
  value: string
  icon: React.ReactNode
  label: string
  description?: string
}

interface MoneyFlowMethodPickerProps {
  value: string
  onChange: (value: string) => void
  options: MoneyFlowOption[]
  title?: string
}

export function MoneyFlowMethodPicker({
  value,
  onChange,
  options,
  title,
}: MoneyFlowMethodPickerProps) {
  return (
    <fieldset className="min-w-0">
      {title && <legend className="text-xs font-semibold mb-2 text-ink-muted">{title}</legend>}
      <div className="grid grid-cols-2 gap-2 sm:gap-3">
        {options.map(opt => {
          const active = value === opt.value
          return (
            <button
              key={opt.value}
              type="button"
              onClick={() => onChange(opt.value)}
              aria-pressed={active}
              className={`relative min-h-[48px] px-3 py-2 rounded-xl border text-left transition-colors duration-150 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[var(--color-primary)] focus-visible:ring-offset-2 text-ink ${active ? 'bg-surface-2 border-primary' : 'bg-surface-1 border-line'}`}
            >
              <span className="flex items-center gap-2 text-sm font-semibold pr-5"><span aria-hidden="true">{opt.icon}</span><span>{opt.label}</span></span>
              {opt.description && (
                <span className="block text-xs leading-4 mt-0.5 text-ink-muted">{opt.description}</span>
              )}
              {active && (
                <span aria-hidden="true" className="absolute top-3 right-3 w-2 h-2 rounded-full bg-[var(--color-primary)]" />
              )}
            </button>
          )
        })}
      </div>
    </fieldset>
  )
}

interface MoneyFlowImpactProps {
  direction: MoneyFlowDirection
  amount: number
  routeLabel: string
  accountLabel?: string
  helper?: string
  summaryTitle?: string
  summarySubtitle?: string
  methodLabel?: string
  accountCaption?: string
  ariaLabel?: string
}

export function MoneyFlowImpact({
  direction,
  amount,
  routeLabel,
  accountLabel,
  helper,
  summaryTitle,
  summarySubtitle,
  methodLabel,
  accountCaption,
  ariaLabel,
}: MoneyFlowImpactProps) {
  const { t } = useI18n()
  const tr = t as any
  const isOut = direction === 'out'
  const amountText = Number(amount || 0).toLocaleString()

  return (
    <section className="rounded-xl border overflow-hidden bg-surface-1 border-line" aria-label={ariaLabel || tr.money_payment_impact}>
      <div className="px-4 py-3 flex items-center justify-between gap-3 border-b border-line">
        <div className="min-w-0">
          <p className="text-xs font-semibold text-[var(--color-text)]">
            {summaryTitle || (isOut ? tr.money_out : tr.money_in)}
          </p>
          <p className="text-xs text-ink-muted">{summarySubtitle || tr.money_account_impact}</p>
        </div>
        <p className={['text-base sm:text-lg font-bold tabular-nums whitespace-nowrap', isOut ? 'text-danger' : 'text-success'].join(' ')}>
          {isOut ? '−' : '+'}{amountText} Ks
        </p>
      </div>

      <div className="px-4 py-3 space-y-2 text-xs">
        <div className="flex items-start justify-between gap-4">
          <span className="text-ink-muted">{methodLabel || tr.money_payment_method}</span>
          <span className="font-medium text-right text-[var(--color-text)]">{routeLabel}</span>
        </div>
        {accountLabel && (
          <div className="flex items-start justify-between gap-4">
            <span className="text-ink-muted">{accountCaption || tr.money_account_caption}</span>
            <span className="font-medium text-right break-words text-[var(--color-text)]">{accountLabel}</span>
          </div>
        )}
        {helper && (
          <p className="pt-1 text-xs leading-4 text-ink-muted">{helper}</p>
        )}
      </div>
    </section>
  )
}

interface MoneyFlowOverviewProps {
  totalBalance: number
  activeAccounts: number
}

export function MoneyFlowOverview({ totalBalance, activeAccounts }: MoneyFlowOverviewProps) {
  const { t } = useI18n()
  const tr = t as any
  return (
    <section className="erp-record-page erp-record-section" aria-label={tr.money_flow_title}>
      <div className="erp-record-section-header erp-record-section-header--info">
        <div className="flex items-center gap-3 min-w-0">
          <span className="erp-record-avatar" aria-hidden="true"><WalletCards className="w-5 h-5" /></span>
          <div className="min-w-0">
            <p className="erp-record-section-title">{tr.money_flow_title}</p>
            <p className="erp-record-section-desc">{tr.money_flow_description}</p>
          </div>
        </div>
        <span className="erp-record-pill erp-record-pill--info"><Landmark className="w-3.5 h-3.5" aria-hidden="true" />{activeAccounts} {tr.money_flow_active}</span>
      </div>
      <div className="grid grid-cols-1 sm:grid-cols-2 gap-3 p-3 sm:p-4 bg-[color-mix(in_srgb,var(--surface-2)_52%,var(--surface-1))]">
        <div className="erp-record-summary-card !mb-0">
          <p className="erp-record-summary-label">{tr.money_flow_available}</p>
          <p className="erp-record-summary-value !text-2xl">{Number(totalBalance || 0).toLocaleString()} Ks</p>
        </div>
        <div className="erp-record-summary-card !mb-0">
          <p className="erp-record-summary-label">{tr.money_flow_active}</p>
          <p className="erp-record-summary-value !text-2xl">{activeAccounts}</p>
        </div>
      </div>
      <div className="px-4 sm:px-5 py-3 border-t border-line text-xs leading-5 bg-surface-2 text-ink-muted">
        {tr.money_flow_footer}
      </div>
    </section>
  )
}
