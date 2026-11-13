#!/bin/bash
# worker-reaper.sh — kill orphaned Hermes managed workers for one profile.
#
# Why this exists (2026-11-12 incident): run-*.sh watchdogs send SIGTERM to the
# `hermes` CLI they launched. The CLI spawns an `agent.managed_worker` that is
# supervised by the gateway (PPID is the gateway, not the CLI), so the worker
# survives the kill. Observed: the chief-of-staff worker from the 05:15 run was
# still issuing 50-63k-token requests at 09:50 (4h38m), and the fleet-health
# worker from 06:15 was still running at 09:50 (3h38m). Both held the single
# Ollama slot, so no other job could run.
#
# Usage:  worker-reaper.sh <profile> [min_age_seconds] [--dry-run]
#   <profile>          e.g. chief-of-staff, fleet-health-monitor
#   min_age_seconds    only kill workers at least this old (default 0)
#   --dry-run          report without killing
#
# Safe by construction:
#   - matches only `agent.managed_worker` processes
#   - only those whose HERMES_HOME is ~/.hermes/profiles/<profile>
#   - never touches the `hermes` CLI, the gateway, or other profiles
# Exit: 0 always (best effort), 1 only with --strict and survivors remain.
set -u
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

PROFILE="${1:?usage: worker-reaper.sh <profile> [min_age_seconds] [--dry-run]}"
MIN_AGE="${2:-0}"
DRY=0
STRICT=0
for a in "$@"; do
  case "$a" in --dry-run) DRY=1;; --strict) STRICT=1;; esac
done
case "$MIN_AGE" in ''|*[!0-9]*) MIN_AGE=0;; esac

HOME_DIR="${HERMES_REAL_HOME:-$HOME}/.hermes/profiles/$PROFILE"
killed=0; checked=0; survivors=0

# macOS ps has no `etimes`; parse `etime` ([[dd-]hh:]mm:ss) into seconds.
# Without this the age gate silently evaluated to 0 and never protected
# younger workers (>1h pre-night reaping would never fire).
_age_seconds() {
  ps -o etime= -p "$1" 2>/dev/null | tr -d ' ' | awk -F'[-:]' '
    NF==4 { print $1*86400 + $2*3600 + $3*60 + $4; next }
    NF==3 { print $1*3600 + $2*60 + $3; next }
    NF==2 { print $1*60 + $2; next }
    { print 0 }'
}

for pid in $(pgrep -f "agent\.managed_worker" 2>/dev/null); do
  [ "$pid" = "$$" ] && continue
  # Match the profile via the worker's environment (not its cwd).
  envline=$(ps eww -p "$pid" 2>/dev/null) || continue
  printf '%s' "$envline" | tr ' ' '\n' | grep -qx "HERMES_HOME=$HOME_DIR" || continue
  checked=$((checked+1))
  age=$(_age_seconds "$pid")
  case "$age" in ''|*[!0-9]*) age=0;; esac
  [ "$age" -lt "$MIN_AGE" ] && continue
  if [ "$DRY" = "1" ]; then
    echo "WOULD-KILL profile=$PROFILE pid=$pid age=${age}s"
    continue
  fi
  echo "REAP profile=$PROFILE pid=$pid age=${age}s"
  kill -TERM "$pid" 2>/dev/null || true
  for _ in 1 2 3 4 5 6; do
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  if kill -0 "$pid" 2>/dev/null; then
    echo "REAP profile=$PROFILE pid=$pid still alive after TERM — KILL"
    kill -9 "$pid" 2>/dev/null || true
    sleep 1
  fi
  kill -0 "$pid" 2>/dev/null || killed=$((killed+1))
done

if [ "$STRICT" = "1" ]; then
  for pid in $(pgrep -f "agent\.managed_worker" 2>/dev/null); do
    envline=$(ps eww -p "$pid" 2>/dev/null) || continue
    printf '%s' "$envline" | tr ' ' '\n' | grep -qx "HERMES_HOME=$HOME_DIR" && survivors=$((survivors+1))
  done
fi

[ "$DRY" = "0" ] && echo "reaper: profile=$PROFILE checked=$checked killed=$killed survivors=$survivors"
[ "$STRICT" = "1" ] && [ "$survivors" -gt 0 ] && exit 1
exit 0
