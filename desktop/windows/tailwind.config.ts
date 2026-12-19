import type { Config } from 'tailwindcss'

export default {
  content: ['./src/renderer/index.html', './src/renderer/src/**/*.{js,ts,jsx,tsx}'],
  theme: {
    extend: {
      colors: {
        // Background ramp — CSS-var backed so the day theme
        // (html[data-theme='day'] token overrides in globals.css) flips every
        // utility without touching components.
        bg: {
          primary: 'var(--bg-primary)',
          secondary: 'var(--bg-secondary)',
          tertiary: 'var(--bg-tertiary)',
          quaternary: 'var(--bg-quaternary)',
          raised: 'var(--bg-raised)'
        },
        // 4-tier text hierarchy (macOS values).
        text: {
          primary: 'var(--text-primary)',
          secondary: 'var(--text-secondary)',
          tertiary: 'var(--text-tertiary)',
          quaternary: 'var(--text-quaternary)'
        },
        // Hairlines.
        line: {
          DEFAULT: 'var(--border)',
          strong: 'var(--border-strong)'
        },
        // Status (macOS values).
        success: 'var(--success)',
        warning: 'var(--warning)',
        error: 'var(--error)',
        info: 'var(--info)',
        // Mac-parity palette (INV-UI-1 Windows carve-out, ruling B 2026-07-14).
        // Purple ports as-is from macOS OmiColors; NEW named tokens for
        // Hub/chat/brain-graph surfaces — not consumed yet, --accent stays white.
        purple: {
          primary: 'var(--purple-primary)',
          secondary: 'var(--purple-secondary)',
          accent: 'var(--purple-accent)',
          light: 'var(--purple-light)'
        },
        userBubble: 'var(--user-bubble)',
        // Transcript speaker-bubble backgrounds (6-color set).
        speaker: {
          1: 'var(--speaker-1)',
          2: 'var(--speaker-2)',
          3: 'var(--speaker-3)',
          4: 'var(--speaker-4)',
          5: 'var(--speaker-5)',
          6: 'var(--speaker-6)'
        },
        // HomePalette — redesigned-Home (Hub) surface tokens (macOS DashboardPage).
        home: {
          paper: 'var(--home-paper)',
          panel: 'var(--home-panel)',
          tile: 'var(--home-tile)',
          tileHover: 'var(--home-tile-hover)',
          ink: 'var(--home-ink)',
          secondary: 'var(--home-secondary)',
          muted: 'var(--home-muted)',
          faint: 'var(--home-faint)',
          hairline: 'var(--home-hairline)',
          green: 'var(--home-green)',
          stageGlow: 'var(--home-stage-glow)'
        }
      },
      // Radius scale — macOS OmiChrome (window/card/section/control/chip).
      borderRadius: {
        window: '26px',
        card: '24px',
        section: '20px',
        control: '16px',
        chip: '14px'
      },
      fontFamily: {
        // Both roles resolve through --font-app (Inter Variable, with the
        // Segoe fallback stack) so the A/B hook + any future retheme is one var.
        display: ['var(--font-app)', 'sans-serif'],
        body: ['var(--font-app)', 'sans-serif'],
        // Monospace — JetBrains Mono Variable via --font-code (previously the
        // `font-mono` utility fell through to Tailwind's default → Consolas).
        mono: ['var(--font-code)', 'monospace'],
        // Serif ACCENT (Newsreader Variable via --font-serif) — the Hub's stat
        // numerals, Connect column headers, and "Try asking" headline. Not body.
        serif: ['var(--font-serif)', 'serif']
      },
      backdropBlur: {
        glass: '24px',
        'glass-lg': '48px'
      },
      boxShadow: {
        glass: '0 8px 32px rgba(0, 0, 0, 0.12), inset 0 1px 0 rgba(255, 255, 255, 0.1)',
        'glass-hover': '0 12px 40px rgba(0, 0, 0, 0.16), inset 0 1px 0 rgba(255, 255, 255, 0.14)'
      },
      keyframes: {
        fadeIn: {
          '0%': { opacity: '0', transform: 'translateY(6px)' },
          '100%': { opacity: '1', transform: 'translateY(0)' }
        },
        shimmer: {
          '0%': { backgroundPosition: '-200% 0' },
          '100%': { backgroundPosition: '200% 0' }
        },
        pulseRing: {
          '0%, 100%': { transform: 'scale(1)', opacity: '0.4' },
          '50%': { transform: 'scale(1.12)', opacity: '0.15' }
        },
        // Modal (ui/Modal.tsx) entrance — card scales up from 0.96 + fades; the
        // scrim just fades. Keyed off Radix Dialog data-state=open.
        modalIn: {
          '0%': { opacity: '0', transform: 'scale(0.96)' },
          '100%': { opacity: '1', transform: 'scale(1)' }
        },
        modalOverlayIn: {
          '0%': { opacity: '0' },
          '100%': { opacity: '1' }
        },
        // Anchored popover (ui/Popover.tsx) entrance — scales up from 0.98 +
        // fades from the anchored transform-origin Radix sets. Keyed off Radix
        // Popover data-state=open.
        popoverIn: {
          '0%': { opacity: '0', transform: 'scale(0.98)' },
          '100%': { opacity: '1', transform: 'scale(1)' }
        }
      },
      animation: {
        'fade-in': 'fadeIn 0.4s cubic-bezier(0.22, 1, 0.36, 1) both',
        shimmer: 'shimmer 2s ease-in-out infinite',
        'pulse-ring': 'pulseRing 2s ease-in-out infinite',
        'modal-in': 'modalIn 140ms var(--ease-out)',
        'modal-overlay-in': 'modalOverlayIn 140ms var(--ease-out)',
        'popover-in': 'popoverIn 120ms var(--ease-out)'
      }
    }
  },
  plugins: []
} satisfies Config
