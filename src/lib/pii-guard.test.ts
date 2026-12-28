import { describe, expect, it } from 'vitest'
import { applyPiiGuard } from './pii-guard'

// Synthetic test data only — example.com is reserved for documentation.
const SYNTHETIC_MESSAGE = 'Contact jane.doe@example.com about the release.'

describe('privacy guard', () => {
  it('leaves the outgoing message unchanged when the toggle is OFF', () => {
    const result = applyPiiGuard(SYNTHETIC_MESSAGE, false)
    expect(result.text).toBe(SYNTHETIC_MESSAGE)
    expect(result.substitutions).toBe(0)
  })

  it('substitutes PII with the real substituteExact when the toggle is ON', () => {
    const result = applyPiiGuard(SYNTHETIC_MESSAGE, true)
    expect(result.text).not.toContain('jane.doe@example.com')
    expect(result.text).toContain('[EMAIL_1]')
    expect(result.substitutions).toBe(1)
  })
})
