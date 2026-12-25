import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

/**
 * Regression tests for #125 — x-forwarded-for trust boundary on rate-limit
 * identity.
 */

beforeEach(() => {
  vi.resetModules()
})

afterEach(() => {
  delete process.env.TRUST_PROXY
})

describe('getClientIp (#125)', () => {
  function makeRequest(
    headers: Record<string, string>,
    peerIp?: string,
  ): Request {
    const req = new Request('http://localhost/', { headers })
    if (peerIp !== undefined) {
      ;(req as unknown as { ip?: string }).ip = peerIp
    }
    return req
  }

  it('returns null when TRUST_PROXY is unset and peer address is unknown', async () => {
    delete process.env.TRUST_PROXY
    const { getClientIp } = await import('./rate-limit')
    const ip = getClientIp(
      makeRequest({ 'x-forwarded-for': '198.51.100.5' }),
    )
    expect(ip).toBeNull()
  })

  it('uses the peer address when TRUST_PROXY is unset', async () => {
    delete process.env.TRUST_PROXY
    const { getClientIp } = await import('./rate-limit')
    const ip = getClientIp(
      makeRequest({ 'x-forwarded-for': '198.51.100.5' }, '10.0.0.9'),
    )
    expect(ip).toBe('10.0.0.9')
  })

  it('honors x-forwarded-for when TRUST_PROXY=1', async () => {
    process.env.TRUST_PROXY = '1'
    const { getClientIp } = await import('./rate-limit')
    const ip = getClientIp(
      makeRequest({ 'x-forwarded-for': '198.51.100.5, 10.0.0.1' }),
    )
    expect(ip).toBe('198.51.100.5')
  })

  it('rate-limit key cannot be rotated by header spoofing when TRUST_PROXY is off', async () => {
    delete process.env.TRUST_PROXY
    const { getClientIp } = await import('./rate-limit')
    const a = getClientIp(makeRequest({ 'x-forwarded-for': '1.1.1.1' }))
    const b = getClientIp(makeRequest({ 'x-forwarded-for': '2.2.2.2' }))
    const c = getClientIp(makeRequest({ 'x-forwarded-for': '3.3.3.3' }))
    expect(a).toBe(b)
    expect(b).toBe(c)
    expect(a).toBeNull()
  })
})
