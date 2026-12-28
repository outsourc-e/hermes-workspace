export const CHAT_COMPOSER_PREFILL_STORAGE_KEY = 'hermes.pending-composer-prefill'

export function requestComposerPrefill(text: string) {
  if (!text.trim() || typeof window === 'undefined') return
  try {
    window.sessionStorage.setItem(CHAT_COMPOSER_PREFILL_STORAGE_KEY, text)
  } catch {
    // Ignore storage write failures.
  }
}

export function consumeComposerPrefill(): string | null {
  if (typeof window === 'undefined') return null
  try {
    const text = window.sessionStorage.getItem(CHAT_COMPOSER_PREFILL_STORAGE_KEY)
    window.sessionStorage.removeItem(CHAT_COMPOSER_PREFILL_STORAGE_KEY)
    return text && text.trim().length > 0 ? text : null
  } catch {
    return null
  }
}

export function resolveComposerInitialValue(draftStorageKey: string): {
  value: string
  fromPrefill: boolean
} {
  const prefill = consumeComposerPrefill()
  if (prefill) {
    try {
      // Mirror the prefill into the draft slot so StrictMode's double effect keeps it.
      window.sessionStorage.setItem(draftStorageKey, prefill)
    } catch {
      // Ignore storage write failures.
    }
    return { value: prefill, fromPrefill: true }
  }
  try {
    return {
      value: window.sessionStorage.getItem(draftStorageKey) ?? '',
      fromPrefill: false,
    }
  } catch {
    return { value: '', fromPrefill: false }
  }
}
