import { json } from '@tanstack/react-start'
import { createFileRoute } from '@tanstack/react-router'
import { isAuthenticated } from '../../server/auth-middleware'
import { dashboardFetch } from '../../server/gateway-capabilities'

type DashboardModelOptions = {
  providers?: Array<{
    slug?: unknown
    name?: unknown
    authenticated?: unknown
    models?: unknown
  }>
}

/**
 * Providers the agent can actually use, as reported by its model picker
 * (`/api/model/options`). Unlike the settings dialog's built-in cards, this
 * includes plugin providers (e.g. "Claude Code (subscription)") and each
 * provider's live model list.
 */
export const Route = createFileRoute('/api/agent-providers')({
  server: {
    handlers: {
      GET: async ({ request }) => {
        if (!isAuthenticated(request)) {
          return json({ ok: false, error: 'Unauthorized' }, { status: 401 })
        }
        try {
          const res = await dashboardFetch('/api/model/options')
          if (!res.ok) {
            // Pass the agent's reason through, e.g. its 503 "Restart required"
            // after an update on disk, so the UI can say so instead of guessing
            const body = (await res.json().catch(() => null)) as {
              detail?: unknown
            } | null
            const detail =
              typeof body?.detail === 'string' ? body.detail : undefined
            return json({
              ok: false,
              providers: [],
              error: detail || `Hermes dashboard returned ${res.status}`,
              restartRequired:
                res.status === 503 && /restart/i.test(detail || ''),
            })
          }
          const data = (await res.json()) as DashboardModelOptions
          const providers = (data.providers || []).flatMap((p) => {
            if (typeof p.slug !== 'string' || !p.slug) return []
            return [
              {
                id: p.slug,
                name: typeof p.name === 'string' && p.name ? p.name : p.slug,
                authenticated: p.authenticated === true,
                models: Array.isArray(p.models)
                  ? p.models.filter((m): m is string => typeof m === 'string')
                  : [],
              },
            ]
          })
          return json({ ok: true, providers })
        } catch {
          return json({
            ok: false,
            providers: [],
            error: 'Hermes dashboard is not reachable',
          })
        }
      },
    },
  },
})
