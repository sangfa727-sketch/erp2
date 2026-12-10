import type { Config } from 'tailwindcss'

/**
 * ERP2 design-system tokens (P1). Colors are theme CSS variables so light /
 * dark / classic all resolve through the same class names; the canonical
 * values live in src/lib/theme.ts (STATUS_TOKENS) with a pre-JS fallback in
 * src/app/globals.css :root. Accent is a single blue (#2563eb).
 */
const config: Config = {
  content: [
    './src/pages/**/*.{js,ts,jsx,tsx,mdx}',
    './src/components/**/*.{js,ts,jsx,tsx,mdx}',
    './src/app/**/*.{js,ts,jsx,tsx,mdx}',
  ],
  theme: {
    extend: {
      fontFamily: {
        sans: ['var(--font-noto)', 'system-ui', 'sans-serif'],
        mono: ['var(--font-jetbrains-mono)', 'JetBrains Mono', 'monospace'],
      },
      colors: {
        canvas: 'var(--color-bg)',
        primary: {
          DEFAULT: '#2563eb',
          hover: '#1d4ed8',
          light: 'var(--color-info-bg)',
        },
        surface: {
          1: 'var(--surface-1)',
          2: 'var(--surface-2)',
          3: 'var(--surface-3)',
        },
        ink: {
          DEFAULT: 'var(--color-text)',
          secondary: 'var(--color-text-secondary)',
          muted: 'var(--color-text-muted)',
        },
        line: 'var(--color-border)',
        success: {
          DEFAULT: 'var(--color-success)',
          bg: 'var(--color-success-bg)',
          border: 'var(--color-success-border)',
        },
        warning: {
          DEFAULT: 'var(--color-warning)',
          bg: 'var(--color-warning-bg)',
          border: 'var(--color-warning-border)',
        },
        danger: {
          DEFAULT: 'var(--color-danger)',
          bg: 'var(--color-danger-bg)',
          border: 'var(--color-danger-border)',
        },
        info: {
          DEFAULT: 'var(--color-info)',
          bg: 'var(--color-info-bg)',
          border: 'var(--color-info-border)',
        },
        violet: {
          DEFAULT: 'var(--color-violet)',
          bg: 'var(--color-violet-bg)',
          border: 'var(--color-violet-border)',
        },
      },
      borderRadius: {
        sm: 'var(--radius-sm)',
        md: 'var(--radius-md)',
        lg: 'var(--radius-lg)',
        xl: 'var(--radius-xl)',
      },
      boxShadow: {
        sm: 'var(--shadow-sm)',
        md: 'var(--shadow-md)',
        lg: 'var(--shadow-lg)',
      },
      transitionDuration: {
        micro: 'var(--motion-micro)',
        page: 'var(--motion-page)',
      },
      transitionTimingFunction: {
        erp: 'var(--motion-ease)',
      },
      keyframes: {
        'erp-fade-in': {
          from: { opacity: '0' },
          to: { opacity: '1' },
        },
        'erp-rise': {
          from: { opacity: '0', transform: 'translateY(6px)' },
          to: { opacity: '1', transform: 'translateY(0)' },
        },
      },
      animation: {
        'fade-in': 'erp-fade-in var(--motion-page) var(--motion-ease) both',
        rise: 'erp-rise var(--motion-page) var(--motion-ease) both',
      },
    },
  },
  plugins: [],
}
export default config
