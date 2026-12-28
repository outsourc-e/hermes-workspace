import { createElement } from 'react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, renderHook } from '@testing-library/react'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'

import { useChatStore } from '../../../stores/chat-store'
import { chatQueryKeys } from '../chat-queries'
import { useRealtimeChatHistory } from './use-realtime-chat-history'
import type { ReactNode } from 'react'
import type { ChatMessage } from '../types'

const originalMergeHistoryMessages = useChatStore.getState().mergeHistoryMessages

afterEach(() => {
  useChatStore.setState({ mergeHistoryMessages: originalMergeHistoryMessages })
  useChatStore.getState().clearSession('m17c-session')
  useChatStore.getState().clearStreamingSession('m17c-session')
})

describe('useRealtimeChatHistory M17c merge budget', () => {
  it('does not re-merge full history per chunk and merges once on done', () => {
    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    })
    const historyMessages: Array<ChatMessage> = [
      {
        id: 'h1',
        role: 'user',
        timestamp: 1_700_000_000_000,
        content: [{ type: 'text', text: 'hello' }],
      },
    ]
    queryClient.setQueryData(
      chatQueryKeys.history('m17c-friendly', 'm17c-session'),
      { sessionKey: 'm17c-session', messages: historyMessages },
    )

    const mergeSpy = vi.fn(originalMergeHistoryMessages)
    useChatStore.setState({ mergeHistoryMessages: mergeSpy })
    const wrapper = ({ children }: { children: ReactNode }) =>
      createElement(QueryClientProvider, { client: queryClient }, children)

    const { unmount } = renderHook(
      () =>
        useRealtimeChatHistory({
          sessionKey: 'm17c-session',
          friendlyId: 'm17c-friendly',
          historyMessages,
        }),
      { wrapper },
    )

    const callsAfterMount = mergeSpy.mock.calls.length

    act(() => {
      for (let i = 0; i < 5; i += 1) {
        useChatStore.getState().processEvent({
          type: 'chunk',
          text: `chunk-${i}`,
          fullReplace: true,
          sessionKey: 'm17c-session',
          runId: 'run-1',
        })
      }
    })
    expect(mergeSpy.mock.calls.length).toBe(callsAfterMount)

    act(() => {
      useChatStore.getState().processEvent({
        type: 'done',
        state: 'complete',
        sessionKey: 'm17c-session',
        runId: 'run-1',
        message: {
          role: 'assistant',
          content: [{ type: 'text', text: 'reply' }],
        },
      })
    })
    expect(mergeSpy.mock.calls.length).toBe(callsAfterMount + 1)

    unmount()
  })
})
