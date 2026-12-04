import type { Metadata } from 'next'
import './globals.css'
import { I18nProvider } from '@/lib/i18n'
import ThemeApplier from '@/components/ui/ThemeApplier'
import ChatBubbleGate from '@/components/ai/ChatBubbleGate'
import AppShell from '@/components/layout/AppShell'

export const metadata: Metadata = {
  title: 'Stillastock — Smart POS & ERP',
  description: 'All-in-one POS & ERP system for local businesses. Manage stock, sales, accounting and employees in one place.',
  metadataBase: new URL('https://stillastock.xyz'),
  openGraph: {
    title: 'Stillastock — Smart POS & ERP',
    description: 'All-in-one POS & ERP system for local businesses.',
    url: 'https://stillastock.xyz',
    siteName: 'Stillastock',
    type: 'website',
  },
  twitter: {
    card: 'summary',
    title: 'Stillastock — Smart POS & ERP',
    description: 'All-in-one POS & ERP system for local businesses.',
  },
}

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="my">
      <body>
        {/* Apply only the saved mode before hydration. ThemeApplier owns the palette. */}
        <script dangerouslySetInnerHTML={{__html: `
          try {
            var saved = localStorage.getItem('app_theme');
            var th = saved ? JSON.parse(saved) : {};
            var mode = ['light', 'dark', 'classic'].indexOf(th.mode) >= 0 ? th.mode : 'light';
            document.documentElement.setAttribute('data-theme', mode);
            document.documentElement.style.colorScheme = mode === 'dark' ? 'dark' : 'light';
          } catch (e) {
            document.documentElement.setAttribute('data-theme', 'light');
          }
        `}} />
        <I18nProvider>
          <ThemeApplier />
          <AppShell>{children}</AppShell>
          <ChatBubbleGate />
        </I18nProvider>
      </body>
    </html>
  )
}
