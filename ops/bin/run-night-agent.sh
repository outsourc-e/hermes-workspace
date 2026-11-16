#!/usr/bin/env bash
# run-night-agent.sh — run one nightly research agent headlessly.
# Usage: run-night-agent.sh <competitor-scout|customer-watcher|partner-radar>
# Guarantees: night window only, pre-flight model check, lock file, timeout,
# digest written to docs/ops/research/, macOS notification on completion.
set -u
# launchd runs agents with a minimal PATH — ensure hermes & tooling are found.
export PATH="$HOME/.local/bin:$HOME/.hermes/hermes-agent/venv/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
# Resolve hermes binary robustly (pipx vs venv vs local)
HERMES_BIN="${HERMES_BIN:-$(command -v hermes 2>/dev/null || echo "$HOME/.local/bin/hermes")}"
if [ ! -x "$HERMES_BIN" ] && [ -x "$HOME/.hermes/hermes-agent/venv/bin/hermes" ]; then HERMES_BIN="$HOME/.hermes/hermes-agent/venv/bin/hermes"; fi
OPS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# Test seam: the batteries point these at hermetic doubles.
COLLECT_BIN="${COLLECT_BIN:-$OPS_DIR/bin/collect.py}"
ONESHOT_BIN="${ONESHOT_BIN:-$OPS_DIR/bin/oneshot.py}"
# Model routing single source of truth — locked 2026-10-11 to ternary-bonsai-2-27b:q2_0 (:8555 via Ollama proxy)
[ -f "$OPS_DIR/config/model.env" ] && source "$OPS_DIR/config/model.env"
PRIMARY_MODEL_ID="${PRIMARY_MODEL_ID:-ternary-bonsai-2-27b:q2_0}"
PRIMARY_BASE_URL="${PRIMARY_BASE_URL:-http://127.0.0.1:8555/v1}"
FALLBACK_MODEL_ID="${FALLBACK_MODEL_ID:-ternary-bonsai-2-27b:q2_0}"
FALLBACK_BASE_URL="${FALLBACK_BASE_URL:-http://127.0.0.1:8555/v1}"
# Load Buzz posting defaults (BUZZ_RELAY_URL, BUZZ_POST_DIGESTS=1).
[ -f "$OPS_DIR/config/buzz.env" ] && source "$OPS_DIR/config/buzz.env"
WS_DIR="$(cd "$OPS_DIR/.." && pwd)"
AGENT="${1:?usage: run-night-agent.sh <agent-name>}"
PROMPT_TPL="$OPS_DIR/agents/$AGENT.md"
[ -f "$PROMPT_TPL" ] || { echo "unknown agent: $AGENT"; exit 64; }

RUN_DIR="${RUN_DIR_OVERRIDE:-$OPS_DIR/run}"; mkdir -p "$RUN_DIR"
LOCK="$RUN_DIR/$AGENT.lock"
RESEARCH="${RESEARCH_DIR:-$WS_DIR/docs/ops/research}"; mkdir -p "$RESEARCH"
TODAY0=$(date +%F)   # needed before prompt composition for catch-up stamps
LOG="$RUN_DIR/$AGENT.log"
GUARD="$OPS_DIR/bin/run-guard.sh"   # backlog guard (2026-11-09)

# --- kanban lifecycle (graceful: never breaks the run) ---
KB="$OPS_DIR/bin/kanban.sh"
CARD=""
ALL_CLEAN=0   # set 1 by every lifecycle handler; the EXIT trap fires only for unhandled exits
if [ -x "$KB" ]; then
  kb_done()   {
    # A successful run is clean even when no card could be created/closed —
    # otherwise the EXIT trap quarantines a delivered digest (observed as the
    # missing-prompt failure in the SR battery once run-guard.sh existed there).
    ALL_CLEAN=1
    [ -n "$CARD" ] && "$KB" done "$CARD" >/dev/null 2>&1 || true
    # success stamp → powers the staleness catch-up gate
    [ -x "$GUARD" ] && "$GUARD" pass "$AGENT" >/dev/null 2>&1 || true
  }
  # Backlog guard (2026-11-09): a failed run must NOT leave debt.
  # kb_fail now = delete today's card + quarantine partial outputs + ledger.
  kb_fail()   {
    ALL_CLEAN=1
    [ -n "$CARD" ] && "$KB" delete "$CARD" >/dev/null 2>&1 || true
    [ -x "$GUARD" ] && "$GUARD" fail "$AGENT" "${2:-1}" "$1" >/dev/null 2>&1 || true
  }
  kb_gate_skip() { # gate refused before any card/artifact: ledger the skip only
    ALL_CLEAN=1
    [ -x "$GUARD" ] && "$GUARD" skipped "$AGENT" "$2" "$1" >/dev/null 2>&1 || true
  }
  kb_begin() { # adopt tonight's queued card or create one; sets CARD
    local t="night-run: $AGENT $(date +%F)" cid
    if [ "${CATCHUP:-0}" = "1" ]; then
      # B4 day catch-up: adopt the OLDEST ready card that is NOT today's
      # night-run (those are the failures earlier nights never re-adopt: the
      # nightly claim matches its own date only). Never create; nothing stale
      # → CARD stays empty → exit quietly without model spend.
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
      # Keep the error: a silent create failure cost us the board trail for
      # several nights (2026-11-15/16 had no cards although the runs happened).
      CARD=$("$KB" create --agent "$AGENT" --title "$t" --spec "nightly $AGENT run" \
        --lane running --created-by "run-$AGENT" 2>>"$LOG") || CARD=""
      [ -n "$CARD" ] || echo "WARN $AGENT kanban card create failed (see $LOG)" | tee -a "$LOG"
    fi
    echo "kanban: card ${CARD:-NONE} ($t)" >> "$LOG"
  }
else
  kb_done()   { ALL_CLEAN=1; [ -x "$GUARD" ] && "$GUARD" pass "$AGENT" >/dev/null 2>&1 || true; }
  kb_fail()   { ALL_CLEAN=1; [ -x "$GUARD" ] && "$GUARD" fail "$AGENT" "${2:-1}" "$1" >/dev/null 2>&1 || true; }
  kb_gate_skip() { ALL_CLEAN=1; }
fi

# --- window + locks ---
h=$(date +%H)
TODAY="$TODAY0"
# NOW_HOUR: hermetic test hook for the window check (test-cron-gate.sh).
[ -n "${NOW_HOUR:-}" ] && h=$NOW_HOUR
if [ "${FORCE:-0}" != "1" ]; then
  if [ "${CATCHUP:-0}" = "1" ]; then
    # B4 day catch-up: day window only (09-17). Same gate/locks/pre-flight
    # chain as the nightly runner; quota = 1 stale card per invocation.
    [ $h -ge 9 ] && [ $h -le 17 ] || { echo "FAIL $AGENT outside day catch-up window (hour=$h)"; kb_gate_skip "$AGENT catch-up outside window (hour=$h)" 5; exit 5; }
  else
    if [ $h -ge 0 ] && [ $h -le 6 ]; then
      : # night window
    else
      # Staleness catch-up gate (2026-11-09): when the nightly window was
      # missed entirely (e.g. Mac slept), allow ONE morning catch-up run if
      # the last real success is ≥22h old. Max one catch-up per agent/day.
      LAST=$( [ -f "$RUN_DIR/last-success-$AGENT.stamp" ] && cat "$RUN_DIR/last-success-$AGENT.stamp" || echo 0)
      NOW=$(date +%s); AGE_H=$(( (NOW - ${LAST:-0}) / 3600 ))
      if [ -f "$RUN_DIR/catchup-$AGENT.stamp" ] && grep -q "^$TODAY$" "$RUN_DIR/catchup-$AGENT.stamp" 2>/dev/null; then
        echo "FAIL $AGENT outside night window (hour=$h) — catch-up already used today"
        kb_gate_skip "$AGENT outside night window (hour=$h, catch-up used today)" 5
        exit 5
      fi
      if [ "$AGE_H" -ge 22 ]; then
        echo "$TODAY" > "$RUN_DIR/catchup-$AGENT.stamp"
        echo "GATE-OPEN $AGENT staleness catch-up: last success ${AGE_H}h ago — running now"
      else
        echo "FAIL $AGENT outside night window (hour=$h) — last success ${AGE_H}h ago is fresh"
        kb_gate_skip "$AGENT outside night window (hour=$h, last success ${AGE_H}h ago)" 5
        exit 5
      fi
    fi
  fi
fi
# staleness: if lock > 90 min, assume crashed previous run (slow-model overrun)
# 2026-11-06 B4: this branch was originally AFTER the exit-8 check above, i.e.
# unreachable — a kill -9'd run jammed the agent until a manual cleanup.
if [ -f "$LOCK" ]; then find "$LOCK" -mmin +90 -exec rm -f {} \; 2>/dev/null || true; fi
[ -e "$LOCK" ] && { echo "FAIL $AGENT already running/stale lock"; kb_gate_skip "$AGENT already running/stale lock" 8; exit 8; }
# EXIT only: an ERR trap fires on the expected non-zero `wait` after a timeout
# and would quarantine the prompt mid-retry (the retry then fails with
# "no prompt file"). Every handled path sets ALL_CLEAN=1 first.
lock_release() { [ "$(cat "$LOCK" 2>/dev/null)" = "$$" ] && rm -f "$LOCK"; return 0; }
# Belt and braces: only fail a run that actually claimed a card. An early exit
# before kb_begin has nothing to quarantine, and treating it as a failure is how
# the catch-up no-op wiped a good digest (see above).
trap 'lock_release; { [ "${ALL_CLEAN:-1}" = 0 ] && [ -n "${CARD:-}" ] && kb_fail "signal/early-exit after $SECONDS s"; } 2>/dev/null || true' EXIT TERM
echo $$ > "$LOCK"
# A worker older than this run's budget cannot belong to a live run (the lock
# serialises same-profile runs) — it is the orphan class from 2026-11-12.
[ -x "$OPS_DIR/bin/worker-reaper.sh" ] && "$OPS_DIR/bin/worker-reaper.sh" "$AGENT" 3600 | tail -2 || true

# --- B1 gate: cron integrity before any card claim or token burn (remediation-
# --- 2026-11-04 §B1). Fail-closed on acute cron breakage within the last 24h;
# chronic artifact debt (tracked in last-24h-health.json) does NOT close it.
# FORCE=1 (supervised re-run) bypasses; exit 4 = gate closed.
if [ "${FORCE:-0}" != "1" ]; then
  # The gate fails closed on a snapshot older than 90 min, so refresh its input
  # here instead of trusting that com.ops.cron-health fired (2026-11-13: it had
  # never been installed, and a loaded interval job can silently stop firing).
  "$OPS_DIR/bin/cron-health.sh" >/dev/null 2>&1 || true
  GATE_OUT=$("$OPS_DIR/bin/cron-gate.sh" --scope none 2>/dev/null) || { echo "FAIL $AGENT gate closed: $GATE_OUT (rc=4; bypass with FORCE=1)"; kb_gate_skip "$AGENT gate closed: $GATE_OUT" 4; exit 4; }
  echo "gate: $GATE_OUT"
fi

# --- pre-flight: primary (ternary-bonsai-2-27b:q2_0 @8555 via Ollama proxy) → fallback (same) ---
if "$OPS_DIR/bin/model-check.sh" "$PRIMARY_BASE_URL" "$PRIMARY_MODEL_ID" >/dev/null 2>&1; then
  echo "pre-flight: primary $PRIMARY_MODEL_ID PASS ($PRIMARY_BASE_URL)"
else
  echo "WARN $AGENT primary $PRIMARY_MODEL_ID not serving on $PRIMARY_BASE_URL — checking fallback $FALLBACK_MODEL_ID ($FALLBACK_BASE_URL)"
  if ! "$OPS_DIR/bin/model-check.sh" "$FALLBACK_BASE_URL" "$FALLBACK_MODEL_ID" >/dev/null 2>&1; then
    echo "WARN $AGENT neither primary nor fallback serving — hermes will try profile fallback_model automatically"
  else
    echo "pre-flight: fallback $FALLBACK_MODEL_ID PASS — will degrade if primary fails"
  fi
fi

kb_begin

# B4 catch-up: nothing stale to adopt -> done quietly before any list fetch /
# model spend. ALL_CLEAN must be set here: the EXIT trap otherwise treats this
# clean no-op as an early exit, calls kb_fail, and run-guard quarantines today's
# digest AND deletes today's card. That silently wiped every night agent's
# output at 14:15 each day (2026-11-14..16, ledger kind=card-deleted,
# reason="signal/early-exit after 0 s").
if [ "${CATCHUP:-0}" = "1" ] && [ -z "$CARD" ]; then
  ALL_CLEAN=1
  echo "PASS $AGENT catch-up: no stale ready night-run cards — nothing to do"
  exit 0
fi

# --- deterministic collection: fetch/diff in Python, model never sees raw web ---
# 2026-11-14: the old path read the whole knowledge base and raw search results
# into a multi-turn agent (246K chars / 13 calls / 290K tokens for ONE digest).
# collect.py stores snapshots, emits only material new since the last run, and
# the runner skips the model entirely when there is nothing new.
FLEET_LEGACY="${FLEET_LEGACY:-0}"
TODAY=$(date +%F)
OUT_FILE="$RESEARCH/${TODAY}-${AGENT}.md"
TIMEOUT_SECS="${TIMEOUT_SECS:-2100}"
RUN_BUDGET="${RUN_BUDGET:-$(( TIMEOUT_SECS - 300 ))}"
[ "$RUN_BUDGET" -le 0 ] 2>/dev/null && RUN_BUDGET=$TIMEOUT_SECS

NAMES_CFG=""
URLS_CFG=""
case "$AGENT" in
  customer-watcher)
    NAMES_CFG="$RUN_DIR/$AGENT.names.txt"
    KEY=$(grep -E "^TWENTY_API_KEY=" "$WS_DIR/.env" | cut -d= -f2)
    CW_LIMIT="${CUSTOMER_LIMIT:-20}"
    CW_DAYS="${CUSTOMER_DAYS:-60}"
    TMP_JSON=$(mktemp)
    if ! curl -sf -m 15 -X POST http://127.0.0.1:3000/graphql \
      -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
      -d '{"query":"{ companies(first: 500) { edges { node { name idealCustomerProfile updatedAt } } } }"}' > "$TMP_JSON" 2>/dev/null; then
      rm -f "$TMP_JSON"
      # 2026-11-15: Twenty (:3000) is an environmental dependency, and a CRM
      # outage used to kill the whole run (exit 3, no digest) even though the
      # research itself is news-based. Degrade instead: use the last list we
      # fetched successfully, else a small curated fallback. Only when neither
      # exists is this a real failure.
      CW_CACHE="$OPS_DIR/state/customer-names.txt"
      CW_FALLBACK="$OPS_DIR/config/customers-fallback.txt"
      if [ -s "$CW_CACHE" ]; then
        cp "$CW_CACHE" "$NAMES_CFG"
        CW_AGE_D=$(( ( $(date +%s) - $(date -r "$CW_CACHE" +%s) ) / 86400 ))
        echo "WARN $AGENT Twenty unreachable — using cached customer list (${CW_AGE_D}d old)"
      elif [ -s "$CW_FALLBACK" ]; then
        grep -v '^#' "$CW_FALLBACK" | sed '/^[[:space:]]*$/d' > "$NAMES_CFG"
        echo "WARN $AGENT Twenty unreachable and no cache — using customers-fallback.txt (stale list)"
      else
        echo "FAIL $AGENT could not fetch company list from Twenty and no cache/fallback exists"
        kb_fail "crm company list unavailable" 3; exit 3
      fi
    else
      python3 - "$TMP_JSON" "$CW_LIMIT" "$CW_DAYS" > "$NAMES_CFG" <<'PY_EARLY'
import json, sys, datetime
jpath=sys.argv[1]; limit=int(sys.argv[2]); days=int(sys.argv[3])
data=json.load(open(jpath))
edges=data.get("data",{}).get("companies",{}).get("edges",[])
now=datetime.datetime.now(datetime.timezone.utc)
cutoff=now - datetime.timedelta(days=days)
def parse_dt(s):
    try:
        if s.endswith("Z"): s=s.replace("Z","+00:00")
        return datetime.datetime.fromisoformat(s)
    except Exception: return None
rows=[]
for e in edges:
    n=e.get("node") or {}
    name=(n.get("name") or "").strip()
    if not name: continue
    rows.append((name, bool(n.get("idealCustomerProfile")), parse_dt(n.get("updatedAt") or "")))
rows.sort(key=lambda r: (1 if r[1] else 0, r[2].timestamp() if r[2] else 0), reverse=True)
filtered=[r for r in rows if r[1] or (r[2] and r[2] >= cutoff)]
filtered=(filtered or rows)[:limit]
for name,_,_ in filtered: print(name)
PY_EARLY
      rm -f "$TMP_JSON"
      # Remember the last good list so the next CRM outage degrades to stale,
      # not to "no digest".
      mkdir -p "$OPS_DIR/state"
      cp "$NAMES_CFG" "$OPS_DIR/state/customer-names.txt"
    fi
    [ -s "$NAMES_CFG" ] || { echo "FAIL $AGENT empty filtered company list"; kb_fail "empty filtered list" 3; exit 3; }
    ;;
  competitor-scout) NAMES_CFG="$OPS_DIR/config/competitors.txt";  URLS_CFG="$OPS_DIR/config/competitors-urls.txt" ;;
  partner-radar)    NAMES_CFG="$OPS_DIR/config/partners.txt";     URLS_CFG="$OPS_DIR/config/partners-urls.txt" ;;
esac

DOSSIER="$RUN_DIR/$AGENT.delta.md"
if [ "$FLEET_LEGACY" != "1" ]; then
  COLLECT_ARGS=(dossier --agent "$AGENT" --out "$DOSSIER" --days "${COLLECT_DAYS:-7}" --per-target "${COLLECT_PER_TARGET:-4}")
  [ -n "${NAMES_CFG:-}" ] && [ -s "$NAMES_CFG" ] && COLLECT_ARGS+=(--names "$NAMES_CFG")
  [ -n "$URLS_CFG" ] && [ -f "$URLS_CFG" ] && COLLECT_ARGS+=(--urls "$URLS_CFG")
  COLLECT_RC=0
  "$COLLECT_BIN" "${COLLECT_ARGS[@]}" 2>>"$LOG" || COLLECT_RC=$?
  if [ "$COLLECT_RC" = "3" ]; then
    echo "FAIL $AGENT no usable targets configured (collector rc=3 — check ops/config)"
    kb_gate_skip "$AGENT: no usable targets configured" 3
    exit 3
  fi
  if [ "$COLLECT_RC" != "0" ]; then
    # 2026-11-14: a total fetch/parse outage used to be announced as "no new
    # material, 0 model calls" — that hid a missing parser dependency for a
    # whole run. Collection failure is a FAILURE; it still costs 0 tokens.
    printf '## %s Digest — %s\n\nCollection failed (collector rc=%s; see ops/run/%s.log). No model call was made.\n' \
      "$AGENT" "$TODAY" "$COLLECT_RC" "$AGENT" > "$OUT_FILE"
    echo "FAIL $AGENT collector rc=$COLLECT_RC (see $LOG) — 0 model calls"
    kb_fail "collector rc=$COLLECT_RC (fetch/parse outage)" 10
    exit 10
  fi
  DELTA_LINE=$(grep -m1 '^DELTA ' "$DOSSIER" 2>/dev/null || true)
  NEW=$(printf '%s' "$DELTA_LINE" | sed -n 's/.* new=\([0-9][0-9]*\).*/\1/p')
  CHANGED=$(printf '%s' "$DELTA_LINE" | sed -n 's/.* changed=\([0-9][0-9]*\).*/\1/p')
  echo "collector: ${DELTA_LINE:-no DELTA line}"
  if [ "${NEW:-0}" = "0" ] && [ "${CHANGED:-0}" = "0" ]; then
    printf '## %s Digest — %s\n\nNo new material this cycle (news: 0 new, pages: 0 changed).\n' "$AGENT" "$TODAY" > "$OUT_FILE"
    echo "PASS $AGENT → no new material, 0 model calls"
    kb_done
    exit 0
  fi
fi

# --- compose prompt: template + delta (or legacy target list) ---
PROMPT_SRC="$DOSSIER"
[ "$FLEET_LEGACY" = "1" ] && PROMPT_SRC="$NAMES_CFG"
PROMPT=$(python3 - "$PROMPT_TPL" "$PROMPT_SRC" "$TODAY" <<'PY'
import sys
tpl=open(sys.argv[1]).read()
payload=open(sys.argv[2]).read()
print(tpl.replace("{LIST}", payload).replace("{DELTA}", payload).replace("{DATE}", sys.argv[3]))
PY
)
PROMPT_FILE="$RUN_DIR/$AGENT.prompt"; printf '%s' "$PROMPT" > "$PROMPT_FILE"

# --- run: one-shot writer (default) or legacy multi-turn agent (FLEET_LEGACY=1) ---
# 2026-11-14: default is a SINGLE call over the collected delta: no tools, no
# session history, no compaction. The legacy path stays for one rollback release.
MAX_OUT="${ONESHOT_MAX_OUT:-900}"
REAP="$OPS_DIR/bin/worker-reaper.sh"
_run_once() {
  [ -x "$REAP" ] && "$REAP" "$AGENT" 0 >/dev/null 2>&1 || true
  if [ "$FLEET_LEGACY" = "1" ]; then
    "$HERMES_BIN" --profile "$AGENT" chat --query-file "$PROMPT_FILE" -Q -t web,file \
      --reasoning none --run-budget "$RUN_BUDGET" > "$OUT_FILE" 2>>"$LOG" &
    H_PID=$!
    ( sleep "$TIMEOUT_SECS" && kill -TERM "$H_PID" 2>/dev/null; sleep 30; kill -9 "$H_PID" 2>/dev/null ) & WATCHDOG=$!
    set +e
    wait "$H_PID"; rc=$?
    kill "$WATCHDOG" 2>/dev/null; wait "$WATCHDOG" 2>/dev/null
    if [ "$rc" -ne 0 ] && [ -x "$REAP" ]; then "$REAP" "$AGENT" 0 | tail -3; fi
    set +e
    return $rc
  fi
  # Hard stop: oneshot's --timeout bounds the socket, not a wedged process.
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
    echo "WARN $AGENT timed out attempt $attempt/${TIMEOUT_SECS}s — retrying after gateway probe"
    curl -sf -m 5 http://127.0.0.1:8642/health >/dev/null 2>&1 || echo "WARN gateway not healthy before retry"
    sleep $((attempt*10)); continue
  fi
  if [ $rc -eq 127 ]; then
    echo "FAIL $AGENT hermes binary not found at $HERMES_BIN (attempt $attempt) — check PATH/install"
    kb_fail "hermes binary not found rc=127" 10; exit 10
  fi
  if [ $rc -ne 0 ] && [ $attempt -eq 1 ]; then
    echo "WARN $AGENT exited rc=$rc — retrying after 20s"
    sleep 20; continue
  fi
  break
done
if [ $rc -eq 12 ]; then
  echo "FAIL $AGENT output hit the ${MAX_OUT}-token cap — the delta is too large for one call"
  kb_fail "oneshot output truncated (${MAX_OUT} tokens)" 11; exit 11
fi
[ $rc -eq 124 ] || [ $rc -eq 137 ] || [ $rc -eq 143 ] && { echo "FAIL $AGENT timed out after ${TIMEOUT_SECS}s (attempts exhausted)"; kb_fail "timeout after ${TIMEOUT_SECS}s (slow-model)" 9; exit 9; }
if [ $rc -ne 0 ]; then
  REASON=$("$OPS_DIR/bin/failure-reason.sh" "$rc" "$LOG" "$OUT_FILE" 2>/dev/null || echo "writer exited rc=$rc")
  echo "FAIL $AGENT $REASON (see $LOG)"; kb_fail "$REASON" 10; exit 10
fi
if [ -s "$OUT_FILE" ] && grep -qaiE "Operation interrupted|Gateway disconnected" "$OUT_FILE"; then
  REASON=$("$OPS_DIR/bin/failure-reason.sh" "$rc" "$LOG" "$OUT_FILE" 2>/dev/null || echo "interrupted before completion")
  echo "FAIL $AGENT delivered an interruption stub: $REASON"; kb_fail "$REASON" 10; exit 10
fi
grep -qE "## .*(Digest|Research)" "$OUT_FILE" || { echo "FAIL $AGENT digest format missing (see $OUT_FILE)"; kb_fail "digest format missing" 11; exit 11; }

# Expand [n] news citations from <delta>.refs.json. News URLs are Google News
# redirect blobs; the model only sees numbers, so its output stays small.
REFS_FILE="$DOSSIER.refs.json"
if [ -s "$REFS_FILE" ]; then
  python3 - "$OUT_FILE" "$REFS_FILE" <<'PY_REFS'
import json, re, sys
path, refs_path = sys.argv[1], sys.argv[2]
try:
    refs = json.load(open(refs_path))
except Exception:
    sys.exit(0)
text = open(path, errors="replace").read()

# Citations stay as [n] / [n, m] in the body: a Google News URL is ~400 chars
# and inlining 14 of them turned a 12-line digest into unreadable soup. Append
# one Sources block instead.
NUM = r"[0-9]{1,3}"
GROUP = re.compile(r"\[(" + NUM + r"(?:\s*,\s*" + NUM + r")*)\](?!\()")
cited = []
for m in GROUP.finditer(text):
    for n in m.group(1).split(","):
        n = n.strip()
        if n in refs and n not in cited:
            cited.append(n)
if not cited:
    print("refs: digest cited no news item numbers (WARN)")
    sys.exit(0)

lines = ["", "### Sources"]
for n in sorted(cited, key=int):
    r = refs[n]
    url = r["url"] if isinstance(r, dict) else r
    title = (r.get("title") if isinstance(r, dict) else "") or ""
    title = re.sub(r"\s+-\s+[^-]+$", "", title).strip()
    sep = " — " if title else ""
    lines.append("[%s] %s%s%s" % (n, title, sep, url))
if "### Sources" not in text:
    text = text.rstrip() + "\n" + "\n".join(lines) + "\n"
    open(path, "w").write(text)
print("refs: %d source(s) appended" % len(cited))
PY_REFS
fi

# Only a validated digest consumes the delta. A failed writer leaves both the
# news rows and the page snapshots pending, so the next run re-offers them
# instead of reporting "no change" for intelligence nobody ever saw.
"$COLLECT_BIN" commit --agent "$AGENT" >>"$LOG" 2>&1 || true

kb_done
echo "PASS $AGENT → $OUT_FILE ($(wc -l < "$OUT_FILE") lines)"

# --- optional: post digest into its Buzz channel (loud; file remains source of truth) ---
SECRETS="$OPS_DIR/secrets/agent-keys.env"
if [ "${BUZZ_POST_DIGESTS:-0}" = "1" ] && [ -f "$SECRETS" ]; then
  source "$SECRETS"
  VKEY="KEY_${AGENT//-/_}"
  if [ -z "${!VKEY:-}" ]; then
    echo "BUZZ-SKIP $AGENT: KEY_${AGENT//-/_} missing in agent-keys.env" | tee -a "$LOG"
  else
    export BUZZ_RELAY_URL="${BUZZ_RELAY_URL:-http://localhost:3010}"
    # Resolve channel UUID from name (fleet bug fixed 2026-08-26).
    CH=$(BUZZ_PRIVATE_KEY="${!VKEY}" buzz channels list 2>>"$LOG" \
      | python3 -c "import json,sys
try:
    [print(c['channel_id']) for c in json.load(sys.stdin) if c.get('name')=='$AGENT']
except Exception: pass" | head -1)
    if [ -z "$CH" ]; then
      echo "BUZZ-WARN $AGENT: no channel UUID found for #$AGENT — file remains source of truth" | tee -a "$LOG"
    else
      if OUT=$(BUZZ_PRIVATE_KEY="${!VKEY}" buzz messages send --channel "$CH" \
          --content "$(head -c 3500 "$OUT_FILE")" 2>&1); then
        echo "BUZZ-OK $AGENT: posted digest to #$AGENT ($(wc -c < "$OUT_FILE") bytes)" | tee -a "$LOG"
      else
        echo "BUZZ-FAIL $AGENT: buzz send to #$AGENT failed — ${OUT:-no detail}. File remains source of truth." | tee -a "$LOG"
      fi
    fi
  fi
fi

# --- Slack mirror 1:1 to AI Protect Slack #hermes-agents (fire-and-forget, never fails job) ---
# Every Buzz report is mirrored to Slack hermes-agents — single source is still the file.
"$OPS_DIR/lib/notify-slack.sh" "$OUT_FILE" "$AGENT" 2>&1 | tee -a "$LOG" || true

osascript -e "display notification \"$AGENT digest ready\" with title \"Night Ops\"" 2>/dev/null
exit 0
