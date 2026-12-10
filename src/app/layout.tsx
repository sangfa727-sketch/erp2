import type { Metadata } from 'next'
import { JetBrains_Mono, Noto_Sans, Noto_Sans_Myanmar, Noto_Sans_Thai } from 'next/font/google'
import './globals.css'
import { I18nProvider } from '@/lib/i18n'
import ThemeApplier from '@/components/ui/ThemeApplier'
import ChatBubbleGate from '@/components/ai/ChatBubbleGate'
import AppShell from '@/components/layout/AppShell'

// Self-hosted fonts (P1): replaces the render-blocking Google Fonts @import
// in globals.css. Variables are consumed by --font-noto in lib/i18n (per
// language) and by the Tailwind mono stack.
const notoSans = Noto_Sans({ subsets: ['latin'], weight: ['400', '500', '600', '700'], variable: '--font-noto-sans', display: 'swap' })
const notoSansMyanmar = Noto_Sans_Myanmar({ subsets: ['myanmar'], weight: ['400', '500', '600', '700'], variable: '--font-noto-sans-myanmar', display: 'swap' })
const notoSansThai = Noto_Sans_Thai({ subsets: ['thai'], weight: ['400', '500', '600', '700'], variable: '--font-noto-sans-thai', display: 'swap' })
const jetbrainsMono = JetBrains_Mono({ subsets: ['latin'], weight: ['400', '500', '600'], variable: '--font-jetbrains-mono', display: 'swap' })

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
    <html lang="my" className={`${notoSans.variable} ${notoSansMyanmar.variable} ${notoSansThai.variable} ${jetbrainsMono.variable}`}>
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
