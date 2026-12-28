import { describe, expect, it } from 'vitest'

import {
  consumeComposerPrefill,
  requestComposerPrefill,
  resolveComposerInitialValue,
} from '../chat/composer-prefill'
import { buildSkillInvocationCommand } from './skill-invocation'

describe('buildSkillInvocationCommand', () => {
  it('builds the Hermes slash command from the skill name', () => {
    expect(buildSkillInvocationCommand('ops-status')).toBe('/ops-status ')
    expect(buildSkillInvocationCommand('Git Helper')).toBe('/git-helper ')
    expect(buildSkillInvocationCommand('crm_note')).toBe('/crm-note ')
  })

  it('falls back to /skill <name> for UI command collisions and path names', () => {
    expect(buildSkillInvocationCommand('new')).toBe('/skill new ')
    expect(buildSkillInvocationCommand('skills')).toBe('/skill skills ')
    expect(buildSkillInvocationCommand('research/blogwatcher')).toBe(
      '/skill research/blogwatcher ',
    )
  })
})

describe('composer prefill handoff', () => {
  it('prefills the composer draft once and keeps it in the draft slot', () => {
    requestComposerPrefill('/ops-status ')

    const first = resolveComposerInitialValue('hermes-draft-new')
    expect(first).toEqual({ value: '/ops-status ', fromPrefill: true })
    expect(window.sessionStorage.getItem('hermes-draft-new')).toBe('/ops-status ')

    // StrictMode effect re-run / remount sees the mirrored draft, not a stale prefill.
    expect(consumeComposerPrefill()).toBeNull()
    expect(resolveComposerInitialValue('hermes-draft-new')).toEqual({
      value: '/ops-status ',
      fromPrefill: false,
    })
  })

  it('ignores blank prefills and keeps existing drafts', () => {
    window.sessionStorage.setItem('hermes-draft-new', 'existing draft')
    requestComposerPrefill('   ')

    expect(resolveComposerInitialValue('hermes-draft-new')).toEqual({
      value: 'existing draft',
      fromPrefill: false,
    })
  })
})
