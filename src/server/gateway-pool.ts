/**
 * Failover gateway pool (feature-flagged).
 *
 * HERMES_POOL_URLS=http://127.0.0.1:8642,http://127.0.0.1:8643
 *
 * Empty or a single URL leaves the pool off; resolveGatewayUrl() returns the
 * caller's default gateway URL unchanged. With two or more URLs, requests pick
 * the first healthy gateway in list order. Health is probed lazily via
 * GET /health and cached for a short TTL without blocking the request.
 *
 * shortcut: failover happens between requests only, never mid-SSE-stream,
 * because reconnecting after partial output would drop emitted tokens.
 */

const HEALTH_TTL_MS = 10_000
const PROBE_TIMEOUT_MS = 2_000

type HealthState = { healthy: boolean; checkedAt: number }

const health = new Map<string, HealthState>()
let probeInFlight: Promise<void> | null = null
let lastProbeAt = 0
let retryCursor = 0

function normalizeUrl(raw: string): string {
  return raw.trim().replace(/\/+$/, '')
}

export function parsePoolUrls(
  raw: string | undefined = process.env.HERMES_POOL_URLS,
): Array<string> {
  if (!raw) return []
  const urls: Array<string> = []
  for (const part of raw.split(',')) {
    const url = normalizeUrl(part)
    if (url && !urls.includes(url)) urls.push(url)
  }
  return urls
}

function poolUrls(): Array<string> {
  const urls = parsePoolUrls()
  return urls.length >= 2 ? urls : []
}

function isDown(url: string, now: number): boolean {
  const state = health.get(url)
  return !!state && !state.healthy && now - state.checkedAt < HEALTH_TTL_MS
}

async function probePool(urls: Array<string>): Promise<void> {
  const token = process.env.HERMES_API_TOKEN
  const headers = token ? { Authorization: `Bearer ${token}` } : undefined
  const startedAt = Date.now()
  await Promise.all(
    urls.map(async (url) => {
      let healthy = false
      try {
        const res = await fetch(`${url}/health`, {
          headers,
          signal: AbortSignal.timeout(PROBE_TIMEOUT_MS),
        })
        healthy = res.ok
      } catch {
        healthy = false
      }
      // A connection failure recorded after this probe started wins.
      const prev = health.get(url)
      if (!prev || prev.checkedAt < startedAt) {
        health.set(url, { healthy, checkedAt: Date.now() })
      }
    }),
  )
  lastProbeAt = Date.now()
}

/** Probe every pool URL once and cache the results. Never rejects. */
export function refreshGatewayPoolHealth(): Promise<void> {
  if (poolUrls().length === 0) return Promise.resolve()
  if (probeInFlight) return probeInFlight
  probeInFlight = probePool(poolUrls()).finally(() => {
    probeInFlight = null
  })
  return probeInFlight
}

function ensureFreshProbe(): void {
  if (probeInFlight) return
  if (lastProbeAt && Date.now() - lastProbeAt < HEALTH_TTL_MS) return
  void refreshGatewayPoolHealth().catch(() => undefined)
}

export function resolveGatewayUrl(defaultUrl: string): string {
  const urls = poolUrls()
  if (urls.length === 0) return defaultUrl
  ensureFreshProbe()
  const now = Date.now()
  const healthy = urls.find((url) => !isDown(url, now))
  return healthy ?? urls[retryCursor % urls.length]
}

export function reportGatewayConnectionFailure(url: string): void {
  const urls = poolUrls()
  if (urls.length === 0) return
  const idx = urls.indexOf(url)
  if (idx < 0) return
  health.set(url, { healthy: false, checkedAt: Date.now() })
  retryCursor = (idx + 1) % urls.length
  console.warn(
    `[gateway-pool] ${url} connection failed — rotating gateway to ${urls[retryCursor]}`,
  )
}

export function resetGatewayPoolForTests(): void {
  health.clear()
  probeInFlight = null
  lastProbeAt = 0
  retryCursor = 0
}
