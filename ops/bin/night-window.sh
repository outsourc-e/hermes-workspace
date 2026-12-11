#!/bin/bash
# night-window.sh — single source of truth for the night-only window (2026-12-08).
#
# Sourced by run-night-agent.sh, run-chief-of-staff.sh, run-product-intel.sh and
# run-fleet-health.sh. START is inclusive, END exclusive. NOW_HOUR still overrides
# the clock for hermetic tests (test-cron-gate.sh).
NIGHT_START_HOUR="${NIGHT_START_HOUR:-0}"
NIGHT_END_HOUR="${NIGHT_END_HOUR:-7}"
_WINDOW_CONF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/config/window.env"
[ -f "$_WINDOW_CONF" ] && . "$_WINDOW_CONF"

in_night_window() {
  local h="${1:-$(date +%H)}"
  h=$((10#$h))
  [ "$h" -ge "$NIGHT_START_HOUR" ] && [ "$h" -lt "$NIGHT_END_HOUR" ]
}

# Seconds left before the window closes; 0 when it is already closed.
night_budget_seconds() {
  local now end
  now=$((10#$(date +%H) * 3600 + 10#$(date +%M) * 60 + 10#$(date +%S)))
  end=$((NIGHT_END_HOUR * 3600))
  [ "$end" -gt "$now" ] && echo $((end - now)) || echo 0
}

# Cap an existing TIMEOUT_SECS so a slow run cannot bleed into the day; the
# runners' existing watchdog turns that into the normal exit-9 timeout path.
night_cap_timeout() {
  local cap
  [ "${FORCE:-0}" = "1" ] && { echo "$1"; return 0; }
  cap=$(night_budget_seconds)
  [ "$cap" -gt 0 ] && [ "$cap" -lt "$1" ] && echo "$cap" || echo "$1"
}
