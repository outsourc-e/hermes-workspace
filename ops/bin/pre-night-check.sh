#!/usr/bin/env bash
# pre-night-check.sh — gatekeeper for the night batch window.
# FAIL (non-zero) must abort all night jobs and alert.
set -u
OPS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RUN_DIR="$OPS_DIR/run"; mkdir -p "$RUN_DIR"
# Single source of truth for model routing — locked 2026-10-11
# Primary: ternary-bonsai-2-27b:q2_0 (Ollama :11434, proxied to :8555) — ops/bin/primary-model-server.sh
# Fallback: same model (unified fleet) — docs/ops/model-policy.md
[ -f "$OPS_DIR/config/model.env" ] && source "$OPS_DIR/config/model.env"
PRIMARY_MODEL_ID="${PRIMARY_MODEL_ID:-ternary-bonsai-2-27b:q2_0}"
PRIMARY_BASE_URL="${PRIMARY_BASE_URL:-http://127.0.0.1:8555/v1}"
FALLBACK_MODEL_ID="${FALLBACK_MODEL_ID:-ternary-bonsai-2-27b:q2_0}"
FALLBACK_BASE_URL="${FALLBACK_BASE_URL:-http://127.0.0.1:8555/v1}"
fail() { echo "PRE-NIGHT FAIL: $1"; exit 1; }

h=$(date +%H); [ "${FORCE:-0}" = "1" ] || { [ $h -ge 0 ] && [ $h -le 6 ]; } || fail "outside night window (hour=$h)"

# --- gate snapshot: refresh it here, not "whenever launchd feels like it" ---
# cron-gate.sh fails closed when ops/run/cron-health/last-24h-health.json is
# >90 min old, and every gate consumer starts 10 min after this script. On
# 2026-11-13 that file was 14 h old because com.ops.cron-health had never been
# installed; the launchd refresher is now installed (test OS10), but a run of
# pre-night must never depend on another daemon having fired.
echo "[0a/7] gate snapshot refresh (cron-health)"
"$OPS_DIR/bin/cron-health.sh" >/dev/null 2>&1 || true   # rc=1 means "some job is FAIL", not a crash
SNAP="$OPS_DIR/run/cron-health/last-24h-health.json"
if [ ! -f "$SNAP" ]; then
  fail "cron-health wrote no snapshot at $SNAP (gate would refuse every job)"
fi
AGE_MIN=$(( ( $(date +%s) - $(stat -f%m "$SNAP") ) / 60 ))
[ "$AGE_MIN" -le 90 ] || fail "gate snapshot still ${AGE_MIN} min old after refresh (gate closes at 90)"
echo "  snapshot fresh (${AGE_MIN} min old)"

# --- power assertion: the Mac must not idle-sleep mid-request ---
# 2026-11-14: AC idle sleep is 1 min. The host slept 952 s inside a model
# request, the session turn lease expired, the turn aborted and the CLI exited
# 130 — competitor-scout, partner-radar and chief-of-staff all died that way in
# one night. com.ops.night-power starts this at 01:35; assert it here too, and
# fail closed: a night that runs on a sleeping Mac produces nothing anyway.
echo "[0b/7] power assertion (caffeinate covers the window)"
if ! "$OPS_DIR/bin/night-power.sh" status >/dev/null 2>&1; then
  "$OPS_DIR/bin/night-power.sh" start 21600 >/dev/null 2>&1 || true
fi
if "$OPS_DIR/bin/night-power.sh" status >/dev/null 2>&1; then
  echo "  caffeinate held: $(pmset -g | awk '/^ sleep /{print $2" min idle sleep configured, currently prevented"}')"
else
  fail "no power assertion — the Mac can idle-sleep mid-request (AC sleep = $(pmset -g custom | awk '/AC Power/{f=1} f&&/^ sleep /{print $2; exit}') min)"
fi

echo "[1/7] ollama primary model present ($PRIMARY_MODEL_ID)"
if "$OPS_DIR/bin/model-check.sh" "$PRIMARY_BASE_URL" "$PRIMARY_MODEL_ID" >/dev/null; then
  echo "  primary PASS: $PRIMARY_BASE_URL serves $PRIMARY_MODEL_ID"
else
  echo "  WARN primary $PRIMARY_MODEL_ID not reachable — checking fallback $FALLBACK_MODEL_ID"
  "$OPS_DIR/bin/model-check.sh" "$FALLBACK_BASE_URL" "$FALLBACK_MODEL_ID" >/dev/null || fail "neither primary ($PRIMARY_MODEL_ID) nor fallback ($FALLBACK_MODEL_ID) reachable"
  echo "  fallback PASS: $FALLBACK_BASE_URL serves $FALLBACK_MODEL_ID (degraded)"
fi

echo "[2/7] disk space"
free_gb=$(df -g / | awk 'NR==2{print $4}')
[ "$free_gb" -ge 20 ] || fail "only ${free_gb}GB free on /"

echo "[3/7] no stale locks"
stale=$(find "$RUN_DIR" -name "*.lock" -mmin +360 2>/dev/null)
[ -z "$stale" ] || { rm -f "$RUN_DIR"/*.lock; echo "  removed stale locks: $stale"; }

echo "[4/7] primary model $PRIMARY_MODEL_ID present"
if ! "$OPS_DIR/bin/model-check.sh" "$PRIMARY_BASE_URL" "$PRIMARY_MODEL_ID" >/dev/null; then
  "$OPS_DIR/bin/model-check.sh" "$FALLBACK_BASE_URL" "$FALLBACK_MODEL_ID" >/dev/null || fail "$PRIMARY_MODEL_ID not reachable and fallback $FALLBACK_MODEL_ID also not reachable"
  echo "  WARN primary failed — fallback $FALLBACK_MODEL_ID available"
fi

echo "[5/7] no orphan fleet workers (2026-11-12 incident class)"
REAP="$OPS_DIR/bin/worker-reaper.sh"
ORPHANS=""
if [ -x "$REAP" ]; then
  for P in competitor-scout customer-watcher product-intel partner-radar chief-of-staff fleet-health-monitor; do
    out=$("$REAP" "$P" 3600 2>/dev/null)
    echo "$out" | grep -q '^REAP' && echo "  reaped orphan worker: $(echo "$out" | grep '^REAP' | tr '\n' ' ')"
    live=$("$REAP" "$P" 0 --dry-run 2>/dev/null)
    [ -n "$live" ] && ORPHANS="$ORPHANS $live"
  done
  [ -z "$ORPHANS" ] || fail "live managed worker(s) still holding the model lane:$ORPHANS"
  echo "  no live fleet workers"
else
  echo "  WARN worker-reaper.sh missing — cannot verify"
fi

echo "[6/7] completion sanity (try primary, then fallback)"
if ! "$OPS_DIR/bin/model-check.sh" "$PRIMARY_BASE_URL" "$PRIMARY_MODEL_ID" --completion >/dev/null; then
  echo "  WARN primary completion failed — trying fallback"
  "$OPS_DIR/bin/model-check.sh" "$FALLBACK_BASE_URL" "$FALLBACK_MODEL_ID" --completion || fail "both primary and fallback completion failed"
  echo "  fallback completion PASS"
fi

echo "[7/7] queue tonight's kanban cards"
KB="$OPS_DIR/bin/kanban.sh"
TODAY=$(date +%F)
if [ -x "$KB" ]; then
  for A in competitor-scout customer-watcher partner-radar product-intel chief-of-staff; do
    CID=$("$KB" latest --agent "$A" 2>/dev/null | head -1)
    if [ -n "$CID" ] && "$KB" get "$CID" 2>/dev/null | grep -q "^title=night-run: $A $TODAY\$"; then
      echo "  = already queued: $A"
    elif CID=$("$KB" create --agent "$A" --title "night-run: $A $TODAY" \
        --spec "queued by pre-night-check — run via launchd ops/bin/run-*.sh on Gemma fleet (not via Hermes gateway dispatcher). Dispatcher: ignore — status=queued until runner promotes to running." --lane backlog --created-by pre-night-check 2>/dev/null); then
      echo "  + queued: $A ($CID) — lane backlog (queued) to avoid Hermes gateway auto-dispatch race; runner will promote to running"
    else
      echo "  (kanban unavailable — $A runs without a board card)"
    fi
  done
else
  echo "  (kanban wrapper missing — skipping board queue)"
fi

date +%s > "$RUN_DIR/pre-night.ok"
echo "PRE-NIGHT PASS"