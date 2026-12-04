/** @vitest-environment jsdom */
/**
 * Uses React.act + createRoot directly (not @testing-library/react) to avoid
 * the vitest ESM/CJS dual-instance issue with React 19 hooks in jsdom, same
 * as src/screens/mcp/-marketplace-install-confirmation.test.tsx.
 */
import React from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import {
  AURORA_CARD_DISMISSED_KEY,
  AURORA_CARD_HEADLINE,
  AURORA_CARD_HEADLINES,
  AURORA_URL,
  AuroraCard,
} from './aurora-card'

;

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT =
  true

const mounted: Array<() => Promise<void>> = []

async function renderCard() {
  const container = document.createElement('div')
  document.body.appendChild(container)
  const root = createRoot(container)
  await React.act(async () => {
    root.render(React.createElement(AuroraCard))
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

async function press(el: Element | null) {
  if (!el) throw new Error('element not found')
  await React.act(async () => {
    el.dispatchEvent(
      new MouseEvent('mousedown', { bubbles: true, cancelable: true }),
    )
  })
}

const STAY = 'button.aurora-card-stay'
const CLOSE = 'button[aria-label="Close"]'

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

describe('AuroraCard', () => {
  it('shows once as a dialog with Aurora agents and a plain link to getaurora.app', async () => {
    const { container } = await renderCard()

    const dialog = container.querySelector('[role="dialog"]')
    expect(dialog?.getAttribute('aria-modal')).toBe('true')
    expect(container.querySelector('h2')?.textContent).toBe(AURORA_CARD_HEADLINE)
    expect(AURORA_CARD_HEADLINE).toBe(AURORA_CARD_HEADLINES.moved)
    // Honest copy: the project is not shut down.
    expect(container.textContent).toContain(
      'Hermes Workspace stays free and open source.',
    )
    const link = container.querySelector('a')
    expect(link?.textContent).toBe('Join the waitlist')
    expect(link?.getAttribute('href')).toBe(AURORA_URL)
    expect(link?.getAttribute('href')).toBe('https://getaurora.app')
    expect(link?.getAttribute('target')).toBe('_blank')
    expect(link?.getAttribute('rel')).toBe('noopener noreferrer')
    expect(document.activeElement).toBe(link)
    // Only images shipped with the app.
    const images = Array.from(container.querySelectorAll('img'))
    expect(images.length).toBe(5)
    for (const image of images) {
      expect(image.getAttribute('src')).toMatch(/^\/aurora\/[a-z]+\.webp$/)
    }
  })

  it('is remembered after "Stay on Hermes Workspace" and does not come back', async () => {
    const first = await renderCard()
    expect(first.container.querySelector(STAY)?.textContent).toBe(
      'Stay on Hermes Workspace',
    )
    await click(first.container.querySelector(STAY))

    expect(first.container.textContent).toBe('')
    expect(localStorage.getItem(AURORA_CARD_DISMISSED_KEY)).toBe('1')

    await first.unmount()
    const second = await renderCard()
    expect(second.container.textContent).toBe('')
  })

  it('closes with the close button', async () => {
    const { container } = await renderCard()
    await click(container.querySelector(CLOSE))

    expect(container.textContent).toBe('')
    expect(localStorage.getItem(AURORA_CARD_DISMISSED_KEY)).toBe('1')
  })

  it('closes on Escape and remembers it', async () => {
    const { container } = await renderCard()
    await React.act(async () => {
      document.dispatchEvent(
        new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }),
      )
    })

    expect(container.textContent).toBe('')
    expect(localStorage.getItem(AURORA_CARD_DISMISSED_KEY)).toBe('1')
  })

  it('closes on a click outside the card, not on a click inside it', async () => {
    const { container } = await renderCard()
    await press(container.querySelector('h2'))
    expect(container.querySelector('[role="dialog"]')).not.toBeNull()

    await press(container.querySelector('[data-testid="aurora-card-scrim"]'))
    expect(container.textContent).toBe('')
    expect(localStorage.getItem(AURORA_CARD_DISMISSED_KEY)).toBe('1')
  })

  it('keeps Tab inside the card', async () => {
    const { container } = await renderCard()
    const items = Array.from(
      container.querySelectorAll<HTMLElement>('[role="dialog"] a, [role="dialog"] button'),
    )
    const first = items[0]
    const last = items[items.length - 1]

    last.focus()
    await React.act(async () => {
      document.dispatchEvent(
        new KeyboardEvent('keydown', { key: 'Tab', bubbles: true, cancelable: true }),
      )
    })
    expect(document.activeElement).toBe(first)

    await React.act(async () => {
      document.dispatchEvent(
        new KeyboardEvent('keydown', {
          key: 'Tab',
          shiftKey: true,
          bubbles: true,
          cancelable: true,
        }),
      )
    })
    expect(document.activeElement).toBe(last)
  })

  it('opening the link also counts as seen', async () => {
    const { container } = await renderCard()
    const link = container.querySelector('a')
    link?.addEventListener('click', (event) => event.preventDefault())
    await click(link)

    expect(container.textContent).toBe('')
    expect(localStorage.getItem(AURORA_CARD_DISMISSED_KEY)).toBe('1')
  })

  it('makes no network request', async () => {
    const fetchSpy = vi.fn()
    vi.stubGlobal('fetch', fetchSpy)

    const { container } = await renderCard()
    await click(container.querySelector(STAY))

    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('stays hidden when storage is unavailable', async () => {
    Object.defineProperty(globalThis, 'localStorage', {
      configurable: true,
      get() {
        throw new Error('blocked')
      },
    })

    const { container } = await renderCard()
    expect(container.textContent).toBe('')
  })
})
