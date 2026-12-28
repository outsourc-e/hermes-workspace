import { describe, expect, it, vi } from 'vitest'

vi.mock('@tanstack/react-router', () => ({
  createFileRoute: (_path: string) => (opts: unknown) => opts,
}))

vi.mock('../../server/session-utils', () => ({
  resolveSessionKey: vi.fn(() => Promise.resolve({ sessionKey: 'session-1' })),
}))

vi.mock('../../server/auth-middleware', () => ({
  isAuthenticated: () => true,
}))

vi.mock('../../server/rate-limit', () => ({
  requireJsonContentType: () => null,
}))

vi.mock('../../server/gateway-capabilities', () => ({
  getChatMode: () => 'portable',
}))

vi.mock('../../server/local-session-store', () => ({
  ensureLocalSession: vi.fn(),
  getLocalMessages: () => [],
  appendLocalMessage: vi.fn(),
  touchLocalSession: vi.fn(),
}))

vi.mock('../../server/local-provider-discovery', () => ({
  getDiscoveredModels: () => [],
  getLocalProviderDef: () => undefined,
}))

vi.mock('../../server/openai-compat-api', () => ({
  openaiChat: vi.fn(() =>
    Promise.resolve(
      (async function* () {
        await Promise.resolve()
        yield { type: 'text', text: 'hello' }
      })(),
    ),
  ),
}))

vi.mock('../../server/hermes-api', () => ({
  SESSIONS_API_UNAVAILABLE_MESSAGE: 'sessions unavailable',
  createSession: vi.fn(),
  ensureGatewayProbed: vi.fn(() => Promise.resolve(undefined)),
  getGatewayCapabilities: () => ({ sessions: true }),
  getSession: vi.fn(),
  listSessions: vi.fn(() => Promise.resolve([])),
  streamChat: vi.fn(),
}))

describe('send-stream realtime event publisher', () => {
  it('publishes message_start and message_done on a completed send', async () => {
    const { subscribeToChatEvents } = await import('../../server/chat-event-bus')
    const events: Array<{ event: string; data: Record<string, unknown> }> = []
    const unsubscribe = subscribeToChatEvents((event) => events.push(event))

    try {
      const { Route } = await import('./send-stream')
      const post = (
        Route as unknown as {
          server: {
            handlers: {
              POST: (ctx: { request: Request }) => Promise<Response>
            }
          }
        }
      ).server.handlers.POST

      const res = await post({
        request: new Request('http://localhost/api/send-stream', {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({
            sessionKey: 'session-1',
            message: 'hi',
          }),
        }),
      })
      expect(res.status).toBe(200)
      await res.text()
    } finally {
      unsubscribe()
    }

    expect(events.map((event) => event.data.type)).toEqual([
      'message_start',
      'message_done',
    ])
    expect(events.every((event) => event.event === 'chat')).toBe(true)
    expect(events[0].data.sessionId).toBe('session-1')
    expect(events[1].data.sessionId).toBe('session-1')
    expect(typeof events[1].data.timestamp).toBe('number')
  })
})
