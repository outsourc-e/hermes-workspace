import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

vi.mock('@tanstack/react-router', () => ({
  createFileRoute: (_path: string) => (opts: unknown) => opts,
}))

vi.mock('@tanstack/react-start', () => ({
  json: (body: unknown, init?: ResponseInit) =>
    new Response(JSON.stringify(body), {
      ...(init || {}),
      headers: { 'Content-Type': 'application/json', ...(init?.headers || {}) },
    }),
}))

type Handlers = {
  GET: (ctx: { request: Request }) => Response | Promise<Response>
  POST: (ctx: { request: Request }) => Response | Promise<Response>
}

async function getHandlers(): Promise<Handlers> {
  const { Route } = await import('./audit')
  return (Route as unknown as { server: { handlers: Handlers } }).server
    .handlers
}

function localRequest(url: string, init?: RequestInit): Request {
  const req = new Request(url, init)
  ;(req as unknown as { remoteAddress?: string }).remoteAddress = '127.0.0.1'
  return req
}

const base = 'http://127.0.0.1:3001/api/ai-protect/audit'
let tempDir = ''

beforeEach(() => {
  delete process.env.HERMES_PASSWORD
  tempDir = mkdtempSync(join(tmpdir(), 'ai-protect-audit-'))
  process.env.HERMES_AI_PROTECT_AUDIT_FILE = join(
    tempDir,
    'nested',
    'ai-protect-audit.jsonl',
  )
})

afterEach(() => {
  delete process.env.HERMES_PASSWORD
  delete process.env.HERMES_AI_PROTECT_AUDIT_FILE
  rmSync(tempDir, { recursive: true, force: true })
})

describe('/api/ai-protect/audit', () => {
  it('rejects unknown peers on GET and POST (fail closed)', async () => {
    delete process.env.HERMES_PASSWORD
    const handlers = await getHandlers()

    const req = new Request(base)
    const getRes = await handlers.GET({ request: req })
    expect(getRes.status).toBe(401)
    expect(await getRes.json()).toEqual({
      ok: false,
      error: 'Unauthorized',
    })

    const postRes = await handlers.POST({
      request: new Request(base, {
        method: 'POST',
        body: JSON.stringify({ events: [] }),
      }),
    })
    expect(postRes.status).toBe(401)
  })

  it('reads gracefully when the audit file and dir do not exist', async () => {
    const handlers = await getHandlers()
    const res = await handlers.GET({ request: localRequest(base) })
    expect(res.status).toBe(200)
    expect(await res.json()).toEqual({
      ok: true,
      events: [],
      status: { lastEventAt: null, events24h: 0, count: 0 },
    })
  })

  it('persists receipts as JSONL and reads them back with derived status', async () => {
    const handlers = await getHandlers()
    const now = Date.now()
    const old = now - 48 * 60 * 60 * 1000

    const postRes = await handlers.POST({
      request: localRequest(base, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          events: [
            { ts: old, kind: 'substitution', domain: 'chatgpt.com', substitutions: 1 },
            { ts: now - 1000, kind: 'substitution', domain: 'claude.ai', substitutions: 3 },
            { foo: 'bar' },
          ],
        }),
      }),
    })
    expect(postRes.status).toBe(200)
    expect(await postRes.json()).toEqual({ ok: true, stored: 3 })

    const file = process.env.HERMES_AI_PROTECT_AUDIT_FILE as string
    const lines = readFileSync(file, 'utf8')
      .trim()
      .split('\n')
      .map((line) => JSON.parse(line) as Record<string, unknown>)
    expect(lines).toHaveLength(3)
    expect(lines[1]).toMatchObject({
      domain: 'claude.ai',
      substitutions: 3,
      kind: 'substitution',
    })

    const getRes = await handlers.GET({ request: localRequest(base) })
    expect(getRes.status).toBe(200)
    const data = await getRes.json()
    expect(data.ok).toBe(true)
    expect(data.events).toHaveLength(3)
    expect(data.status.count).toBe(3)
    expect(data.status.events24h).toBe(2)
    expect(data.status.lastEventAt).toBeGreaterThanOrEqual(now - 1000)
  })

  it('trims oldest lines beyond 500 and returns the last 50 events', async () => {
    const handlers = await getHandlers()
    const now = Date.now()
    const events = Array.from({ length: 510 }, (_, i) => ({
      ts: now - (510 - i) * 1000,
      kind: 'substitution',
      domain: 'chatgpt.com',
      substitutions: i,
    }))
    const postRes = await handlers.POST({
      request: localRequest(base, {
        method: 'POST',
        body: JSON.stringify({ events }),
      }),
    })
    expect(postRes.status).toBe(200)

    const file = process.env.HERMES_AI_PROTECT_AUDIT_FILE as string
    const lines = readFileSync(file, 'utf8').trim().split('\n')
    expect(lines).toHaveLength(500)
    expect(JSON.parse(lines[0]).substitutions).toBe(10)

    const getRes = await handlers.GET({ request: localRequest(base) })
    const data = await getRes.json()
    expect(data.events).toHaveLength(50)
    expect(data.events[49].substitutions).toBe(509)
    expect(data.status.count).toBe(500)
  })

  it('rejects malformed JSON and non-array events', async () => {
    const handlers = await getHandlers()
    const badJson = await handlers.POST({
      request: localRequest(base, { method: 'POST', body: '{bad' }),
    })
    expect(badJson.status).toBe(400)

    const badBody = await handlers.POST({
      request: localRequest(base, {
        method: 'POST',
        body: JSON.stringify({ events: 'nope' }),
      }),
    })
    expect(badBody.status).toBe(400)
  })
})
