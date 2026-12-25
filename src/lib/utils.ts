import { clsx } from 'clsx'
import { twMerge } from 'tailwind-merge'
import type { ClassValue } from 'clsx'

export function cn(...inputs: Array<ClassValue>) {
  return twMerge(clsx(inputs))
}

/**
 * Extracts a human-readable error message from a failed fetch Response.
 * Tries JSON `error`/`message`, then the raw body, then statusText/fallback.
 */
export async function readError(
  res: Response,
  fallback = 'Request failed',
): Promise<string> {
  try {
    const data = await res.json()
    if (data?.error) return String(data.error)
    if (data?.message) return String(data.message)
    return JSON.stringify(data)
  } catch {
    try {
      return await res.text()
    } catch {
      return res.statusText || fallback
    }
  }
}

/** Parses a finite percentage number from a number or numeric string; null otherwise. */
export function readPercent(value: unknown): number | null {
  if (typeof value === 'number' && Number.isFinite(value)) return value
  if (typeof value === 'string') {
    const parsed = Number(value)
    if (Number.isFinite(parsed)) return parsed
  }
  return null
}
