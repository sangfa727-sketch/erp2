'use client'
import { useI18n } from '@/lib/i18n'
import { TriangleAlert } from 'lucide-react'
import ERPModal from './ERPModal'
import Button from './Button'

interface Props {
  open: boolean
  message: string
  onConfirm: () => void
  onCancel: () => void
}

/**
 * Confirm dialog (P1): Escape closes it (via ERPModal onClose), the panel is
 * a real dialog, buttons are the shared Button, and colors are theme vars
 * (the old bg-white panel was dark-unsafe).
 */
export default function ConfirmModal({ open, message, onConfirm, onCancel }: Props) {
  const { t } = useI18n()
  return (
    <ERPModal open={open} onClose={onCancel} ariaLabel={message}>
    {open && <div className="fixed inset-0 bg-black bg-opacity-50 flex items-center justify-center z-[100] p-4">
      <div className="rounded-xl p-6 w-full max-w-sm shadow-xl" style={{ background: 'var(--color-card)', border: '1px solid var(--color-border)' }}>
        <div className="text-center mb-6">
          <div className="mb-3 flex justify-center" style={{ color: 'var(--color-warning)' }}>
            <TriangleAlert size={36} aria-hidden="true" />
          </div>
          <p className="text-sm" style={{ color: 'var(--color-text)' }}>{message}</p>
        </div>
        <div className="flex gap-3">
          <Button variant="secondary" size="md" onClick={onCancel} className="flex-1">{t.cancel}</Button>
          <Button variant="danger" size="md" onClick={onConfirm} className="flex-1">{t.confirm_ok}</Button>
        </div>
      </div>
    </div>}
    </ERPModal>
  )
}
