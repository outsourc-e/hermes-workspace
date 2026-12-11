#!/usr/bin/env bash
# run-product-intel.sh — nightly product/technology intelligence agent (product-intel).
#
# LIGHT mode every night: re-fetch known targets, detect changes, update knowledge base,
#                          write delta note to docs/ops/research/, short digest to Buzz #product-intel.
# DEEP mode every 3rd day: additionally broadens research (candidate proposals), rebuilds the
#                          comparison matrix, writes the consolidated report to Obsidian
#                          (Intelligence/Product-Intel/) and posts an approval draft to #approvals
#                          if new candidates were proposed.
#
# Guarantees (mirrors run-night-agent.sh): night window only, pre-flight model check, lock file,
# hard timeout, output-format validation, macOS notification on completion.
#
# Environment overrides (for testing):
#   FORCE=1          ignore night window
#   DRYRUN=1         skip model pre-flight, skip Buzz posting, allow HERMES_BIN override
#   DEEP=1           force a deep cycle regardless of cadence
#   HERMES_BIN=path  hermes binary (or mock) to invoke
#   TIMEOUT_SECS=n   hard timeout (default 2400)
#   KB_DIR / RESEARCH_DIR / OBSIDIAN_DIR / STATE_DIR  path overrides
set -u
# launchd runs agents with a minimal PATH — ensure hermes & tooling are found.
export PATH="$HOME/.local/bin:$HOME/.hermes/hermes-agent/venv/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
HERMES_BIN="${HERMES_BIN:-$(command -v hermes 2>/dev/null || echo "$HOME/.local/bin/hermes")}"
if [ ! -x "$HERMES_BIN" ] && [ -x "$HOME/.hermes/hermes-agent/venv/bin/hermes" ]; then HERMES_BIN="$HOME/.hermes/hermes-agent/venv/bin/hermes"; fi
OPS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# Test seam: the batteries point these at hermetic doubles.
COLLECT_BIN="${COLLECT_BIN:-$OPS_DIR/bin/collect.py}"
ONESHOT_BIN="${ONESHOT_BIN:-$OPS_DIR/bin/oneshot.py}"
# Model routing — locked 2026-10-11 to local (:8555 via Ollama proxy)
[ -f "$OPS_DIR/config/model.env" ] && source "$OPS_DIR/config/model.env"
PRIMARY_MODEL_ID="${PRIMARY_MODEL_ID:-local}"
PRIMARY_BASE_URL="${PRIMARY_BASE_URL:-http://127.0.0.1:8555/v1}"
FALLBACK_MODEL_ID="${FALLBACK_MODEL_ID:-local}"
FALLBACK_BASE_URL="${FALLBACK_BASE_URL:-http://127.0.0.1:8555/v1}"
# Load Buzz posting defaults (BUZZ_RELAY_URL, BUZZ_POST_DIGESTS=1).
[ -f "$OPS_DIR/config/buzz.env" ] && source "$OPS_DIR/config/buzz.env"
# opt-in integrations (buzz/slack) — see ops/bin/integrations.sh + docs/ops/integrations.md
[ -f "$OPS_DIR/config/integrations.env" ] && source "$OPS_DIR/config/integrations.env"
WS_DIR="$(cd "$OPS_DIR/.." && pwd)"
AGENT="product-intel"
PROMPT_TPL="$OPS_DIR/agents/$AGENT.md"
[ -f "$PROMPT_TPL" ] || { echo "FAIL prompt template missing: $PROMPT_TPL"; exit 64; }

RUN_DIR="${STATE_DIR:-$OPS_DIR/run}"; mkdir -p "$RUN_DIR"
LOCK="$RUN_DIR/$AGENT.lock"
KB_DIR="${KB_DIR:-$WS_DIR/docs/ops/intel/knowledge-base}"
RESEARCH="${RESEARCH_DIR:-$WS_DIR/docs/ops/research}"; mkdir -p "$RESEARCH" "$KB_DIR"
OBSIDIAN_DIR="${OBSIDIAN_DIR:-$HOME/Documents/Obsidian Vault/Intelligence/Product-Intel}"
TARGETS_CFG="${TARGETS_CFG:-$OPS_DIR/config/$AGENT-targets.txt}"
LOG="$RUN_DIR/$AGENT.log"
TIMEOUT_SECS="${TIMEOUT_SECS:-2700}"

log() { echo "[$(date +%F_%T)] $*" >>"$LOG"; }

# --- kanban lifecycle (graceful; disabled in DRYRUN to keep tests hermetic) ---
KB="$OPS_DIR/bin/kanban.sh"; CARD=""
ALL_CLEAN=0   # set 1 by kb_done; the EXIT trap must not re-block a done card (B4)
if [ -x "$KB" ] && [ "${DRYRUN:-0}" != "1" ]; then
  kb_done()   { [ -n "$CARD" ] && "$KB" done "$CARD" >/dev/null 2>&1 && ALL_CLEAN=1 || true; }
  kb_fail()   { [ -n "$CARD" ] && "$KB" fail "$CARD" "$1" >/dev/null 2>&1 || true; }
  kb_begin() { # adopt tonight's queued card or create one; sets CARD
    local t="night-run: $AGENT $(date +%F)" cid
    if [ "${CATCHUP:-0}" = "1" ]; then
      # B4 day catch-up: adopt the OLDEST ready card that is NOT today's
      # night-run (earlier failed nights are never re-adopted by the nightly
      # claim — it matches its own date only). Never create; nothing stale
      # → CARD stays empty → quiet exit without model spend.
      cid=$("$KB" list --agent "$AGENT" --lane ready 2>/dev/null \
            | awk -F'\t' '$3=="ready" && $4 != "'"night-run: $AGENT $(date +%F)"'"' \
            | tail -1 | cut -f1)
      if [ -n "$cid" ]; then
        CARD="$cid"; "$KB" set "$CARD" --lane running >/dev/null 2>&1 || true
      fi
      return
    fi
    cid=$("$KB" latest --agent "$AGENT" 2>/dev/null || true)
    if [ -n "$cid" ] && "$KB" get "$cid" 2>/dev/null | grep -q "^title=$t\$"; then
      CARD="$cid"; "$KB" set "$CARD" --lane running >/dev/null 2>&1 || true
    else
      CARD=$("$KB" create --agent "$AGENT" --title "$t" --spec "nightly product-intel cycle" \
        --lane running --created-by "run-$AGENT" 2>/dev/null || true)
    fi
  }
else
  kb_done() { :; }; kb_fail() { :; }; kb_begin() { :; }
fi

# --- 1. night window ---
. "$OPS_DIR/bin/night-window.sh"
h=$(date +%H)
# NOW_HOUR: hermetic test hook for the window check (test-cron-gate.sh).
[ -n "${NOW_HOUR:-}" ] && h=$NOW_HOUR
# Night-only (2026-12-08): the B4 day catch-up window (09-17) is gone.
if [ "${FORCE:-0}" != "1" ] && ! in_night_window "$h"; then
  echo "FAIL $AGENT outside night window (hour=$h, window ${NIGHT_START_HOUR}-${NIGHT_END_HOUR})"
  log "refused outside window"; exit 5
fi
TIMEOUT_SECS=$(night_cap_timeout "$TIMEOUT_SECS")

# --- 2. lock ---
# staleness: if lock > 90 min, assume crashed previous run (slow-model overrun)
# 2026-11-06 B4: cleanup must run BEFORE the existence check — placed after
# exit-8 it was unreachable and a kill -9'd run jammed the agent.
if [ -f "$LOCK" ]; then find "$LOCK" -mmin +90 -exec rm -f {} \; 2>/dev/null || true; fi
[ -e "$LOCK" ] && { echo "FAIL $AGENT already running/stale lock"; exit 8; }
lock_release() { [ "$(cat "$LOCK" 2>/dev/null)" = "$$" ] && rm -f "$LOCK"; return 0; }
trap 'lock_release; { [ "${ALL_CLEAN:-1}" = 0 ] && kb_fail "signal/early-exit after $SECONDS s (slow-model)"; } 2>/dev/null || true' EXIT TERM
echo $$ > "$LOCK"
[ -x "$OPS_DIR/bin/worker-reaper.sh" ] && "$OPS_DIR/bin/worker-reaper.sh" product-intel 3600 | tail -2 || true

# --- 3. model pre-flight (primary → fallback) ---
if [ "${DRYRUN:-0}" != "1" ]; then
  if "$OPS_DIR/bin/model-check.sh" "$PRIMARY_BASE_URL" "$PRIMARY_MODEL_ID" >/dev/null; then
    echo "pre-flight: primary $PRIMARY_MODEL_ID PASS"
  else
    echo "WARN $AGENT primary $PRIMARY_MODEL_ID not serving — checking fallback $FALLBACK_MODEL_ID"
    if ! "$OPS_DIR/bin/model-check.sh" "$FALLBACK_BASE_URL" "$FALLBACK_MODEL_ID" >/dev/null; then
      echo "WARN $AGENT neither primary nor fallback serving — hermes profile fallback_model will be tried"; log "warn: both models down"
    else
      echo "pre-flight: fallback $FALLBACK_MODEL_ID PASS"; log "warn: primary down, fallback up"
    fi
  fi
fi

# --- 4. target list ---
[ -f "$TARGETS_CFG" ] || { echo "FAIL target config missing: $TARGETS_CFG"; exit 3; }
LIST=$(grep -v '^#' "$TARGETS_CFG" | grep -v '^$' || true)
[ -n "$LIST" ] || { echo "FAIL $AGENT empty target list ($TARGETS_CFG)"; exit 3; }

# --- 5. cadence decision ---
STATE_FILE="$RUN_DIR/$AGENT-state.json"
[ -f "$STATE_FILE" ] || printf '{"last_light":null,"last_deep":null}\n' > "$STATE_FILE"
MODE=LIGHT
if [ "${DEEP:-0}" = "1" ]; then MODE=DEEP; else
  MODE=$(python3 - "$STATE_FILE" <<'PY'
import json,sys,datetime as dt
s=json.load(open(sys.argv[1]))
d=s.get("last_deep")
today=dt.date.today()
if not d: print("DEEP"); raise SystemExit
delta=(today-dt.date.fromisoformat(d)).days
print("DEEP" if delta>=3 else "LIGHT")
PY
)
fi
echo "--- $AGENT cycle=$MODE ($(date +%F)) ---"

# --- B1 gate: cron integrity before card claim + token burn (remediation-
# --- 2026-11-04 §B1). Skipped in DRYRUN (hermetic tests use fixtures in
# --- test-cron-gate.sh); FORCE=1 (supervised re-run) bypasses; exit 4 = closed.
if [ "${DRYRUN:-0}" != "1" ] && [ "${FORCE:-0}" != "1" ]; then
  # Refresh the gate's snapshot (see run-night-agent.sh; gate closes at 90 min).
  "$OPS_DIR/bin/cron-health.sh" >/dev/null 2>&1 || true
  GATE_OUT=$("$OPS_DIR/bin/cron-gate.sh" --scope none 2>/dev/null) || { echo "FAIL $AGENT gate closed: $GATE_OUT (rc=4; bypass with FORCE=1)"; exit 4; }
  echo "gate: $GATE_OUT"
fi

kb_begin

# B4 catch-up: nothing stale to adopt -> done quietly before any prompt build /
# model spend (clean exit; the EXIT trap no-ops on an empty CARD).
if [ "${CATCHUP:-0}" = "1" ] && [ -z "$CARD" ]; then
  echo "PASS $AGENT catch-up: no stale ready night-run cards — nothing to do"
  exit 0
fi

# --- 6. deterministic collection: only changed pages reach the model ---
# 2026-11-14: this runner used web+file tools in a 12-16 turn loop. One DEEP run
# traversed 290K tokens (246K chars of tool output, 81% of final context) to
# produce a 1.7K-token digest. collect.py now diffs the target pages and passes
# only added paragraphs; an unchanged cycle makes NO model call.
TODAY=$(date +%F)
if [ "$MODE" = "DEEP" ]; then
  OUT_FILE="$RESEARCH/${TODAY}-${AGENT}.md"
else
  OUT_FILE="$RESEARCH/${TODAY}-${AGENT}-delta.md"
fi
FLEET_LEGACY="${FLEET_LEGACY:-0}"
DOSSIER="$RUN_DIR/$AGENT.delta.md"
NO_MODEL=0
if [ "$FLEET_LEGACY" != "1" ]; then
  COLLECT_RC=0
  "$COLLECT_BIN" pages --agent "$AGENT" --targets "$TARGETS_CFG" \
    --out "$DOSSIER" --per-target-chars "${COLLECT_CHARS:-1400}" 2>>"$LOG" || COLLECT_RC=$?
  if [ "$COLLECT_RC" = "3" ]; then
    echo "FAIL $AGENT no usable URL targets in $TARGETS_CFG (rc=3)"
    kb_gate_skip "$AGENT: no usable URL targets" 3
    exit 3
  fi
  if [ "$COLLECT_RC" != "0" ]; then
    # Total outage (every fetch failed) must be red, not "no change" — see the
    # same guard in run-night-agent.sh.
    { echo "## Product Intel Delta — $TODAY"
      echo
      echo "### Changes"
      echo "Collection failed (collector rc=$COLLECT_RC) — no page was fetched. No model call was made."
    } > "$OUT_FILE"
    echo "FAIL $AGENT collector rc=$COLLECT_RC (see $LOG) — 0 model calls"
    kb_fail "collector rc=$COLLECT_RC (fetch/parse outage)" 10
    exit 10
  fi
  DELTA_LINE=$(grep -m1 '^DELTA ' "$DOSSIER" 2>/dev/null || true)
  CHANGED=$(printf '%s' "$DELTA_LINE" | sed -n 's/.* changed=\([0-9][0-9]*\).*/\1/p')
  echo "collector: ${DELTA_LINE:-no DELTA line}"
  if [ "${CHANGED:-0}" = "0" ]; then
    NO_MODEL=1
    if [ "$MODE" = "DEEP" ]; then
      { echo "# Product Intel Report — $TODAY"
        echo
        echo "## 1. Executive summary"
        echo "- No change observed on any target this cycle."
        echo
        echo "## 2. Changes observed"
        echo "No change observed."
        echo
        echo "## 3. Needs decision"
        echo "- none"
        echo
        echo "## 4. What did we miss"
        echo "- All targets unchanged; no new coverage gap detected."
        echo
        echo "## 6. Candidate targets"
        echo "- none"
        echo
        echo "## 5. Sources"
        while IFS='|' read -r n u _rest; do
          case "$n" in \#*|"") continue;; esac
          echo "- $u"
        done < "$TARGETS_CFG"
      } > "$OUT_FILE"
    else
      { echo "## Product Intel Delta — $TODAY"
        echo
        echo "### Changes"
        echo "No change observed."
      } > "$OUT_FILE"
    fi
    echo "PASS $AGENT → no page changes, 0 model calls"
  fi
fi

# --- compose prompt: template + delta (or legacy target list) ---
PROMPT_SRC="$DOSSIER"
[ "$FLEET_LEGACY" = "1" ] && PROMPT_SRC="$TARGETS_CFG"
PROMPT=$(python3 - "$PROMPT_TPL" "$MODE" "$TODAY" "$PROMPT_SRC" <<'PY'
import sys
tpl,mode,today,src=open(sys.argv[1]).read(),sys.argv[2],sys.argv[3],sys.argv[4]
payload=open(src).read()
print(tpl.replace("{MODE}",mode).replace("{DATE}",today)
        .replace("{DELTA}",payload).replace("{TARGETS_LIST}",payload)
        .replace("{KB_DIR}",""))
PY
)
PROMPT_FILE="$RUN_DIR/$AGENT.prompt"; printf '%s' "$PROMPT" > "$PROMPT_FILE"
if [ "$NO_MODEL" = "1" ]; then
  kb_done
  if [ "${CATCHUP:-0}" != "1" ]; then
    # B7 2026-11-30: stamp cadence state here too — this early exit used to skip
    # it, so an unchanged board re-triggered the DEEP cycle every single night.
    python3 - "$STATE_FILE" "$MODE" <<'PY'
import json,sys,datetime as dt
p,mode=sys.argv[1],sys.argv[2]; s=json.load(open(p)); today=dt.date.today().isoformat()
if mode=="DEEP": s["last_deep"]=s["last_light"]=today
else: s["last_light"]=today
json.dump(s,open(p,"w"),indent=2)
PY
  fi
  log "pass mode=$MODE no-change file=$OUT_FILE posted="
  echo "PASS $AGENT → $OUT_FILE (no change, 0 model calls)"
  exit 0
fi
MAX_OUT="${ONESHOT_MAX_OUT:-700}"
[ "$MODE" = "DEEP" ] && MAX_OUT="${ONESHOT_MAX_OUT_DEEP:-2200}"
_run_once() {
  [ -x "$OPS_DIR/bin/worker-reaper.sh" ] && "$OPS_DIR/bin/worker-reaper.sh" product-intel 0 >/dev/null 2>&1 || true
  if [ "$FLEET_LEGACY" = "1" ]; then
    "$HERMES_BIN" --profile product-intel chat --query-file "$PROMPT_FILE" -Q -t web,file \
      --reasoning none --run-budget "${RUN_BUDGET:-$(( TIMEOUT_SECS - 300 > 0 ? TIMEOUT_SECS - 300 : TIMEOUT_SECS ))}" \
      > "$OUT_FILE" 2>>"$LOG" &
    H_PID=$!
    ( sleep "$TIMEOUT_SECS" && kill -TERM "$H_PID" 2>/dev/null; sleep 30; kill -9 "$H_PID" 2>/dev/null ) >/dev/null 2>&1 & WATCHDOG=$!
    set +e
    wait "$H_PID"; rc=$?
    kill "$WATCHDOG" 2>/dev/null; wait "$WATCHDOG" 2>/dev/null
    if [ "$rc" -ne 0 ] && [ -x "$OPS_DIR/bin/worker-reaper.sh" ]; then
      "$OPS_DIR/bin/worker-reaper.sh" product-intel 0 | tail -3
    fi
    set +e
    return $rc
  fi
  "$ONESHOT_BIN" --prompt-file "$PROMPT_FILE" --out "$OUT_FILE" \
    --max-out-tokens "$MAX_OUT" --timeout "$TIMEOUT_SECS" 2>>"$LOG" &
  O_PID=$!
  ( sleep "$TIMEOUT_SECS" && kill -TERM "$O_PID" 2>/dev/null; sleep 15; kill -9 "$O_PID" 2>/dev/null ) >/dev/null 2>&1 & O_WD=$!
  set +e
  wait "$O_PID"; rc=$?
  kill "$O_WD" 2>/dev/null; wait "$O_WD" 2>/dev/null
  set +e
  return $rc
}
rc=0
for attempt in 1 2; do
  _run_once; rc=$?
  [ $rc -eq 0 ] && break
  if [ $rc -eq 10 ] || [ $rc -eq 11 ]; then
    echo "WARN $AGENT writer rc=$rc (attempt $attempt) — retrying once after 5s"
    sleep $((attempt*5)); continue
  fi
  if [ $rc -eq 124 ] || [ $rc -eq 137 ] || [ $rc -eq 143 ]; then
    echo "WARN $AGENT timed out attempt $attempt — retrying after gateway probe"
    curl -sf -m 5 http://127.0.0.1:8642/health >/dev/null 2>&1 || echo "WARN gateway not healthy before retry"
    sleep $((attempt*10))
    continue
  fi
  if [ $rc -eq 127 ]; then
    echo "FAIL hermes binary not found at $HERMES_BIN"; kb_fail "hermes binary not found at $HERMES_BIN rc=127"; exit 10
  fi
  if [ $rc -ne 0 ] && [ $attempt -eq 1 ]; then
    echo "WARN $AGENT hermes exited rc=$rc — retrying after 20s (gateway backoff)"
    sleep 20
    continue
  fi
  break
done
[ $rc -eq 124 ] || [ $rc -eq 137 ] || [ $rc -eq 143 ] && { echo "FAIL $AGENT timed out after ${TIMEOUT_SECS}s (attempts exhausted)"; log timeout; kb_fail "timeout after ${TIMEOUT_SECS}s (slow-model)"; exit 9; }
if [ $rc -ne 0 ]; then
  REASON=$("$OPS_DIR/bin/failure-reason.sh" "$rc" "$LOG" "$OUT_FILE" 2>/dev/null || echo "hermes exited rc=$rc")
  echo "FAIL $AGENT $REASON (see $LOG)"; kb_fail "$REASON"; exit 10
fi
# 2026-11-14: rc=0 + "Operation interrupted: waiting for model response" was
# written out as a 68-byte "digest" and only failed the section check later.
if [ -s "$OUT_FILE" ] && grep -qaiE "Operation interrupted|Gateway disconnected" "$OUT_FILE"; then
  REASON=$("$OPS_DIR/bin/failure-reason.sh" "$rc" "$LOG" "$OUT_FILE" 2>/dev/null || echo "interrupted before completion")
  echo "FAIL $AGENT delivered an interruption stub: $REASON"; kb_fail "$REASON"; exit 10
fi

# --- 8. validate output format (with auto-recover for deep) ---
validate() {
  if [ "$MODE" = "DEEP" ]; then
    REPORT="$KB_DIR/report-$TODAY.md"
    if [ "$FLEET_LEGACY" != "1" ]; then
      # One-shot path: the model cannot write files, so OUT_FILE *is* the
      # report. No auto-recover heuristics — promote it when the sections are
      # there, fail loudly when they are not.
      [ -s "$OUT_FILE" ] || { echo "FAIL deep report empty: $OUT_FILE"; return 1; }
      for sec in "## 1. Executive summary" "## 2. Changes observed" "## 3. Needs decision" "## 4. What did we miss" "## 5. Sources" "## 6. Candidate targets"; do
        grep -q "^$sec" "$OUT_FILE" || { echo "FAIL deep report section missing: $sec"; return 1; }
      done
      grep -qi "^# .*Product Intel" "$OUT_FILE" || echo "WARN deep report has no '# … Product Intel' title (soft)"
      cp "$OUT_FILE" "$REPORT"
    else
    # Auto-recover: if LLM printed the report to stdout (OUT_FILE) but forgot to write REPORT file,
    # promote OUT_FILE to REPORT when it has the required sections.
    if [ ! -f "$REPORT" ] && [ -f "$OUT_FILE" ]; then
      hits=0
      for sec in "## 1. Executive summary" "## 2. Changes observed" "## 5. Sources"; do
        grep -q "^$sec" "$OUT_FILE" && hits=$((hits+1))
      done
      if [ $hits -ge 3 ] && grep -q "^# Product Intel Report" "$OUT_FILE"; then
        echo "WARN deep report missing at $REPORT — auto-promoting digest $OUT_FILE (model wrote to stdout not file)"
        log "auto-recover: promoting OUT_FILE to REPORT"
        cp "$OUT_FILE" "$REPORT"
      fi
    fi
    [ -f "$REPORT" ] || { echo "FAIL deep report missing: $REPORT (agent did not write file via file tool)"; return 1; }
    for sec in "## 1. Executive summary" "## 2. Changes observed" "## 3. Needs decision" "## 4. What did we miss" "## 5. Sources"; do
      grep -q "^$sec" "$REPORT" || { echo "FAIL deep report section missing: $sec"; return 1; }
    done
    fi
    # Soft-check target names (warn, don't hard-fail if one vendor not mentioned by name)
    while IFS= read -r line; do
      case "$line" in \#*|"") continue;; esac
      NAME="${line%%|*}"
      grep -qFi "$NAME" "$REPORT" || echo "WARN report missing explicit mention of target: $NAME (soft)"
    done < <(grep -v '^#' "$TARGETS_CFG" | grep -v '^$')
    cp "$REPORT" "$OUT_FILE"
  else
    grep -q "^## Product Intel Delta — $TODAY" "$OUT_FILE" || { echo "FAIL delta header missing (see $OUT_FILE)"; return 1; }
    grep -q "^### Changes" "$OUT_FILE" || { echo "FAIL delta sections missing"; return 1; }
  fi
  return 0
}
validate || { log "validation failed"; kb_fail "output validation failed"; exit 11; }
# Pages stay pending until the report is valid (see collect.py pages_pending).
"$COLLECT_BIN" commit --agent "$AGENT" >>"$LOG" 2>&1 || true

# --- 9. publish (deep: Obsidian + Buzz; light: Buzz short digest) ---
CAND_TODAY="$KB_DIR/candidates/$TODAY-candidates.md"
# 2026-11-14: the multi-turn agent wrote this file itself with file tools. The
# one-shot writer cannot, so section 6 of the report is machine-read here.
if [ "$MODE" = "DEEP" ] && [ "$FLEET_LEGACY" != "1" ] && [ ! -f "$CAND_TODAY" ]; then
  python3 - "$OUT_FILE" "$TARGETS_CFG" "$CAND_TODAY" <<'PY'
import os, re, sys
report, cfg, out = sys.argv[1:4]
known = set()
try:
    for line in open(cfg):
        line = line.strip()
        if line and not line.startswith("#"):
            known.add(line.split("|")[0].strip().lower())
except OSError:
    pass
known |= {"ai-protect", "privacyscrubber"}
txt = open(report, errors="replace").read()
m = re.search(r"^## 6\. Candidate targets\s*$(.*?)(?=^## |\Z)", txt, re.M | re.S)
if not m:
    sys.exit(0)
rows = []
for line in m.group(1).splitlines():
    line = line.strip()
    if not line.startswith("- "):
        continue
    body = line[2:].strip()
    if not body or body.lower() in ("none", "- none"):
        continue
    parts = [p.strip() for p in re.split(r"\s+[\u2014-]\s+", body)]
    if len(parts) < 3:
        continue
    name, url, typ = parts[0], parts[1], parts[2]
    if not name or name.lower() in known:
        continue
    if typ not in ("competitor", "partner-candidate"):
        continue
    if not re.match(r"^https?://", url):
        url = "[unknown]"
    rows.append((name, url, typ))
if not rows:
    sys.exit(0)
os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, "w") as f:
    f.write(f"# Candidate Targets — {os.path.basename(out).split('-')[0]}\n\n")
    f.write("| Candidate | URL | Cluster guess | Why discovered (seed keyword) | Suggested type |\n")
    f.write("|---|---|---|---|---|\n")
    for n, u, t in rows:
        f.write(f"| {n} | {u} | unknown | seen in delta | {t} |\n")
print(f"candidates: {len(rows)} proposed")
PY
fi
POSTED=""
chan_id() { # channel NAME -> UUID (empty if unknown)
  BUZZ_PRIVATE_KEY="${!VKEY}" BUZZ_RELAY_URL="${BUZZ_RELAY_URL:-http://localhost:3010}" \
    buzz channels list 2>/dev/null \
    | python3 -c "import json,sys
try:
  [print(c['channel_id']) for c in json.load(sys.stdin) if c.get('name')=='$1']
except Exception: pass" | head -1
}
SECRETS="$OPS_DIR/secrets/agent-keys.env"
if [ "${DRYRUN:-0}" != "1" ] && [ "${ENABLE_BUZZ:-0}" = "1" ] && [ -f "$SECRETS" ]; then
  source "$SECRETS"
  VKEY="KEY_product_intel"
  if [ "${BUZZ_POST_DIGESTS:-0}" = "1" ]; then
    if [ -z "${!VKEY:-}" ]; then
      echo "BUZZ-SKIP $AGENT: KEY_product_intel missing in agent-keys.env" | tee -a "$LOG"
    else
      export BUZZ_RELAY_URL="${BUZZ_RELAY_URL:-http://localhost:3010}"
      CH=$(chan_id product-intel)
      if [ -z "$CH" ]; then
        echo "BUZZ-WARN $AGENT: no channel UUID for #product-intel — file remains source of truth" | tee -a "$LOG"
      else
        if OUT=$(BUZZ_PRIVATE_KEY="${!VKEY}" buzz messages send --channel "$CH" --content "$(head -c 3500 "$OUT_FILE")" 2>&1); then
          echo "BUZZ-OK $AGENT: posted digest to #product-intel" | tee -a "$LOG"; POSTED="#product-intel"
        else
          echo "BUZZ-FAIL $AGENT: buzz send to #product-intel failed — ${OUT:-no detail}. File remains source of truth." | tee -a "$LOG"
        fi
      fi
      if [ "$MODE" = "DEEP" ] && [ -f "$CAND_TODAY" ]; then
        ACH=$(chan_id approvals)
        if [ -z "$ACH" ]; then
          echo "BUZZ-WARN $AGENT: no channel UUID for #approvals — draft not posted" | tee -a "$LOG"
        else
          APPROVAL=$(printf '🔔 APPROVAL REQUESTED — product-intel broadening %s\n\nNew candidate targets proposed (details: docs/ops/intel/knowledge-base/candidates/%s-candidates.md).\nReact ✅ to approve; register accepted rows via ops/bin/intel-add-target.sh.' "$TODAY" "$TODAY")
          if OUT=$(BUZZ_PRIVATE_KEY="${!VKEY}" buzz messages send --channel "$ACH" --content "$APPROVAL" 2>&1); then
            echo "BUZZ-OK $AGENT: posted approval draft to #approvals" | tee -a "$LOG"; POSTED="$POSTED + #approvals draft"
          else
            echo "BUZZ-FAIL $AGENT: buzz send to #approvals failed — ${OUT:-no detail}" | tee -a "$LOG"
          fi
        fi
      fi
    fi
  fi
fi
[ -n "$POSTED" ] && echo "  posted to $POSTED" || echo "  (buzz post skipped${DRYRUN:+/DRYRUN} — files remain source of truth)"

# --- Slack mirror 1:1 to AI Protect Slack #hermes-agents (fire-and-forget, never fails job) ---
# Every Buzz report is mirrored to Slack hermes-agents — single source is still the file.
# Light delta and deep report both go to the same channel; deep includes candidates file separately.
if [ -f "$OUT_FILE" ]; then
  "$OPS_DIR/lib/notify-slack.sh" "$OUT_FILE" "product-intel $MODE" 2>&1 | tee -a "$LOG" || true
fi
if [ "$MODE" = "DEEP" ] && [ -f "$CAND_TODAY" ]; then
  "$OPS_DIR/lib/notify-slack.sh" "$CAND_TODAY" "product-intel candidates $TODAY" 2>&1 | tee -a "$LOG" || true
fi

if [ "$MODE" = "DEEP" ]; then
  mkdir -p "$OBSIDIAN_DIR"
  cp "$OUT_FILE" "$OBSIDIAN_DIR/${TODAY}-product-intel.md" \
    && echo "  obsidian: $OBSIDIAN_DIR/${TODAY}-product-intel.md" \
    || echo "  WARN obsidian copy failed (vault path?)"
fi
# B4: a catch-up run consumes a stale card but leaves the LIGHT/DEEP cadence
# state machine untouched — the nightly 03:00 schedule keeps its own rhythm.
if [ "${CATCHUP:-0}" != "1" ]; then
  if [ "$MODE" = "DEEP" ]; then
    python3 - "$STATE_FILE" <<'PY'
import json,sys
p=sys.argv[1]; s=json.load(open(p)); s["last_deep"]=s["last_light"]=__import__("datetime").date.today().isoformat()
json.dump(s,open(p,"w"),indent=2)
PY
  else
    python3 - "$STATE_FILE" <<'PY'
import json,sys
p=sys.argv[1]; s=json.load(open(p)); s["last_light"]=__import__("datetime").date.today().isoformat()
json.dump(s,open(p,"w"),indent=2)
PY
  fi
else
  echo "  (catch-up: product-intel cadence state untouched per B4)"
fi

[ "${DRYRUN:-0}" = "1" ] || osascript -e "display notification \"$AGENT $MODE cycle done\" with title \"Night Ops\"" 2>/dev/null
kb_done
echo "PASS $AGENT [$MODE] → $OUT_FILE ($(wc -l < "$OUT_FILE") lines)"
log "pass mode=$MODE file=$OUT_FILE posted=$POSTED"
exit 0
