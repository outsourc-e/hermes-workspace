/** @vitest-environment jsdom */
/**
 * Uses React.act + createRoot directly (not @testing-library/react) to avoid
 * the vitest ESM/CJS dual-instance issue with React 19 hooks in jsdom, same
 * as src/screens/mcp/-marketplace-install-confirmation.test.tsx.
 */
import React from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

// Plain stand-ins so the animation and icon packages do not pull in a second
// React instance.
vi.mock('motion/react', () => ({
  motion: {
    aside: ({
      initial: _initial,
      animate: _animate,
      transition: _transition,
      ...props
    }: Record<string, unknown>) => React.createElement('aside', props),
  },
}))
vi.mock('@hugeicons/react', () => ({
  HugeiconsIcon: () => React.createElement('svg', { 'aria-hidden': true }),
}))

import {
  AURORA_NOTICE_DISMISSED_KEY,
  AURORA_URL,
  AuroraNotice,
} from './aurora-notice'

;(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT =
  true

const mounted: Array<() => Promise<void>> = []

async function renderNotice() {
  const container = document.createElement('div')
  document.body.appendChild(container)
  const root = createRoot(container)
  await React.act(async () => {
    root.render(React.createElement(AuroraNotice))
  })
  let done = false
  const unmount = async () => {
    if (done) return
    done = true
    await React.act(async () => {
      root.unmount()
    })
    container.remove()
  }
  mounted.push(unmount)
  return { container, unmount }
}

async function click(el: Element | null) {
  if (!el) throw new Error('element not found')
  await React.act(async () => {
    el.dispatchEvent(
      new MouseEvent('click', { bubbles: true, cancelable: true }),
    )
  })
}

const DISMISS = 'button[aria-label="Dismiss Aurora notice"]'

function installLocalStorage() {
  const store = new Map<string, string>()
  const storage = {
    get length() {
      return store.size
    },
    key(index: number) {
      return Array.from(store.keys())[index] ?? null
    },
    getItem(key: string) {
      return store.get(key) ?? null
    },
    setItem(key: string, value: string) {
      store.set(key, value)
    },
    removeItem(key: string) {
      store.delete(key)
    },
    clear() {
      store.clear()
    },
  }
  Object.defineProperty(globalThis, 'localStorage', {
    configurable: true,
    value: storage,
  })
  Object.defineProperty(window, 'localStorage', {
    configurable: true,
    value: storage,
  })
}

beforeEach(() => {
  installLocalStorage()
})

afterEach(async () => {
  while (mounted.length) await mounted.pop()!()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('AuroraNotice', () => {
  it('shows on first run with a plain link to getaurora.app', async () => {
    const { container } = await renderNotice()

    expect(container.textContent).toContain('Meet Aurora')
    const link = container.querySelector('a')
    expect(link?.textContent).toBe('Join the waitlist')
    expect(link?.getAttribute('href')).toBe(AURORA_URL)
    expect(link?.getAttribute('href')).toBe('https://getaurora.app')
    expect(link?.getAttribute('target')).toBe('_blank')
    expect(link?.getAttribute('rel')).toBe('noopener noreferrer')
  })

  it('is remembered after dismiss and does not come back', async () => {
    const first = await renderNotice()
    await click(first.container.querySelector(DISMISS))

    expect(first.container.textContent).toBe('')
    expect(localStorage.getItem(AURORA_NOTICE_DISMISSED_KEY)).toBe('1')

    await first.unmount()
    const second = await renderNotice()
    expect(second.container.textContent).toBe('')
  })

  it('opening the link also counts as seen', async () => {
    const { container } = await renderNotice()
    const link = container.querySelector('a')
    link?.addEventListener('click', (event) => event.preventDefault())
    await click(link)

    expect(container.textContent).toBe('')
    expect(localStorage.getItem(AURORA_NOTICE_DISMISSED_KEY)).toBe('1')
  })

  it('makes no network request', async () => {
    const fetchSpy = vi.fn()
    vi.stubGlobal('fetch', fetchSpy)

    const { container } = await renderNotice()
    await click(container.querySelector(DISMISS))

    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('stays hidden when storage is unavailable', async () => {
    Object.defineProperty(globalThis, 'localStorage', {
      configurable: true,
      get() {
        throw new Error('blocked')
      },
    })

    const { container } = await renderNotice()
    expect(container.textContent).toBe('')
  })
})
