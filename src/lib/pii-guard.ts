import { substituteExact } from '@ai-protect/core'

export type PiiGuardResult = {
  text: string
  substitutions: number
}

/**
 * Deterministic PII/secret masking for outgoing chat messages.
 * Uses ai-protect's default PII patterns when the privacy guard is enabled.
 */
export function applyPiiGuard(text: string, enabled: boolean): PiiGuardResult {
  if (!enabled || text.length === 0) {
    return { text, substitutions: 0 }
  }
  const result = substituteExact(text, {
    policyHash: 'local',
    lexicon: [],
  })
  return { text: result.cleanText, substitutions: result.hits.length }
}
