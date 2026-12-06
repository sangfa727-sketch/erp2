'use client'

import { Children, Fragment, isValidElement, useMemo, useRef, useState } from 'react'
import type { CSSProperties, ReactNode, SelectHTMLAttributes } from 'react'
import { createPortal } from 'react-dom'

type ChangeEventLike = { target: { value: string } }
type Props = Omit<SelectHTMLAttributes<HTMLSelectElement>, 'onChange' | 'children'> & {
  onChange?: (event: ChangeEventLike) => void
  children?: ReactNode
  placeholder?: string
  emptyMessage?: string
}

type Option = { value: string; label: ReactNode; searchText: string; disabled: boolean }

function plainText(node: ReactNode): string {
  if (node == null || typeof node === 'boolean') return ''
  if (typeof node === 'string' || typeof node === 'number') return String(node)
  if (Array.isArray(node)) return node.map(plainText).join(' ')
  if (isValidElement(node)) return plainText((node.props as { children?: ReactNode }).children)
  return ''
}

function readOptions(children: ReactNode): Option[] {
  const result: Option[] = []
  const visit = (nodes: ReactNode) => {
    Children.forEach(nodes, child => {
      if (!isValidElement(child)) return
      if (child.type === Fragment) {
        visit((child.props as { children?: ReactNode }).children)
        return
      }
      if (child.type !== 'option') return
      const props = child.props as { value?: string | number; children?: ReactNode; disabled?: boolean }
      const label = props.children
      result.push({
        value: String(props.value ?? plainText(label)),
        label,
        searchText: plainText(label).toLocaleLowerCase(),
        disabled: !!props.disabled,
      })
    })
  }
  visit(children)
  return result
}

export default function ERPSelect({
  value,
  onChange,
  children,
  className = '',
  style,
  disabled = false,
  placeholder = 'ရွေးချယ်ပါ',
  emptyMessage = 'မတွေ့ပါ',
  'aria-label': ariaLabel,
  required,
}: Props) {
  const options = useMemo(() => readOptions(children), [children])
  const selected = options.find(option => option.value === String(value ?? ''))
  const triggerRef = useRef<HTMLButtonElement>(null)
  const [open, setOpen] = useState(false)
  const [query, setQuery] = useState('')
  const [anchor, setAnchor] = useState<{ top: number; left: number; width: number; mobile: boolean } | null>(null)
  const searchable = options.length > 8
  const filtered = useMemo(() => {
    const term = query.trim().toLocaleLowerCase()
    return term ? options.filter(option => option.searchText.includes(term)) : options
  }, [options, query])

  const openPicker = () => {
    if (disabled || !triggerRef.current) return
    const rect = triggerRef.current.getBoundingClientRect()
    const mobile = window.innerWidth < 640
    const width = Math.min(Math.max(rect.width, 280), Math.min(420, window.innerWidth - 24))
    const height = Math.min(360, window.innerHeight - 32)
    const left = mobile ? 12 : Math.max(12, Math.min(rect.left, window.innerWidth - width - 12))
    const top = rect.bottom + 8 + height > window.innerHeight
      ? Math.max(12, rect.top - height - 8)
      : rect.bottom + 8
    setAnchor({ top, left, width, mobile })
    setQuery('')
    setOpen(true)
  }

  const choose = (option: Option) => {
    if (option.disabled) return
    onChange?.({ target: { value: option.value } })
    setOpen(false)
    triggerRef.current?.focus()
  }

  return (
    <>
      <button
        ref={triggerRef}
        type="button"
        disabled={disabled}
        aria-label={ariaLabel}
        aria-required={required}
        aria-haspopup="listbox"
        aria-expanded={open}
        onClick={openPicker}
        onKeyDown={event => {
          if (event.key === 'ArrowDown' || event.key === 'Enter' || event.key === ' ') {
            event.preventDefault()
            openPicker()
          }
        }}
        className={className + ' erp-select-trigger'}
        style={style as CSSProperties}
      >
        <span className={selected && selected.value !== '' ? 'erp-select-value' : 'erp-select-placeholder'}>
          {selected?.label ?? placeholder}
        </span>
        <svg aria-hidden="true" viewBox="0 0 20 20" width="18" height="18" fill="none" stroke="currentColor" strokeWidth="1.8">
          <path d="m5 7 5 5 5-5" strokeLinecap="round" strokeLinejoin="round" />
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
            role="dialog"
            aria-label={ariaLabel || placeholder}
            className={'erp-picker-panel erp-select-panel' + (anchor.mobile ? ' erp-picker-panel-mobile' : '')}
            style={anchor.mobile
              ? { left: 12, right: 12, bottom: 'max(12px, env(safe-area-inset-bottom))', width: 'auto' }
              : { top: anchor.top, left: anchor.left, width: anchor.width }}
            onMouseDown={event => event.stopPropagation()}
            onTouchStart={event => event.stopPropagation()}
          >
            {searchable && (
              <div className="erp-select-search-wrap">
                <input
                  autoFocus
                  type="search"
                  value={query}
                  onChange={event => setQuery(event.target.value)}
                  placeholder="ရှာဖွေရန်..."
                  aria-label="ရွေးချယ်စရာများ ရှာဖွေရန်"
                  className="erp-picker-search"
                />
              </div>
            )}
            <div role="listbox" className="erp-select-options">
              {filtered.length === 0 && <p className="erp-select-empty">{emptyMessage}</p>}
              {filtered.map((option, index) => (
                <button
                  key={option.value + ':' + index}
                  type="button"
                  role="option"
                  aria-selected={String(value ?? '') === option.value}
                  disabled={option.disabled}
                  onClick={() => choose(option)}
                  className={'erp-select-option' + (String(value ?? '') === option.value ? ' is-selected' : '')}
                >
                  <span>{option.label}</span>
                  {String(value ?? '') === option.value && <span aria-hidden="true" className="erp-select-check">✓</span>}
                </button>
              ))}
            </div>
          </div>
        </div>,
        document.body
      )}
    </>
  )
}
