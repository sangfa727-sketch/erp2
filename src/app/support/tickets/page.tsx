'use client'
import AppLayout from '@/components/layout/AppLayout'
import Link from 'next/link'
import { Ticket } from 'lucide-react'

export default function Page() {
  return (
    <AppLayout>
      <div className="flex items-center justify-center h-[calc(100dvh-60px)] px-4">
        <div className="text-center max-w-sm">
          <div className="mx-auto mb-4 flex h-16 w-16 items-center justify-center rounded-full bg-info-bg">
            <Ticket className="w-8 h-8 text-info" />
          </div>
          <h1 className="text-lg font-bold text-ink">Support Tickets</h1>
          <p className="text-sm text-ink-muted mt-1 leading-6">Tickets are coming soon. Live conversations are already available in Support Chat.</p>
          <Link href="/support/chat" className="mt-6 inline-flex min-h-11 items-center rounded-xl bg-[var(--color-primary)] px-5 py-2.5 text-sm font-semibold text-white hover:brightness-110 active:scale-95 transition-all">
            Open Live Chat
          </Link>
        </div>
      </div>
    </AppLayout>
  )
}
