import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs'
import { join } from 'node:path'

export type FleetAgent = {
  name: string
  status: string
  lastRun: number | null
  lastSeen: number | null
  detail?: string
}

const DEFAULT_RUN_DIR = join(process.cwd(), 'ops', 'run')
const HEALTH_DIR_RE = /^fleet-inputs-\d{4}-\d{2}-\d{2}$/
const HEALTH_KEYS = new Set([
  'gateway',
  'dashboard',
  'twenty',
  'buzz',
  'ollama',
  'tailnet',
  'primary',
  'fallback',
])
const ORDER = [
  'gateway',
  'dashboard',
  'twenty',
  'buzz',
  'ollama',
  'tailnet',
  'primary',
  'fallback',
]

/**
 * Read the latest fleet health snapshot written by the nightly
 * fleet-health-monitor under ops/run/fleet-inputs-<date>/health.json.
 */
export function readFleetAgents(
  runDir: string = DEFAULT_RUN_DIR,
): Array<FleetAgent> {
  let names: Array<string>
  try {
    if (!existsSync(runDir)) return []
    names = readdirSync(runDir, { withFileTypes: true })
      .filter((entry) => entry.isDirectory() && HEALTH_DIR_RE.test(entry.name))
      .map((entry) => entry.name)
      .sort()
      .reverse()
  } catch {
    return []
  }

  for (const dir of names) {
    const file = join(runDir, dir, 'health.json')
    if (!existsSync(file)) continue
    try {
      const raw = JSON.parse(readFileSync(file, 'utf8')) as Record<
        string,
        unknown
      >
      const generated =
        typeof raw.generated_at === 'string'
          ? Date.parse(raw.generated_at)
          : Number.NaN
      const lastRun = Number.isFinite(generated) ? generated : null
      const lastSeen = lastRun ?? Math.round(statSync(file).mtimeMs)
      const agents: Array<FleetAgent> = []
      const seen = new Set<string>()
      for (const key of [...ORDER, ...Object.keys(raw)]) {
        if (seen.has(key) || !HEALTH_KEYS.has(key)) continue
        seen.add(key)
        const value = raw[key]
        if (typeof value !== 'string' || value.length === 0) continue
        agents.push({
          name: key,
          status: value,
          lastRun,
          lastSeen,
          ...(key === 'fallback' ? { detail: value } : {}),
        })
      }
      return agents
    } catch {
      // Corrupt snapshot — fall back to the previous day.
      continue
    }
  }
  return []
}
