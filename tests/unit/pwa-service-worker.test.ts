import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { runInNewContext } from 'node:vm'
import { describe, expect, it, vi } from 'vitest'

const ORIGIN = 'https://app.test'
const CACHE_NAME = 'hermes-shell-v1'

type FakeRequest = { method: string; url: string; mode: string }

class FakeResponse {
  body: string
  status: number
  ok: boolean
  url: string

  constructor(body = '', init: { status?: number; url?: string } = {}) {
    this.body = body
    this.status = init.status ?? 200
    this.ok = this.status > 0 && this.status < 400
    this.url = init.url ?? ''
  }

  clone() {
    return new FakeResponse(this.body, { status: this.status, url: this.url })
  }

  static error() {
    return new FakeResponse('', { status: 0 })
  }
}

function keyOf(input: string | { url: string }) {
  const raw = typeof input === 'string' ? input : input.url
  return new URL(raw, ORIGIN).href
}

function createSwEnv() {
  const listeners = new Map<string, (event: unknown) => void>()
  const store = new Map<string, Map<string, FakeResponse>>()

  const fetchMock = vi.fn((input: string | { url: string }) => {
    const url = keyOf(input)
    return Promise.resolve(new FakeResponse(`network:${url}`, { url }))
  })

  const cacheFor = (name: string) => {
    let entries = store.get(name)
    if (!entries) {
      entries = new Map()
      store.set(name, entries)
    }
    const current = entries
    return {
      addAll: async (urls: Array<string>) => {
        for (const url of urls) {
          const response = await fetchMock(url)
          current.set(keyOf(url), response.clone())
        }
      },
      match: (input: string | { url: string }) =>
        Promise.resolve(current.get(keyOf(input))),
      put: (input: string | { url: string }, response: FakeResponse) => {
        current.set(keyOf(input), response)
        return Promise.resolve()
      },
    }
  }

  const caches = {
    open: (name: string) => Promise.resolve(cacheFor(name)),
    keys: () => Promise.resolve([...store.keys()]),
    delete: (name: string) => Promise.resolve(store.delete(name)),
  }

  const self = {
    location: { origin: ORIGIN },
    addEventListener: (type: string, cb: (event: unknown) => void) => {
      listeners.set(type, cb)
    },
    skipWaiting: vi.fn(() => Promise.resolve(undefined)),
    clients: { claim: vi.fn(() => Promise.resolve(undefined)) },
  }

  const source = readFileSync(resolve(process.cwd(), 'public/sw.js'), 'utf8')
  runInNewContext(source, {
    self,
    caches,
    fetch: fetchMock,
    URL,
    Promise,
    Response: FakeResponse,
  })

  return { listeners, store, fetchMock, self }
}

type SwEnv = ReturnType<typeof createSwEnv>

function dispatchFetch(env: SwEnv, request: FakeRequest) {
  const respondWith = vi.fn()
  env.listeners.get('fetch')?.({ request, respondWith })
  return respondWith
}

describe('public/sw.js', () => {
  it('precaches the offline shell and core icons on install', async () => {
    const env = createSwEnv()
    let install: Promise<unknown> | undefined
    env.listeners.get('install')?.({
      waitUntil: (promise: Promise<unknown>) => {
        install = promise
      },
    })
    await install

    const cachedKeys = [...(env.store.get(CACHE_NAME)?.keys() ?? [])]
    expect(cachedKeys).toContain(keyOf('/offline.html'))
    expect(cachedKeys).toContain(keyOf('/manifest.json'))
    expect(cachedKeys).toContain(keyOf('/hermes-icon-192.png'))
    expect(cachedKeys).toContain(keyOf('/hermes-icon-512.png'))
    expect(env.self.skipWaiting).toHaveBeenCalledTimes(1)
  })

  it('deletes old versioned caches on activate', async () => {
    const env = createSwEnv()
    env.store.set('hermes-shell-v0', new Map())
    env.store.set('unrelated-cache', new Map())

    let activate: Promise<unknown> | undefined
    env.listeners.get('activate')?.({
      waitUntil: (promise: Promise<unknown>) => {
        activate = promise
      },
    })
    await activate

    expect([...env.store.keys()]).not.toContain('hermes-shell-v0')
    expect([...env.store.keys()]).toContain('unrelated-cache')
    expect(env.self.clients.claim).toHaveBeenCalledTimes(1)
  })

  it('bypasses /api/* and non-GET requests untouched', () => {
    const env = createSwEnv()

    const api = dispatchFetch(env, {
      method: 'GET',
      url: `${ORIGIN}/api/sessions`,
      mode: 'cors',
    })
    const post = dispatchFetch(env, {
      method: 'POST',
      url: `${ORIGIN}/api/send-stream`,
      mode: 'cors',
    })
    const crossOrigin = dispatchFetch(env, {
      method: 'GET',
      url: 'https://other.test/app.js',
      mode: 'cors',
    })

    expect(api).not.toHaveBeenCalled()
    expect(post).not.toHaveBeenCalled()
    expect(crossOrigin).not.toHaveBeenCalled()
  })

  it('serves /assets/* cache-first without hitting the network', async () => {
    const env = createSwEnv()
    const request: FakeRequest = {
      method: 'GET',
      url: `${ORIGIN}/assets/app-abc123.js`,
      mode: 'cors',
    }
    env.store.set(
      CACHE_NAME,
      new Map([[keyOf(request.url), new FakeResponse('cached-asset')]]),
    )

    const respondWith = dispatchFetch(env, request)
    const response = await respondWith.mock.calls[0]?.[0]

    expect(response.body).toBe('cached-asset')
    expect(env.fetchMock).not.toHaveBeenCalled()
  })

  it('falls back to the offline document when navigation fails', async () => {
    const env = createSwEnv()
    env.store.set(
      CACHE_NAME,
      new Map([[keyOf('/offline.html'), new FakeResponse('offline-shell')]]),
    )
    env.fetchMock.mockRejectedValueOnce(new Error('offline'))

    const respondWith = dispatchFetch(env, {
      method: 'GET',
      url: `${ORIGIN}/chat/main`,
      mode: 'navigate',
    })
    const response = await respondWith.mock.calls[0]?.[0]

    expect(response.body).toBe('offline-shell')
  })

  it('returns cached static files and revalidates in the background', async () => {
    const env = createSwEnv()
    const request: FakeRequest = {
      method: 'GET',
      url: `${ORIGIN}/hermes-avatar.webp`,
      mode: 'no-cors',
    }
    env.store.set(
      CACHE_NAME,
      new Map([[keyOf(request.url), new FakeResponse('cached-avatar')]]),
    )

    const respondWith = dispatchFetch(env, request)
    const response = await respondWith.mock.calls[0]?.[0]

    expect(response.body).toBe('cached-avatar')
    await vi.waitFor(() => expect(env.fetchMock).toHaveBeenCalled())
  })
})
