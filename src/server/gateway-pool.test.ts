import { afterEach, describe, expect, it, vi } from 'vitest'

import {
  parsePoolUrls,
  refreshGatewayPoolHealth,
  reportGatewayConnectionFailure,
  resetGatewayPoolForTests,
  resolveGatewayUrl,
} from './gateway-pool'

const A = 'http://127.0.0.1:8642'
const B = 'http://127.0.0.1:8643'
const C = 'http://127.0.0.1:8644'

function mockHealthFetch(
  responses: Record<string, 'ok' | 'fail' | 'reject'>,
): ReturnType<typeof vi.fn> {
  const fn = vi.fn((input: RequestInfo | URL) => {
    const url = String(input)
    const base = url.replace(/\/health$/, '')
    const mode = responses[base] ?? 'fail'
    if (mode === 'reject') return Promise.reject(new TypeError('fetch failed'))
    return Promise.resolve(
      new Response('{}', { status: mode === 'ok' ? 200 : 503 }),
    )
  })
  vi.stubGlobal('fetch', fn)
  return fn
}

afterEach(() => {
  resetGatewayPoolForTests()
  delete process.env.HERMES_POOL_URLS
  delete process.env.HERMES_API_TOKEN
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  vi.useRealTimers()
})

describe('parsePoolUrls', () => {
  it('splits, trims, drops blanks, dedupes, and strips trailing slashes', () => {
    expect(parsePoolUrls(` ${A}/ , , ${B},${A}`)).toEqual([A, B])
  })

  it('returns empty array for unset or blank env', () => {
    expect(parsePoolUrls(undefined)).toEqual([])
    expect(parsePoolUrls('  ')).toEqual([])
  })
})

describe('resolveGatewayUrl', () => {
  it('returns the fallback unchanged when pool is empty or single URL', () => {
    const fetchMock = vi.fn()
    vi.stubGlobal('fetch', fetchMock)

    expect(resolveGatewayUrl('http://default:8642')).toBe(
      'http://default:8642',
    )
    process.env.HERMES_POOL_URLS = `${A},`
    expect(resolveGatewayUrl('http://default:8642')).toBe(
      'http://default:8642',
    )
    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('picks the first healthy gateway and probes asynchronously', async () => {
    process.env.HERMES_POOL_URLS = `${A},${B}`
    const fetchMock = mockHealthFetch({ [A]: 'ok', [B]: 'ok' })

    // Synchronous, non-blocking: first URL returned while probe starts.
    expect(resolveGatewayUrl('http://default:8642')).toBe(A)
    expect(fetchMock).toHaveBeenCalledTimes(2)

    await refreshGatewayPoolHealth()
    expect(resolveGatewayUrl('http://default:8642')).toBe(A)
  })

  it('skips a gateway whose health probe failed', async () => {
    process.env.HERMES_POOL_URLS = `${A},${B}`
    mockHealthFetch({ [A]: 'fail', [B]: 'ok' })

    await refreshGatewayPoolHealth()
    expect(resolveGatewayUrl('http://default:8642')).toBe(B)
  })

  it('treats a rejected health probe as unhealthy without throwing', async () => {
    process.env.HERMES_POOL_URLS = `${A},${B}`
    mockHealthFetch({ [A]: 'reject', [B]: 'ok' })

    await expect(refreshGatewayPoolHealth()).resolves.toBeUndefined()
    expect(resolveGatewayUrl('http://default:8642')).toBe(B)
  })

  it('caches health for 10s, then re-probes', async () => {
    let now = 1_000_000
    vi.spyOn(Date, 'now').mockImplementation(() => now)
    process.env.HERMES_POOL_URLS = `${A},${B}`
    const fetchMock = mockHealthFetch({ [A]: 'fail', [B]: 'ok' })

    await refreshGatewayPoolHealth()
    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(resolveGatewayUrl('http://default:8642')).toBe(B)

    now += 5_000
    expect(resolveGatewayUrl('http://default:8642')).toBe(B)
    expect(fetchMock).toHaveBeenCalledTimes(2)

    // TTL elapsed: resolve triggers a fresh probe.
    now += 6_000
    const refetch = mockHealthFetch({ [A]: 'fail', [B]: 'ok' })
    resolveGatewayUrl('http://default:8642')
    expect(refetch).toHaveBeenCalledTimes(2)
    await refreshGatewayPoolHealth()
    expect(resolveGatewayUrl('http://default:8642')).toBe(B)
  })
})

describe('connection-failure rotation', () => {
  it('marks the failed gateway unhealthy and rotates for subsequent requests', async () => {
    process.env.HERMES_POOL_URLS = `${A},${B},${C}`
    mockHealthFetch({ [A]: 'ok', [B]: 'ok', [C]: 'ok' })
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})

    await refreshGatewayPoolHealth()
    expect(resolveGatewayUrl('http://default:8642')).toBe(A)

    reportGatewayConnectionFailure(A)
    expect(resolveGatewayUrl('http://default:8642')).toBe(B)

    reportGatewayConnectionFailure(B)
    expect(resolveGatewayUrl('http://default:8642')).toBe(C)

    // All marked unhealthy: rotates round-robin starting at first failed.
    reportGatewayConnectionFailure(C)
    expect(resolveGatewayUrl('http://default:8642')).toBe(A)
    expect(warn).toHaveBeenCalledTimes(3)
  })

  it('does not let an in-flight probe overwrite a newer failure', async () => {
    process.env.HERMES_POOL_URLS = `${A},${B}`
    let now = 2_000_000
    vi.spyOn(Date, 'now').mockImplementation(() => now)
    let resolveProbe: ((res: Response) => void) | undefined
    vi.stubGlobal(
      'fetch',
      vi.fn(
        (input: RequestInfo | URL) =>
          new Promise<Response>((resolve) => {
            if (String(input).startsWith(A)) resolveProbe = resolve
            else resolve(new Response('{}', { status: 200 }))
          }),
      ),
    )

    const probe = refreshGatewayPoolHealth()
    now += 1
    reportGatewayConnectionFailure(A)
    now += 1
    resolveProbe?.(new Response('{}', { status: 200 }))
    await probe

    expect(resolveGatewayUrl('http://default:8642')).toBe(B)
  })

  it('ignores URLs outside the pool and disabled pools', () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    process.env.HERMES_POOL_URLS = `${A},${B}`
    reportGatewayConnectionFailure('http://unknown:9000')
    expect(resolveGatewayUrl('http://default:8642')).toBe(A)

    process.env.HERMES_POOL_URLS = ''
    expect(resolveGatewayUrl('http://default:8642')).toBe(
      'http://default:8642',
    )
    expect(warn).not.toHaveBeenCalled()
  })
})
