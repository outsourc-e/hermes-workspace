'use client'

import { useEffect, useState } from 'react'
import { motion } from 'motion/react'
import { HugeiconsIcon } from '@hugeicons/react'
import { Cancel01Icon, SparklesIcon } from '@hugeicons/core-free-icons'

// One-time "Meet Aurora" notice. It makes no network request and records
// nothing except a single localStorage flag so it never comes back after it
// is dismissed or the link is opened.
export const AURORA_URL = 'https://getaurora.app'
export const AURORA_NOTICE_DISMISSED_KEY = 'hermes-aurora-notice-dismissed'

export function isAuroraNoticeDismissed(): boolean {
  try {
    return localStorage.getItem(AURORA_NOTICE_DISMISSED_KEY) === '1'
  } catch {
    // Storage unavailable (private mode, blocked): stay quiet rather than
    // show a notice that could never be dismissed for good.
    return true
  }
}

export function rememberAuroraNoticeDismissed(): void {
  try {
    localStorage.setItem(AURORA_NOTICE_DISMISSED_KEY, '1')
  } catch {
    // ignore
  }
}

export function AuroraNotice() {
  const [visible, setVisible] = useState(false)

  useEffect(() => {
    setVisible(!isAuroraNoticeDismissed())
  }, [])

  if (!visible) return null

  function close() {
    rememberAuroraNoticeDismissed()
    setVisible(false)
  }

  return (
    <motion.aside
      role="complementary"
      aria-label="Meet Aurora"
      initial={{ opacity: 0, y: 16, scale: 0.98 }}
      animate={{ opacity: 1, y: 0, scale: 1 }}
      transition={{ duration: 0.25, ease: [0.23, 1, 0.32, 1] }}
      onContextMenu={(event) => event.stopPropagation()}
      className="fixed bottom-24 left-1/2 z-[9990] w-[92vw] max-w-sm -translate-x-1/2 overflow-hidden rounded-2xl select-text md:bottom-5 md:left-auto md:right-5 md:translate-x-0"
      style={{
        background: 'var(--theme-card)',
        border: '1px solid var(--theme-border)',
        color: 'var(--theme-text)',
        boxShadow: 'var(--theme-shadow-3)',
      }}
    >
      <div className="flex items-start gap-3 px-4 py-3.5">
        <div
          className="flex size-9 shrink-0 items-center justify-center rounded-xl"
          style={{
            background:
              'color-mix(in srgb, var(--theme-accent) 14%, transparent)',
          }}
        >
          <HugeiconsIcon
            icon={SparklesIcon}
            size={18}
            strokeWidth={2}
            style={{ color: 'var(--theme-accent)' }}
          />
        </div>
        <div className="min-w-0 flex-1">
          <p
            className="text-sm font-semibold"
            style={{ color: 'var(--theme-text)' }}
          >
            Meet Aurora
          </p>
          <p
            className="mt-0.5 text-xs leading-relaxed"
            style={{ color: 'var(--theme-muted)' }}
          >
            From the maker of Hermes Workspace. Bring your own agents and
            harness, and run them as one team. Now in private beta.
          </p>
          <a
            href={AURORA_URL}
            target="_blank"
            rel="noopener noreferrer"
            onClick={close}
            className="mt-2.5 inline-block rounded-lg px-3 py-1.5 text-xs font-semibold transition-opacity hover:opacity-90"
            // Inline colour: light themes restyle anchor text, which would
            // otherwise override text-white on this link-as-button.
            style={{ background: 'var(--theme-accent)', color: '#fff' }}
          >
            Join the waitlist
          </a>
        </div>
        <button
          type="button"
          onClick={close}
          className="shrink-0 rounded-lg p-1.5 transition-opacity hover:opacity-80"
          style={{ color: 'var(--theme-muted)' }}
          aria-label="Dismiss Aurora notice"
        >
          <HugeiconsIcon icon={Cancel01Icon} size={14} strokeWidth={2} />
        </button>
      </div>
    </motion.aside>
  )
}
