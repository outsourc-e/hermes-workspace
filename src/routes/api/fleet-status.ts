import { createFileRoute } from '@tanstack/react-router'
import { json } from '@tanstack/react-start'
import { requireLocalOrAuth } from '../../server/auth-middleware'
import { readFleetAgents } from '../../server/fleet-status'

export const Route = createFileRoute('/api/fleet-status')({
  server: {
    handlers: {
      GET: ({ request }) => {
        if (!requireLocalOrAuth(request)) {
          return json({ ok: false, error: 'Unauthorized' }, { status: 401 })
        }
        return json({ ok: true, agents: readFleetAgents() })
      },
    },
  },
})
