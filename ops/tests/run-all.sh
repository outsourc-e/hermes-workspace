#!/usr/bin/env bash
# run-all.sh — run every ops battery in one command (see `pnpm test:ops`).
# Suites: product-intel (TP), chief-of-staff (CS), buzz-kanban (TB/TK/TS/TN),
# slack mirror (S), fleet gemma smoke, night-services regression (20 checks).
# Mock-based suites are anytime-safe; fleet + night-services probe live
# services (read-only) and need Docker + gateway + models up.
# compose-env (OS12) validates .env/.env.example against docker compose's
# strict dotenv parser (skips itself when Docker is unavailable).
# Usage: bash ops/tests/run-all.sh [-v]   Exit: 0 all green, 1 any suite failed.
set -u
OPS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERBOSE="${1:-}"
SUITES=(
  "tests/test-product-intel.sh"
  "tests/test-chief-of-staff.sh"
  "tests/test-buzz-kanban.sh"
  "tests/test-slack-hermes.sh"
  "tests/test-scout-radar.sh"
  "tests/test-fleet-health.sh"
  "tests/test-ops-schedules.sh"
  "tests/test-fleet-primary.sh"
  "tests/test-night-services.sh"
  "tests/test-cron-gate.sh"
  "tests/test-collect-pending.py"
  "tests/test-compose-env.sh"
  "tests/test-agent-detector.sh"
)
pass=0; fail=0; failed_suites=()
for s in "${SUITES[@]}"; do
  echo "=== $s ==="
  # Python suites exist where the logic is worth unit-testing without a shell
  # harness (collect.py pending/commit). Everything else is bash.
  if [[ "$s" == *.py ]]; then
    CMD=(python3 "$OPS_DIR/$s")
  else
    CMD=(bash "$OPS_DIR/$s" $VERBOSE)
  fi
  if "${CMD[@]}" >/tmp/ops-suite-out.txt 2>&1; then
    echo "SUITE PASS $s"
    pass=$((pass+1))
  else
    echo "SUITE FAIL $s"
    tail -n 15 /tmp/ops-suite-out.txt
    fail=$((fail+1)); failed_suites+=("$s")
  fi
done
echo "---"
echo "SUITES PASS=$pass FAIL=$fail"
[ ${#failed_suites[@]} -gt 0 ] && echo "FAILED: ${failed_suites[*]}"
[ "$fail" -eq 0 ]
