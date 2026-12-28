import { createElement } from 'react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, renderHook } from '@testing-library/react'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'

import { chatQueryKeys } from '../chat-queries'
import { useRealtimeEvents } from './use-realtime-events'
import type { ReactNode } from 'react'

class MockEventSource {
  static instances: Array<MockEventSource> = []
  url: string
  closed = false
  private listeners = new Map<string, Set<(event: MessageEvent) => void>>()

  constructor(url: string) {
    this.url = url
    MockEventSource.instances.push(this)
  }

  addEventListener(type: string, listener: (event: MessageEvent) => void) {
    if (!this.listeners.has(type)) this.listeners.set(type, new Set())
    this.listeners.get(type)?.add(listener)
  }

  removeEventListener(type: string, listener: (event: MessageEvent) => void) {
    this.listeners.get(type)?.delete(listener)
  }

  close() {
    this.closed = true
  }

  emit(type: string, data: string) {
    for (const listener of this.listeners.get(type) ?? []) {
      listener({ data } as MessageEvent)
    }
  }
}

beforeEach(() => {
  MockEventSource.instances = []
  vi.stubGlobal('EventSource', MockEventSource)
})

afterEach(() => {
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('useRealtimeEvents', () => {
  it('invalidates sessions and active history on chat events and closes on unmount', () => {
    const queryClient = new QueryClient()
    const invalidateSpy = vi
      .spyOn(queryClient, 'invalidateQueries')
      .mockResolvedValue(undefined)
    const wrapper = ({ children }: { children: ReactNode }) =>
      createElement(QueryClientProvider, { client: queryClient }, children)

    const { unmount } = renderHook(
      () => useRealtimeEvents({ friendlyId: 'friendly-1', sessionKey: 'session-1' }),
      { wrapper },
    )

    const source = MockEventSource.instances[0]
    expect(source.url).toBe('/api/events')

    act(() => {
      source.emit(
        'chat',
        JSON.stringify({
          type: 'message_done',
          sessionId: 'session-1',
          timestamp: Date.now(),
        }),
      )
    })

    expect(invalidateSpy).toHaveBeenCalledWith({
      queryKey: chatQueryKeys.sessions,
    })
    expect(invalidateSpy).toHaveBeenCalledWith({
      queryKey: chatQueryKeys.history('friendly-1', 'session-1'),
    })

    unmount()
    expect(source.closed).toBe(true)
  })
})
