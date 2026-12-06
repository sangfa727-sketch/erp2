'use client'

import React from 'react'
import { useI18n } from '@/lib/i18n'

export type MoneyFlowDirection = 'in' | 'out'

export interface MoneyFlowOption {
  value: string
  icon: string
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
      {title && <legend className="text-xs font-semibold mb-2" style={{color:'var(--color-text-muted)'}}>{title}</legend>}
      <div className="grid grid-cols-2 gap-2 sm:gap-3">
        {options.map(opt => {
          const active = value === opt.value
          return (
            <button
              key={opt.value}
              type="button"
              onClick={() => onChange(opt.value)}
              aria-pressed={active}
              className="relative min-h-[48px] px-3 py-2 rounded-xl border text-left transition-colors duration-150 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-blue-500 focus-visible:ring-offset-2"
              style={{
                backgroundColor: active ? 'var(--surface-2)' : 'var(--color-card)',
                color: 'var(--color-text)',
                borderColor: active ? 'var(--color-primary)' : 'var(--color-border)',
              }}
            >
              <span className="flex items-center gap-2 text-sm font-semibold pr-5"><span aria-hidden="true">{opt.icon}</span><span>{opt.label}</span></span>
              {opt.description && (
                <span className="block text-[10px] leading-4 mt-0.5" style={{color:'var(--color-text-muted)'}}>{opt.description}</span>
              )}
              {active && (
                <span aria-hidden="true" className="absolute top-3 right-3 w-2 h-2 rounded-full" style={{backgroundColor:'var(--color-primary)'}} />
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
    <section className="rounded-xl border overflow-hidden" style={{backgroundColor:'var(--color-card)',borderColor:'var(--color-border)'}} aria-label={ariaLabel || tr.money_payment_impact}>
      <div className="px-4 py-3 flex items-center justify-between gap-3 border-b" style={{borderColor:'var(--color-border)'}}>
        <div className="min-w-0">
          <p className="text-xs font-semibold" style={{color:'var(--color-text)'}}>
            {summaryTitle || (isOut ? tr.money_out : tr.money_in)}
          </p>
          <p className="text-[10px]" style={{color:'var(--color-text-muted)'}}>{summarySubtitle || tr.money_account_impact}</p>
        </div>
        <p className={['text-base sm:text-lg font-bold tabular-nums whitespace-nowrap', isOut ? 'text-rose-600' : 'text-emerald-600'].join(' ')}>
          {isOut ? '−' : '+'}{amountText} Ks
        </p>
      </div>

      <div className="px-4 py-3 space-y-2 text-xs">
        <div className="flex items-start justify-between gap-4">
          <span style={{color:'var(--color-text-muted)'}}>{methodLabel || tr.money_payment_method}</span>
          <span className="font-medium text-right" style={{color:'var(--color-text)'}}>{routeLabel}</span>
        </div>
        {accountLabel && (
          <div className="flex items-start justify-between gap-4">
            <span style={{color:'var(--color-text-muted)'}}>{accountCaption || tr.money_account_caption}</span>
            <span className="font-medium text-right break-words" style={{color:'var(--color-text)'}}>{accountLabel}</span>
          </div>
        )}
        {helper && (
          <p className="pt-1 text-[11px] leading-4" style={{color:'var(--color-text-muted)'}}>{helper}</p>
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
    <section className="rounded-xl border shadow-sm overflow-hidden" style={{backgroundColor:'var(--color-card)',borderColor:'var(--color-border)'}}>
      <div className="px-4 sm:px-5 py-4 flex flex-col sm:flex-row sm:items-center sm:justify-between gap-3">
        <div className="min-w-0">
          <p className="text-sm font-bold" style={{color:'var(--color-text)'}}>{tr.money_flow_title}</p>
          <p className="text-[11px] mt-1" style={{color:'var(--color-text-muted)'}}>{tr.money_flow_description}</p>
        </div>
        <div className="grid grid-cols-2 gap-4 sm:gap-5 text-left sm:text-right">
          <div>
            <p className="text-[10px] uppercase tracking-wider" style={{color:'var(--color-text-muted)'}}>{tr.money_flow_available}</p>
            <p className="text-base sm:text-lg font-bold tabular-nums" style={{color:'var(--color-text)'}}>{Number(totalBalance || 0).toLocaleString()} Ks</p>
          </div>
          <div>
            <p className="text-[10px] uppercase tracking-wider" style={{color:'var(--color-text-muted)'}}>{tr.money_flow_active}</p>
            <p className="text-base sm:text-lg font-bold tabular-nums" style={{color:'var(--color-text)'}}>{activeAccounts}</p>
          </div>
        </div>
      </div>
      <div className="px-4 sm:px-5 py-2.5 border-t text-[11px] leading-5" style={{backgroundColor:'var(--surface-2)',borderColor:'var(--color-border)',color:'var(--color-text-muted)'}}>
        Sales, returns, receivables, payables and expenses use the selected account route.
      </div>
    </section>
  )
}
