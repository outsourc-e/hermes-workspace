#!/bin/bash
# night-power.sh — hold the Mac awake for the fleet's model windows.
#
# 2026-11-14 incident (why this exists): AC idle sleep was 1 minute. The Mac
# slept 952 s inside competitor-scout's first model request and 996 s inside its
# retry. Hermes tolerates the wall-clock gap, but the session turn lease expires,
# so the turn aborts with "interrupted_during_api_call(session_turn_lease_lost)"
# and the CLI exits 130. That single cause killed competitor-scout,
# partner-radar and chief-of-staff that night — three jobs, all logged as
# "hermes exited rc=130", which looked like a model problem and was not.
#
# Usage: night-power.sh start [seconds]   default 21600 (01:35 -> 07:35)
#        night-power.sh status
#
# `caffeinate -i -s` prevents idle system sleep on AC power and on battery until
# the timer expires; it does not disable sleep for a closed lid, so the failure
# mode is degraded (a sleep still aborts the turn) rather than hidden.

set -u
secs="${2:-21600}"
case "$secs" in ''|*[!0-9]*) echo "usage: $0 start [seconds] | status" >&2; exit 2;; esac

# PIDs of live assertions we own (exact flag order written by `start`).
ours() { pgrep -f "caffeinate -i -s -t [0-9]+" 2>/dev/null; }

case "${1:-status}" in
  start)
    if [ -n "$(ours)" ]; then
      echo "night-power: already held (pid $(ours | tr '\n' ' '))"
      exit 0
    fi
    nohup caffeinate -i -s -t "$secs" >/dev/null 2>&1 &
    pid=$!
    sleep 1
    if kill -0 "$pid" 2>/dev/null; then
      echo "night-power: holding for ${secs}s (pid $pid)"
      exit 0
    fi
    echo "night-power: FAILED to hold (caffeinate exited)" >&2
    exit 1
    ;;
  status)
    pid="$(ours | head -1)"
    if [ -n "$pid" ]; then
      echo "night-power: held by pid $pid"
      exit 0
    fi
    echo "night-power: NOT held (the Mac can idle-sleep mid-request)"
    exit 1
    ;;
  stop)
    for p in $(ours); do kill "$p" 2>/dev/null; done
    echo "night-power: released"
    ;;
  *)
    echo "usage: $0 start [seconds] | status | stop" >&2; exit 2;;
esac
