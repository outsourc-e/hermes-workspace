import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

/**
 * Regression tests for #123 (Secure cookie attribute) and #125
 * (x-forwarded-for spoofing).
 *
 * We reset the module between tests because the cookie helper captures
 * env-dependent state at call time and rate-limit / middleware paths
 * depend on `TRUST_PROXY`.
 */

beforeEach(() => {
  vi.resetModules()
})

afterEach(() => {
  delete process.env.COOKIE_SECURE
  delete process.env.NODE_ENV
  delete process.env.TRUST_PROXY
  delete process.env.HERMES_PASSWORD
})

describe('createSessionCookie (#123)', () => {
  it('omits Secure in development by default', async () => {
    process.env.NODE_ENV = 'development'
    const { createSessionCookie } = await import('./auth-middleware')
    const cookie = createSessionCookie('tok123')
    expect(cookie).toMatch(/^hermes-auth=tok123/)
    expect(cookie).toContain('HttpOnly')
    expect(cookie).toContain('SameSite=Strict')
    expect(cookie).toContain('Path=/')
    expect(cookie).not.toContain('Secure')
  })

  it('sets Secure in production by default', async () => {
    process.env.NODE_ENV = 'production'
    const { createSessionCookie } = await import('./auth-middleware')
    const cookie = createSessionCookie('tok123')
    expect(cookie).toContain('Secure')
    expect(cookie).toContain('HttpOnly')
    expect(cookie).toContain('SameSite=Strict')
  })

  it('respects COOKIE_SECURE=1 override in development', async () => {
    process.env.NODE_ENV = 'development'
    process.env.COOKIE_SECURE = '1'
    const { createSessionCookie } = await import('./auth-middleware')
    const cookie = createSessionCookie('tok123')
    expect(cookie).toContain('Secure')
  })

  it('respects COOKIE_SECURE=0 override in production', async () => {
    process.env.NODE_ENV = 'production'
    process.env.COOKIE_SECURE = '0'
    const { createSessionCookie } = await import('./auth-middleware')
    const cookie = createSessionCookie('tok123')
    expect(cookie).not.toContain('Secure')
  })
})

describe('getRequestIp (#125)', () => {
  function makeRequest(
    headers: Record<string, string>,
    remoteAddress?: string,
  ): Request {
    const req = new Request('http://localhost/', { headers })
    if (remoteAddress !== undefined) {
      ;(req as unknown as { remoteAddress?: string }).remoteAddress =
        remoteAddress
    }
    return req
  }

  it('ignores x-forwarded-for when TRUST_PROXY is unset', async () => {
    delete process.env.TRUST_PROXY
    const { getRequestIp } = await import('./auth-middleware')
    const ip = getRequestIp(
      makeRequest({ 'x-forwarded-for': '203.0.113.77, 10.0.0.1' }),
    )
    expect(ip).toBeNull()
  })

  it('ignores x-real-ip when TRUST_PROXY is unset', async () => {
    delete process.env.TRUST_PROXY
    const { getRequestIp } = await import('./auth-middleware')
    const ip = getRequestIp(makeRequest({ 'x-real-ip': '203.0.113.77' }))
    expect(ip).toBeNull()
  })

  it('returns the socket remote address when TRUST_PROXY is unset', async () => {
    delete process.env.TRUST_PROXY
    const { getRequestIp } = await import('./auth-middleware')
    const ip = getRequestIp(
      makeRequest({ 'x-forwarded-for': '203.0.113.77' }, '10.0.0.5'),
    )
    expect(ip).toBe('10.0.0.5')
  })

  it('honors x-forwarded-for when TRUST_PROXY=1', async () => {
    process.env.TRUST_PROXY = '1'
    const { getRequestIp } = await import('./auth-middleware')
    const ip = getRequestIp(
      makeRequest({ 'x-forwarded-for': '203.0.113.77, 10.0.0.1' }),
    )
    expect(ip).toBe('203.0.113.77')
  })

  it('honors x-real-ip fallback when TRUST_PROXY=true and x-forwarded-for absent', async () => {
    process.env.TRUST_PROXY = 'true'
    const { getRequestIp } = await import('./auth-middleware')
    const ip = getRequestIp(makeRequest({ 'x-real-ip': '198.51.100.5' }))
    expect(ip).toBe('198.51.100.5')
  })
})

describe('requireLocalOrAuth (fail-closed)', () => {
  function makeRequest(remoteAddress?: string): Request {
    const req = new Request('http://localhost/')
    if (remoteAddress !== undefined) {
      ;(req as unknown as { remoteAddress?: string }).remoteAddress =
        remoteAddress
    }
    return req
  }

  it('denies when peer address is unknown and no password is set', async () => {
    delete process.env.HERMES_PASSWORD
    const { requireLocalOrAuth } = await import('./auth-middleware')
    expect(requireLocalOrAuth(makeRequest())).toBe(false)
  })

  it('allows loopback peer when no password is set', async () => {
    delete process.env.HERMES_PASSWORD
    const { requireLocalOrAuth } = await import('./auth-middleware')
    expect(requireLocalOrAuth(makeRequest('127.0.0.1'))).toBe(true)
  })
})

describe('verifyPassword (timing-safe)', () => {
  it('accepts the configured password and rejects others of any length', async () => {
    process.env.HERMES_PASSWORD = 'correct horse battery staple'
    const { verifyPassword } = await import('./auth-middleware')
    expect(verifyPassword('correct horse battery staple')).toBe(true)
    expect(verifyPassword('short')).toBe(false)
    expect(verifyPassword('x'.repeat(200))).toBe(false)
  })

  it('returns false when no password is configured', async () => {
    delete process.env.HERMES_PASSWORD
    const { verifyPassword } = await import('./auth-middleware')
    expect(verifyPassword('')).toBe(false)
  })
})
