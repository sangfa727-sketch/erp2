import type { ReactNode } from 'react'

export interface CardProps {
  children: ReactNode
  className?: string
  /** Toggles the hover lift used for tappable cards. */
  interactive?: boolean
  style?: React.CSSProperties
}

/** Shared ERP card (P1 design system): one surface, border, radius and shadow. */
export default function Card({ children, className = '', interactive = false, style }: CardProps) {
  return (
    <div
      style={{ background: 'var(--color-card)', border: '1px solid var(--color-border)', boxShadow: 'var(--shadow-md)', ...style }}
      className={`rounded-2xl overflow-hidden ${interactive ? 'transition-all duration-micro ease-erp hover:-translate-y-0.5 hover:shadow-lg' : ''} ${className}`}
    >
      {children}
    </div>
  )
}

export function CardHeader({ children, className = '' }: { children: ReactNode; className?: string }) {
  return (
    <div
      style={{ background: 'var(--color-bg)', borderBottom: '1px solid var(--color-border)' }}
      className={`p-4 ${className}`}
    >
      {children}
    </div>
  )
}

export function CardBody({ children, className = '' }: { children: ReactNode; className?: string }) {
  return <div className={`p-4 ${className}`}>{children}</div>
}
