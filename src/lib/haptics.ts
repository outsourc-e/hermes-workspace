export function hapticTap() {
  try {
    (
      navigator.vibrate as ((pattern: VibratePattern) => boolean) | undefined
    )?.(8)
  } catch {}
}
