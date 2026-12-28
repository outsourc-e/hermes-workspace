import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'

export type AiProtectAuditEvent = {
  ts: number
  kind: string
  domain?: string
  substitutions: number
}

export type AiProtectAuditStatus = {
  lastEventAt: number | null
  events24h: number
  count: number
}

const MAX_LINES = 500
const RECENT_LIMIT = 50
const DAY_MS = 24 * 60 * 60 * 1000

// Env override keeps tests off the repo's ops/state file.
function auditFile(): string {
  return (
    process.env.HERMES_AI_PROTECT_AUDIT_FILE ??
    join(process.cwd(), 'ops', 'state', 'ai-protect-audit.jsonl')
  )
}

function parseTs(value: unknown): number {
  if (typeof value === 'number' && Number.isFinite(value)) return value
  if (typeof value === 'string') {
    const parsed = Date.parse(value)
    if (Number.isFinite(parsed)) return parsed
  }
  return Date.now()
}

export function normalizeAuditEvent(raw: unknown): AiProtectAuditEvent | null {
  if (!raw || typeof raw !== 'object') return null
  const r = raw as Record<string, unknown>
  return {
    ts: parseTs(r.ts ?? r.timestamp),
    kind: typeof r.kind === 'string' && r.kind ? r.kind : 'substitution',
    ...(typeof r.domain === 'string' ? { domain: r.domain } : {}),
    substitutions:
      typeof r.substitutions === 'number' && Number.isFinite(r.substitutions)
        ? r.substitutions
        : 0,
  }
}

function readLines(file: string): Array<string> {
  try {
    if (!existsSync(file)) return []
    return readFileSync(file, 'utf8')
      .split('\n')
      .filter((line) => line.trim().length > 0)
  } catch {
    return []
  }
}

export function appendAiProtectAudit(
  events: Array<AiProtectAuditEvent>,
  file: string = auditFile(),
): number {
  if (events.length === 0) return 0
  try {
    const lines = readLines(file)
    const added = events.map((event) => JSON.stringify(event))
    const next = [...lines, ...added]
    const kept = next.length > MAX_LINES ? next.slice(-MAX_LINES) : next
    mkdirSync(dirname(file), { recursive: true })
    writeFileSync(file, `${kept.join('\n')}\n`, 'utf8')
    return added.length
  } catch {
    // Best-effort persistence — never fail the receipt POST.
    return 0
  }
}

export function readAiProtectAudit(
  file: string = auditFile(),
  now: number = Date.now(),
): { events: Array<AiProtectAuditEvent>; status: AiProtectAuditStatus } {
  const parsed: Array<AiProtectAuditEvent> = []
  for (const line of readLines(file)) {
    try {
      const event = normalizeAuditEvent(JSON.parse(line))
      if (event) parsed.push(event)
    } catch {
      // Skip corrupt line.
    }
  }
  const lastEventAt = parsed.length
    ? parsed.reduce((max, event) => Math.max(max, event.ts), -Infinity)
    : null
  const events24h = parsed.filter((event) => event.ts >= now - DAY_MS).length
  return {
    events: parsed.slice(-RECENT_LIMIT),
    status: { lastEventAt, events24h, count: parsed.length },
  }
}
