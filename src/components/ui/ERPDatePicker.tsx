'use client'

import { useEffect, useMemo, useRef, useState } from 'react'
import type { CSSProperties } from 'react'
import { createPortal } from 'react-dom'
import { useI18n } from '@/lib/i18n'

type PickerMode = 'date' | 'month'
type Props = {
  value: string
  onChange: (event: { target: { value: string } }) => void
  mode?: PickerMode
  className?: string
  style?: CSSProperties
  placeholder?: string
  disabled?: boolean
  min?: string
  max?: string
  clearable?: boolean
  'aria-label'?: string
}

function parseValue(value: string, mode: PickerMode): Date | null {
  const match = mode === 'month' ? /^(\d{4})-(\d{2})$/.exec(value || '') : /^(\d{4})-(\d{2})-(\d{2})$/.exec(value || '')
  if (!match) return null
  const year = Number(match[1])
  const month = Number(match[2]) - 1
  const day = mode === 'month' ? 1 : Number(match[3])
  const date = new Date(year, month, day)
  return date.getFullYear() === year && date.getMonth() === month && date.getDate() === day ? date : null
}

function toValue(date: Date, mode: PickerMode) {
  const year = date.getFullYear()
  const month = String(date.getMonth() + 1).padStart(2, '0')
  if (mode === 'month') return year + '-' + month
  return year + '-' + month + '-' + String(date.getDate()).padStart(2, '0')
}

export default function ERPDatePicker({
  value,
  onChange,
  mode = 'date',
  className = '',
  style,
  placeholder,
  disabled = false,
  min,
  max,
  clearable = false,
  'aria-label': ariaLabel,
}: Props) {
  const { lang } = useI18n()
  const locale = lang === 'my' ? 'my-MM' : lang === 'th' ? 'th-TH' : 'en-GB'
  const triggerRef = useRef<HTMLButtonElement>(null)
  const panelRef = useRef<HTMLDivElement>(null)
  const [open, setOpen] = useState(false)
  const [viewMonth, setViewMonth] = useState(() => parseValue(value, mode) || new Date())
  const [anchor, setAnchor] = useState<{ top: number; left: number; width: number; mobile: boolean } | null>(null)

  const selectedDate = parseValue(value, mode)
  const displayValue = selectedDate
    ? new Intl.DateTimeFormat(locale, mode === 'month'
      ? { month: 'long', year: 'numeric' }
      : { day: '2-digit', month: 'short', year: 'numeric' }).format(selectedDate)
    : ''

  const labels = lang === 'my'
    ? { today: 'ယနေ့', clear: 'ဖျက်ရန်', previous: 'ယခင်လ', next: 'နောက်လ', chooseMonth: 'လ ရွေးရန်', selectDate: 'ရက်စွဲရွေးရန်', selectMonth: 'လ ရွေးရန်' }
    : lang === 'th'
      ? { today: 'วันนี้', clear: 'ล้าง', previous: 'เดือนก่อน', next: 'เดือนถัดไป', chooseMonth: 'เลือกเดือน', selectDate: 'เลือกวันที่', selectMonth: 'เลือกเดือน' }
      : { today: 'Today', clear: 'Clear', previous: 'Previous month', next: 'Next month', chooseMonth: 'Choose month', selectDate: 'Select date', selectMonth: 'Select month' }

  const weekdays = useMemo(() => Array.from({ length: 7 }, (_, index) =>
    new Intl.DateTimeFormat(locale, { weekday: 'short' }).format(new Date(2024, 0, index + 1))
  ), [locale])

  const calendarDays = useMemo(() => {
    const first = new Date(viewMonth.getFullYear(), viewMonth.getMonth(), 1)
    const offset = (first.getDay() + 6) % 7
    const start = new Date(first.getFullYear(), first.getMonth(), 1 - offset)
    return Array.from({ length: 42 }, (_, index) =>
      new Date(start.getFullYear(), start.getMonth(), start.getDate() + index)
    )
  }, [viewMonth])

  const openPicker = () => {
    if (disabled || !triggerRef.current) return
    const rect = triggerRef.current.getBoundingClientRect()
    const mobile = window.innerWidth < 640
    const width = Math.min(340, window.innerWidth - 24)
    const height = mode === 'month' ? 330 : 390
    const left = mobile ? 12 : Math.max(12, Math.min(rect.left, window.innerWidth - width - 12))
    const top = rect.bottom + 8 + height > window.innerHeight
      ? Math.max(12, rect.top - height - 8)
      : rect.bottom + 8
    setAnchor({ top, left, width, mobile })
    setViewMonth(selectedDate || new Date())
    setOpen(true)
  }

  useEffect(() => {
    if (!open) return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') {
        event.preventDefault()
        setOpen(false)
        triggerRef.current?.focus()
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [open])

  const selectDate = (date: Date) => {
    const next = toValue(date, mode)
    if ((min && next < min) || (max && next > max)) return
    onChange({ target: { value: next } })
    setOpen(false)
    triggerRef.current?.focus()
  }

  const moveMonth = (amount: number) => setViewMonth(current =>
    new Date(current.getFullYear(), current.getMonth() + amount, 1)
  )

  const monthNames = useMemo(() => Array.from({ length: 12 }, (_, index) =>
    new Intl.DateTimeFormat(locale, { month: 'short' }).format(new Date(2024, index, 1))
  ), [locale])

  return (
    <>
      <button
        ref={triggerRef}
        type="button"
        disabled={disabled}
        aria-label={ariaLabel || placeholder || (mode === 'month' ? labels.chooseMonth : labels.today)}
        aria-haspopup="dialog"
        aria-expanded={open}
        onClick={openPicker}
        className={className + ' erp-date-trigger'}
        style={style}
      >
        <span className={displayValue ? 'erp-date-value' : 'erp-date-placeholder'}>
          {displayValue || placeholder || (mode === 'month' ? labels.selectMonth : labels.selectDate)}
        </span>
        <svg aria-hidden="true" viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" strokeWidth="1.8">
          {mode === 'month'
            ? <><rect x="3" y="5" width="18" height="16" rx="2" /><path d="M8 3v4M16 3v4M3 10h18" /></>
            : <><rect x="3" y="5" width="18" height="16" rx="2" /><path d="M8 3v4M16 3v4M3 10h18M8 14h.01M12 14h.01M16 14h.01M8 17h.01M12 17h.01" /></>}
        </svg>
      </button>

      {open && anchor && typeof document !== 'undefined' && createPortal(
        <div
          className="erp-picker-overlay"
          style={{
            background: anchor.mobile ? 'rgba(15, 23, 42, .24)' : 'transparent',
            backdropFilter: anchor.mobile ? 'blur(2px)' : 'none',
          }}
          onMouseDown={() => setOpen(false)}
          onTouchStart={event => {
            if (event.target === event.currentTarget) setOpen(false)
          }}
        >
          <div
            ref={panelRef}
            role="dialog"
            aria-label={mode === 'month' ? labels.chooseMonth : 'Calendar'}
            className={'erp-picker-panel' + (anchor.mobile ? ' erp-picker-panel-mobile' : '')}
            style={anchor.mobile
              ? { left: 12, right: 12, bottom: 'max(12px, env(safe-area-inset-bottom))', width: 'auto' }
              : { top: anchor.top, left: anchor.left, width: Math.max(anchor.width, 300) }}
            onMouseDown={event => event.stopPropagation()}
            onTouchStart={event => event.stopPropagation()}
          >
            <div className="erp-picker-header">
              <button type="button" className="erp-picker-nav" aria-label={labels.previous} onClick={() => moveMonth(mode === 'month' ? -12 : -1)}>‹</button>
              <div className="erp-picker-title">
                {new Intl.DateTimeFormat(locale, { month: 'long', year: 'numeric' }).format(viewMonth)}
              </div>
              <button type="button" className="erp-picker-nav" aria-label={labels.next} onClick={() => moveMonth(mode === 'month' ? 12 : 1)}>›</button>
            </div>

            {mode === 'month' ? (
              <div className="erp-picker-month-grid">
                {monthNames.map((name, index) => {
                  const date = new Date(viewMonth.getFullYear(), index, 1)
                  const next = toValue(date, 'month')
                  const active = value === next
                  const unavailable = (!!min && next < min.slice(0, 7)) || (!!max && next > max.slice(0, 7))
                  return (
                    <button
                      key={name}
                      type="button"
                      disabled={unavailable}
                      aria-pressed={active}
                      className={'erp-picker-day erp-picker-month' + (active ? ' is-selected' : '')}
                      onClick={() => selectDate(date)}
                    >
                      {name}
                    </button>
                  )
                })}
              </div>
            ) : (
              <>
                <div className="erp-picker-weekdays">
                  {weekdays.map((day, index) => <span key={index}>{day}</span>)}
                </div>
                <div className="erp-picker-day-grid">
                  {calendarDays.map((date, index) => {
                    const next = toValue(date, 'date')
                    const inMonth = date.getMonth() === viewMonth.getMonth()
                    const active = value === next
                    const today = toValue(new Date(), 'date') === next
                    const unavailable = (!!min && next < min) || (!!max && next > max)
                    return (
                      <button
                        key={index}
                        type="button"
                        disabled={unavailable}
                        aria-label={new Intl.DateTimeFormat(locale, { dateStyle: 'full' }).format(date)}
                        aria-pressed={active}
                        aria-current={today ? 'date' : undefined}
                        className={'erp-picker-day' + (active ? ' is-selected' : '') + (today ? ' is-today' : '') + (!inMonth ? ' is-outside' : '')}
                        onClick={() => selectDate(date)}
                      >
                        {new Intl.NumberFormat(locale, { useGrouping: false }).format(date.getDate())}
                      </button>
                    )
                  })}
                </div>
              </>
            )}

            <div className="erp-picker-footer">
              {clearable && value
                ? <button type="button" className="erp-picker-text-button" onClick={() => { onChange({ target: { value: '' } }); setOpen(false) }}>{labels.clear}</button>
                : <span />}
              <button type="button" className="erp-picker-text-button" onClick={() => selectDate(new Date())}>{labels.today}</button>
            </div>
          </div>
        </div>,
        document.body
      )}
    </>
  )
}
