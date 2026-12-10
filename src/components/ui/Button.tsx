'use client'
import { forwardRef, type ButtonHTMLAttributes } from 'react'

export type ButtonVariant = 'primary' | 'secondary' | 'ghost' | 'danger'
export type ButtonSize = 'sm' | 'md' | 'lg'

export interface ButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: ButtonVariant
  size?: ButtonSize
}

const VARIANTS: Record<ButtonVariant, string> = {
  primary: 'text-white shadow-sm',
  secondary: 'border',
  ghost: 'hover:bg-[var(--surface-2)]',
  danger: 'text-white shadow-sm',
}

const SIZES: Record<ButtonSize, string> = {
  sm: 'min-h-[36px] px-3 py-1.5 text-xs',
  md: 'min-h-[44px] px-4 py-2.5 text-sm',
  lg: 'min-h-[52px] px-5 py-3 text-sm',
}

/**
 * Shared ERP button (P1 design system). All primary actions go through this
 * instead of copy-pasted `bg-blue-600` classes, so the accent, touch target
 * (44px) and motion stay consistent. Colors resolve through theme CSS vars,
 * so the button is dark/classic-safe.
 */
const Button = forwardRef<HTMLButtonElement, ButtonProps>(function Button(
  { variant = 'primary', size = 'md', className = '', type = 'button', style, ...props },
  ref,
) {
  const variantStyle: Record<ButtonVariant, React.CSSProperties> = {
    primary: { background: 'var(--color-primary)', color: '#FFFFFF' },
    secondary: {
      background: 'var(--surface-1)',
      borderColor: 'var(--color-border)',
      color: 'var(--color-text)',
    },
    ghost: { background: 'transparent', color: 'var(--color-text)' },
    danger: { background: 'var(--color-danger)', color: '#FFFFFF' },
  }
  return (
    <button
      ref={ref}
      type={type}
      style={{ ...variantStyle[variant], ...style }}
      className={`inline-flex items-center justify-center gap-2 rounded-xl font-semibold transition-all duration-micro ease-erp hover:brightness-110 active:scale-[0.98] disabled:opacity-50 disabled:pointer-events-none focus-visible:outline-2 focus-visible:outline-[var(--color-primary)] ${VARIANTS[variant]} ${SIZES[size]} ${className}`}
      {...props}
    />
  )
})

export default Button
