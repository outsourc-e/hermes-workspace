import { createFileRoute } from '@tanstack/react-router'
import { json } from '@tanstack/react-start'
import { requireLocalOrAuth } from '../../../server/auth-middleware'
import {
  appendAiProtectAudit,
  normalizeAuditEvent,
  readAiProtectAudit,
} from '../../../server/ai-protect-audit'
import type { AiProtectAuditEvent } from '../../../server/ai-protect-audit'

function unauthorized() {
  return json({ ok: false, error: 'Unauthorized' }, { status: 401 })
}

export const Route = createFileRoute('/api/ai-protect/audit')({
  server: {
    handlers: {
      GET: ({ request }) => {
        if (!requireLocalOrAuth(request)) return unauthorized()
        const { events, status } = readAiProtectAudit()
        return json({ ok: true, events, status })
      },
      POST: async ({ request }) => {
        if (!requireLocalOrAuth(request)) return unauthorized()
        let body: unknown
        try {
          body = await request.json()
        } catch {
          return json({ ok: false, error: 'Invalid JSON' }, { status: 400 })
        }
        const rawEvents =
          body && typeof body === 'object'
            ? (body as { events?: unknown }).events
            : undefined
        if (!Array.isArray(rawEvents)) {
          return json(
            { ok: false, error: 'Expected events array' },
            { status: 400 },
          )
        }
        const events = rawEvents
          .map(normalizeAuditEvent)
          .filter((event): event is AiProtectAuditEvent => event !== null)
        const stored = appendAiProtectAudit(events)
        return json({ ok: true, stored })
      },
    },
  },
})
