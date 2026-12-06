'use client'

import React from 'react'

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
  title = 'Money Flow',
}: MoneyFlowMethodPickerProps) {
  return (
    <div>
      <div className="flex items-center justify-between mb-2">
        <label className="text-xs font-semibold" style={{color:'var(--color-text-muted)'}}>{title}</label>
        <span className="text-[10px] uppercase tracking-wider text-gray-400">Payment route</span>
      </div>
      <div className="grid grid-cols-2 gap-3">
        {options.map(opt => {
          const active = value === opt.value
          return (
            <button
              key={opt.value}
              type="button"
              onClick={() => onChange(opt.value)}
              className={[
                'relative min-h-[88px] p-3 rounded-2xl border-2 text-left transition-all',
                'active:scale-[0.98] focus:outline-none focus:ring-2 focus:ring-blue-200',
                active
                  ? 'border-blue-500 bg-blue-50 shadow-sm'
                  : 'border-gray-200 bg-white hover:border-gray-300 hover:bg-gray-50',
              ].join(' ')}
            >
              {active && (
                <span className="absolute top-2 right-2 w-5 h-5 rounded-full bg-blue-600 text-white text-[11px] flex items-center justify-center">
                  ✓
                </span>
              )}
              <p className="text-xl mb-1">{opt.icon}</p>
              <p className="text-sm font-semibold" style={{color:'var(--color-text)'}}>{opt.label}</p>
              {opt.description && (
                <p className="text-[11px] leading-4 mt-0.5" style={{color:'var(--color-text-muted)'}}>{opt.description}</p>
              )}
            </button>
          )
        })}
      </div>
    </div>
  )
}

interface MoneyFlowImpactProps {
  direction: MoneyFlowDirection
  amount: number
  routeLabel: string
  accountLabel?: string
  helper?: string
}

export function MoneyFlowImpact({
  direction,
  amount,
  routeLabel,
  accountLabel,
  helper,
}: MoneyFlowImpactProps) {
  const isOut = direction === 'out'
  const amountText = Number(amount || 0).toLocaleString()

  return (
    <div className="rounded-2xl border overflow-hidden" style={{backgroundColor:'var(--color-card)',borderColor:'var(--color-border)'}}>
      <div className="px-4 py-3 flex items-center justify-between border-b border-gray-100">
        <div className="flex items-center gap-2">
          <span
            className={[
              'w-8 h-8 rounded-xl flex items-center justify-center text-base',
              isOut ? 'bg-rose-50' : 'bg-emerald-50',
            ].join(' ')}
          >
            {isOut ? '↘️' : '↗️'}
          </span>
          <div>
            <p className="text-xs font-semibold" style={{color:'var(--color-text)'}}>
              {isOut ? 'Money Out' : 'Money In'}
            </p>
            <p className="text-[10px]" style={{color:'var(--color-text-muted)'}}>Flow impact</p>
          </div>
        </div>
        <p className={['text-lg font-bold', isOut ? 'text-rose-600' : 'text-emerald-600'].join(' ')}>
          {isOut ? '-' : '+'}{amountText} Ks
        </p>
      </div>

      <div className="px-4 py-3 space-y-2 text-xs">
        <div className="flex items-center justify-between gap-4">
          <span className="" style={{color:'var(--color-text-muted)'}}>Route</span>
          <span className="font-medium text-right" style={{color:'var(--color-text)'}}>{routeLabel}</span>
        </div>
        {accountLabel && (
          <div className="flex items-center justify-between gap-4">
            <span className="" style={{color:'var(--color-text-muted)'}}>Account</span>
            <span className="font-medium text-right" style={{color:'var(--color-text)'}}>{accountLabel}</span>
          </div>
        )}
        {helper && (
          <p className="pt-1 text-[11px] leading-4" style={{color:'var(--color-text-muted)'}}>{helper}</p>
        )}
      </div>
    </div>
  )
}

interface MoneyFlowOverviewProps {
  totalBalance: number
  activeAccounts: number
}

export function MoneyFlowOverview({ totalBalance, activeAccounts }: MoneyFlowOverviewProps) {
  return (
    <div className="rounded-2xl border shadow-sm overflow-hidden" style={{backgroundColor:'var(--color-card)',borderColor:'var(--color-border)'}}>
      <div className="px-5 py-4 flex flex-col sm:flex-row sm:items-center sm:justify-between gap-3">
        <div>
          <div className="flex items-center gap-2">
            <span className="w-8 h-8 rounded-xl bg-blue-50 flex items-center justify-center">💸</span>
            <div>
              <p className="text-sm font-bold" style={{color:'var(--color-text)'}}>Money Flow</p>
              <p className="text-[11px]" style={{color:'var(--color-text-muted)'}}>Accounts used for incoming and outgoing money</p>
            </div>
          </div>
        </div>
        <div className="flex items-center gap-5 text-right">
          <div>
            <p className="text-[10px] uppercase tracking-wider text-gray-400">Available balance</p>
            <p className="text-lg font-bold" style={{color:'var(--color-text)'}}>{Number(totalBalance || 0).toLocaleString()} Ks</p>
          </div>
          <div>
            <p className="text-[10px] uppercase tracking-wider text-gray-400">Active</p>
            <p className="text-lg font-bold" style={{color:'var(--color-text)'}}>{activeAccounts}</p>
          </div>
        </div>
      </div>
      <div className="px-5 py-2.5 border-t text-[11px]" style={{backgroundColor:'var(--surface-2)',borderColor:'var(--color-border)',color:'var(--color-text-muted)'}}>
        Sales, returns, AR/AP payments and expenses can use the same account route.
      </div>
    </div>
  )
}
