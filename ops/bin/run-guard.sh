#!/usr/bin/env bash
# run-guard.sh — backlog-prevention guard for nightly/daily jobs (2026-11-09).
#
# Contract (owner decision 2026-11-09):
#   A failed or skipped nightly/daily job must NOT leave a backlog:
#     1. its partial output files are quarantined (ops/run/quarantine/<stamp>/)
#        and purged next run of the daily cache purge — no visible debt
#     2. its auto-created kanban card for today is DELETED, not blocked
#     3. one line lands in ops/run/skip-ledger.jsonl (the only audit trail)
#     4. the wrapper exits 0 so launchd never retry-spins
#
# Usage:
#   run-guard.sh fail <jobkey> <rc> [reason]
#       jobkey  : "$AGENT" (agent/night agent key of the job)
#       rc      : the failing exit code
#       reason  : free text; everything matching the job's artifact globs
#                 (a today-dated file in the artifacts dir) is quarantined.
#   run-guard.sh pass <jobkey>        # record success stamp (last-success marker)
#   run-guard.sh skipped <jobkey> <rc> [reason]  # no-artifact path (gate refused)

set -u
# Derive the tree from this script's location so the guard is portable and stays
# hermetic inside test fixtures (previously a hardcoded /Users/… path caused
# quarantines to land in the real workspace during battery runs).
RUN_DIR="${RUN_DIR:-$(cd "$(dirname "$0")/.." && pwd)/run}"
mkdir -p "$RUN_DIR"
RESEARCH_DIR="${RESEARCH_DIR:-$(cd "$RUN_DIR/../.." && pwd)/docs/ops/research}"
LEDGER="$RUN_DIR/skip-ledger.jsonl"
TODAY="$(date +%F)"
STAMP="$(date +%F_$(date +%H.%M.%S))"

ledger() { # kind jobkey rc reason extra
  python3 - "$@" >>"$LEDGER" <<'PY'
import json, sys, datetime, os
kind, job, rc, reason = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
extra = sys.argv[5] if len(sys.argv) > 5 else ""
print(json.dumps({
    "ts": datetime.datetime.now().isoformat(timespec="seconds"),
    "kind": kind, "job": job, "rc": rc, "reason": reason,
    "artifacts": extra,
    "host": os.uname().nodename,
}, ensure_ascii=False))
PY
}

case "${1:?usage: run-guard.sh fail|pass|skipped <jobkey> ...}" in
  fail)
    JOB="${2:?jobkey}"; RC="${3:?rc}"; REASON="${4:-unspecified}"
    QDIR="$RUN_DIR/quarantine/$STAMP-$JOB"; mkdir -p "$QDIR"
    MOVED=0
    # Quarantine today's dated partial outputs of this job (digest md + prompt + tmp)
    for f in "$RESEARCH_DIR/${TODAY}-${JOB}."* "$RUN_DIR/${JOB}.prompt" \
             "$RUN_DIR/${JOB}.llm.md" "$RUN_DIR/${JOB}.tmp.md" "$RUN_DIR/${JOB}.tmp.json"; do
      [ -f "$f" ] || continue
      mv "$f" "$QDIR/" 2>/dev/null && MOVED=$((MOVED+1)) || true
    done
    # Delete today's night-run card for this agent (prevents blocked-lane debt)
    TEST="night-run: $JOB $TODAY"
    if [ -x "$RUN_DIR/../bin/kanban.sh" ]; then
      CARD_ID=$("$RUN_DIR/../bin/kanban.sh" list 2>/dev/null | awk -F'\t' -v t="$TEST" '$4==t {print $1}' | head -1)
      if [ -n "$CARD_ID" ]; then
        "$RUN_DIR/../bin/kanban.sh" delete "$CARD_ID" >/dev/null 2>&1 || \
          "$RUN_DIR/../bin/kanban.sh" fail "$CARD_ID" "guard: $REASON" >/dev/null 2>&1 || true
        ledger card-deleted "$JOB" "$RC" "$REASON" "card=$CARD_ID mv=$MOVED q=$QDIR"
      else
        ledger no-card   "$JOB" "$RC" "$REASON" "mv=$MOVED q=$QDIR"
      fi
    fi
    echo "GUARD $JOB rc=$RC quarantined=$MOVED qdir=$QDIR"
    ;;

  skipped)
    JOB="${2:?jobkey}"; RC="${3:?rc}"; REASON="${4:-unspecified}"
    ledger skipped "$JOB" "$RC" "$REASON" ""
    echo "GUARD $JOB skipped rc=$RC (ledgered, no artifacts touched)"
    ;;

  pass)
    JOB="${2:?jobkey}"
    date +%s > "$RUN_DIR/last-success-$JOB.stamp"
    echo "GUARD $JOB pass-stamp updated"
    ;;
  *) echo "unknown mode: $1"; exit 64 ;;
esac
exit 0
