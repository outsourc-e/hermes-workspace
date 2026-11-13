#!/bin/bash
# failure-reason.sh — turn a failed agent run into a cause, not an exit code.
#
# 2026-11-14: three night jobs failed with "hermes exited rc=130", which reads
# like a model problem. The logs actually said
#   Computer slept for 952s during a model request
#   Turn ended: reason=interrupted_during_api_call(session_turn_lease_lost)
# i.e. the host slept. The ledger and the kanban card both recorded the useless
# version, so the real cause was invisible until the agent logs were read by hand.
#
# Usage: failure-reason.sh <rc> [logfile] [output-file]
# Prints one line suitable for `run-guard.sh` / `kb_fail`.
set -u
rc="${1:-1}"
log="${2:-}"
out="${3:-}"
scan() {
  { [ -n "$log" ] && [ -f "$log" ] && tail -120 "$log" 2>/dev/null
    [ -n "$out" ] && [ -f "$out" ] && tail -20 "$out" 2>/dev/null
  } | grep -aiE "session_turn_lease_lost|Computer slept|Operation interrupted"
}
if scan | grep -qi "Computer slept\|session_turn_lease_lost"; then
  echo "host slept during the model request (rc=$rc) — check 'ops/bin/night-power.sh status'; caffeinate must cover the window"
  exit 0
fi
if scan | grep -qi "Operation interrupted"; then
  echo "model response interrupted before it finished (rc=$rc) — host sleep, gateway restart, or a competing session"
  exit 0
fi
if { [ -n "$log" ] && [ -f "$log" ] && tail -120 "$log" 2>/dev/null | grep -qi "Gateway disconnected"; } ; then
  echo "gateway disconnected mid-turn (rc=$rc)"
  exit 0
fi
case "$rc" in
  124|137|143) echo "watchdog timeout after the slot closed (rc=$rc)";;
  127)         echo "hermes binary not found (rc=127)";;
  130)         echo "turn aborted by SIGINT/lease loss (rc=130) — no reason in the log tail";;
  *)           echo "hermes exited rc=$rc";;
esac
