import { useQuery } from '@tanstack/react-query'
import type { SessionMeta } from '@/screens/chat/types'
import { chatQueryKeys } from '@/screens/chat/chat-queries'

async function fetchSessions(): Promise<Array<SessionMeta>> {
  const res = await fetch('/api/sessions')
  if (!res.ok) throw new Error(`HTTP ${res.status}`)
  const data = await res.json()
  return Array.isArray(data?.sessions)
    ? data.sessions
    : Array.isArray(data)
      ? data
      : []
}

export function useSessions(options?: { refetchInterval?: number }) {
  return useQuery({
    queryKey: chatQueryKeys.sessions,
    queryFn: fetchSessions,
    staleTime: 10_000,
    ...(options?.refetchInterval
      ? { refetchInterval: options.refetchInterval }
      : {}),
  })
}
