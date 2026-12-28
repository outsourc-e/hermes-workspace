import { describe, expect, it, vi } from 'vitest'
import { registerServiceWorker, wrapInlineScript } from './__root'

describe('root runtime guards', () => {
  it('wraps inline scripts in a top-level try/catch', () => {
    const wrapped = wrapInlineScript('window.answer = 42;')
    expect(wrapped).toContain('try {')
    expect(wrapped).toContain('window.answer = 42;')
    expect(wrapped).toContain("console.error('Inline bootstrap script failed'")
  })

  it('registers the service worker at root scope', async () => {
    const register = vi.fn().mockResolvedValue(undefined)

    await expect(
      registerServiceWorker({ serviceWorker: { register } }),
    ).resolves.toBeUndefined()

    expect(register).toHaveBeenCalledWith('/sw.js', { scope: '/' })
  })

  it('swallows service worker registration rejections', async () => {
    const register = vi.fn().mockRejectedValue(new Error('boom'))

    await expect(
      registerServiceWorker({ serviceWorker: { register } }),
    ).resolves.toBeUndefined()
  })

  it('does nothing when service workers are unavailable', async () => {
    await expect(registerServiceWorker({})).resolves.toBeUndefined()
  })
})
