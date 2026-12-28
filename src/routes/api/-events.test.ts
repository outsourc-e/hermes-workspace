import { afterEach, describe, expect, it, vi } from 'vitest'

vi.mock('@tanstack/react-router', () => ({
  createFileRoute: (_path: string) => (opts: unknown) => opts,
}))

afterEach(() => {
  delete process.env.HERMES_PASSWORD
})

describe('GET /api/events', () => {
  it('rejects unknown peer when no password is set (fail closed)', async () => {
    delete process.env.HERMES_PASSWORD
    const { Route } = await import('./events')
    const get = (
      Route as unknown as {
        server: {
          handlers: {
            GET: (ctx: { request: Request }) => Promise<Response>
          }
        }
      }
    ).server.handlers.GET

    const res = await get({
      request: new Request('http://localhost/api/events'),
    })

    expect(res.status).toBe(401)
  })
})
