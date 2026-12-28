import { createFileRoute } from '@tanstack/react-router'
import { requireLocalOrAuth } from '../../server/auth-middleware'
import {
  ensureBusStarted,
  subscribeToChatEvents,
} from '../../server/chat-event-bus'

export const Route = createFileRoute('/api/events')({
  server: {
    handlers: {
      GET: async ({ request }) => {
        if (!requireLocalOrAuth(request)) {
          return new Response(
            JSON.stringify({ ok: false, error: 'Unauthorized' }),
            {
              status: 401,
              headers: { 'Content-Type': 'application/json' },
            },
          )
        }

        await ensureBusStarted()

        const encoder = new TextEncoder()
        let cleanupStream: () => void = () => {}

        const stream = new ReadableStream({
          start(controller) {
            let closed = false
            let unsubscribe: (() => void) | null = null
            let keepaliveInterval: ReturnType<typeof setInterval> | null = null

            const cleanup = () => {
              if (closed) return
              closed = true
              if (unsubscribe) {
                unsubscribe()
                unsubscribe = null
              }
              if (keepaliveInterval) {
                clearInterval(keepaliveInterval)
                keepaliveInterval = null
              }
              request.signal.removeEventListener('abort', cleanup)
            }
            cleanupStream = cleanup

            const send = (chunk: string) => {
              if (closed) return
              try {
                controller.enqueue(encoder.encode(chunk))
              } catch {
                cleanup()
              }
            }

            send(`event: connected\ndata: ${JSON.stringify({ ts: Date.now() })}\n\n`)

            unsubscribe = subscribeToChatEvents((event) => {
              const payload =
                event.event === 'chat'
                  ? event.data
                  : { type: event.event, ...event.data }
              send(`event: chat\ndata: ${JSON.stringify(payload)}\n\n`)
            })

            keepaliveInterval = setInterval(() => {
              send(': keepalive\n\n')
            }, 15_000)

            if (request.signal.aborted) {
              cleanup()
              return
            }
            request.signal.addEventListener('abort', cleanup)
          },
          cancel() {
            cleanupStream()
          },
        })

        return new Response(stream, {
          status: 200,
          headers: {
            'Content-Type': 'text/event-stream',
            'Cache-Control': 'no-cache, no-store',
            Connection: 'keep-alive',
            'X-Accel-Buffering': 'no',
          },
        })
      },
    },
  },
})
