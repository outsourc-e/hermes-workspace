import { afterEach, describe, expect, it, vi } from 'vitest'

import { streamChat } from './hermes-api'

function createStreamResponse(chunks: Array<string>): Response {
  const encoder = new TextEncoder()
  return new Response(
    new ReadableStream({
      start(controller) {
        for (const chunk of chunks) {
          controller.enqueue(encoder.encode(chunk))
        }
        controller.close()
      },
    }),
    {
      headers: {
        'Content-Type': 'text/event-stream',
      },
    },
  )
}

afterEach(() => {
  vi.unstubAllGlobals()
})

describe('streamChat SSE event-type reset', () => {
  it('does not reuse a prior event: type for a data-only chunk after a blank line', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async () =>
        createStreamResponse([
          'event: token\ndata: {"a":1}\n\n',
          'data: {"b":2}\n\n',
        ]),
      ),
    )

    const events: Array<{ event: string; data: Record<string, unknown> }> = []
    await streamChat(
      's1',
      { message: 'hi' },
      { onEvent: (payload) => events.push(payload) },
    )

    expect(events).toEqual([
      { event: 'token', data: { a: 1 } },
      { event: 'message', data: { b: 2 } },
    ])
  })

  it('does not reuse a prior event: type after a data: [DONE] marker', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async () =>
        createStreamResponse([
          'event: token\ndata: [DONE]\ndata: {"b":2}\n\n',
        ]),
      ),
    )

    const events: Array<{ event: string; data: Record<string, unknown> }> = []
    await streamChat(
      's1',
      { message: 'hi' },
      { onEvent: (payload) => events.push(payload) },
    )

    expect(events).toEqual([{ event: 'message', data: { b: 2 } }])
  })
})
