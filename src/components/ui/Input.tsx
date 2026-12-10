'use client'
import { forwardRef, type InputHTMLAttributes } from 'react'

export interface InputProps extends InputHTMLAttributes<HTMLInputElement> {
  label?: string
  error?: string
  hint?: string
}

/**
 * Shared ERP input (P1 design system): 44px touch target, theme-var colors,
 * visible focus ring, and a 12px+ error/hint line (never 11px).
 */
const Input = forwardRef<HTMLInputElement, InputProps>(function Input(
  { label, error, hint, id, className = '', style, ...props },
  ref,
) {
  const inputId = id || props.name
  return (
    <label htmlFor={inputId} className="block">
      {label && (
        <span className="mb-1.5 block text-sm font-semibold" style={{ color: 'var(--color-text)' }}>
          {label}
        </span>
      )}
      <input
        ref={ref}
        id={inputId}
        aria-invalid={!!error}
        aria-describedby={error ? `${inputId}-error` : hint ? `${inputId}-hint` : undefined}
        style={{
          background: 'var(--color-input-bg)',
          color: 'var(--color-input-text)',
          border: error ? '1px solid var(--color-danger)' : '1px solid var(--color-input-border)',
          ...style,
        }}
        className={`w-full min-h-[44px] rounded-xl px-3.5 text-sm outline-none transition-all duration-micro ease-erp focus:border-[var(--color-primary)] focus:ring-2 focus:ring-[var(--focus-ring)] disabled:opacity-50 ${className}`}
        {...props}
      />
      {error && (
        <span id={`${inputId}-error`} role="alert" className="mt-1 block text-xs font-medium" style={{ color: 'var(--color-danger)' }}>
          {error}
        </span>
      )}
      {!error && hint && (
        <span id={`${inputId}-hint`} className="mt-1 block text-xs" style={{ color: 'var(--color-text-secondary)' }}>
          {hint}
        </span>
      )}
    </label>
  )
})

export default Input
