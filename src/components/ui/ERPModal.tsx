'use client'

import { useEffect, useState } from 'react'
import { createPortal } from 'react-dom'

interface ERPModalProps {
  open: boolean
  children: React.ReactNode
  exitDuration?: number
}

/**
 * Shared modal host:
 * - renders outside scrolling/transformed page content so fixed overlays
 *   cannot cover or clip the persistent workspace shell after a save;
 * - retains the last rendered modal for a short exit transition;
 * - locks background scrolling only while the modal is open.
 */
export default function ERPModal({ open, children, exitDuration = 150 }: ERPModalProps) {
  const [mounted, setMounted] = useState(false)
  const [phase, setPhase] = useState<'opening' | 'open' | 'closing'>('opening')
  const [retainedChildren, setRetainedChildren] = useState<React.ReactNode>(children)

  useEffect(() => {
    if (open && children) setRetainedChildren(children)
  }, [open, children])

  useEffect(() => {
    if (open) {
      setMounted(true)
      setPhase('opening')
      const frame = window.requestAnimationFrame(() => setPhase('open'))
      return () => window.cancelAnimationFrame(frame)
    }

    if (!mounted) return
    setPhase('closing')
    const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches
    const timer = window.setTimeout(() => {
      setMounted(false)
    }, reducedMotion ? 1 : exitDuration)
    return () => window.clearTimeout(timer)
  }, [open, exitDuration, mounted])

  useEffect(() => {
    if (!open) return
    const previousOverflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    return () => {
      document.body.style.overflow = previousOverflow
    }
  }, [open])

  if (!mounted || typeof document === 'undefined') return null

  return createPortal(
    <div className={`erp-modal-portal is-${phase}`} data-modal-phase={phase}>
      {retainedChildren}
    </div>,
    document.body,
  )
}
