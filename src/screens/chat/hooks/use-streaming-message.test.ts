import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, renderHook } from '@testing-library/react'

import { useStreamingMessage } from './use-streaming-message'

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
  vi.restoreAllMocks()
})

describe('useStreamingMessage markFailed', () => {
  it('aborts the active stream when an error event fails the run', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async () =>
        createStreamResponse([
          'event: error\ndata: {"message":"stream exploded"}\n\n',
        ]),
      ),
    )
    const abortSpy = vi.spyOn(AbortController.prototype, 'abort')
    const onError = vi.fn()

    const { result, unmount } = renderHook(() =>
      useStreamingMessage({ onError }),
    )

    await act(async () => {
      await result.current.startStreaming({
        sessionKey: 's1',
        friendlyId: 'f1',
        message: 'hi',
        idempotencyKey: 'test-key',
      })
    })

    expect(onError).toHaveBeenCalledWith('stream exploded')
    expect(result.current.error).toBe('stream exploded')
    expect(abortSpy).toHaveBeenCalled()

    unmount()
  })
})
