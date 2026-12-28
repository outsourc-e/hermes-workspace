import { useEffect } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { chatQueryKeys } from '../chat-queries'

type UseRealtimeEventsOptions = {
  friendlyId: string
  sessionKey: string
  enabled?: boolean
}

export function useRealtimeEvents({
  friendlyId,
  sessionKey,
  enabled = true,
}: UseRealtimeEventsOptions) {
  const queryClient = useQueryClient()

  useEffect(() => {
    if (!enabled || typeof EventSource === 'undefined') return
    const source = new EventSource('/api/events')

    const handleChatEvent = () => {
      void queryClient.invalidateQueries({ queryKey: chatQueryKeys.sessions })
      if (friendlyId && sessionKey && sessionKey !== 'new') {
        void queryClient.invalidateQueries({
          queryKey: chatQueryKeys.history(friendlyId, sessionKey),
        })
      }
    }

    source.addEventListener('chat', handleChatEvent)

    return () => {
      source.removeEventListener('chat', handleChatEvent)
      source.close()
    }
  }, [enabled, friendlyId, queryClient, sessionKey])
}
