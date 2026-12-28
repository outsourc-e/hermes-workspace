#!/usr/bin/env bash
# test-agent-detector.sh — W7 agent-detector Go plugin battery.
#
# Guards ops/agent-detector: vet, unit tests (plugin hooks + scorer + CLI env
# config), CLI build via scripts/build-agent-detector.sh, and a hermetic rule
# score in observe vs block mode. Skips cleanly when Go is not installed.
#
# Usage: ops/tests/test-agent-detector.sh [-v]; exit 0 = green, 1 = any FAIL
# (PASS/WARN/FAIL conventions per test-hermes-health.sh; test-log is append-only).
set -u
OPS_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
VERBOSE=0; [ "${1:-}" = "-v" ] && VERBOSE=1
pass=0; warn=0; fail=0
MOD_DIR="$OPS_DIR/ops/agent-detector"
BUILD_SH="$OPS_DIR/scripts/build-agent-detector.sh"
BIN="$MOD_DIR/bin/agent-detector"

t(){ t_name="$1"; t_status="$2"; t_note="$3"
  case "$t_status" in
    PASS) pass=$((pass+1)); s="PASS";;
    WARN) warn=$((warn+1)); s="WARN";;
    *)    fail=$((fail+1)); s="FAIL";;
  esac
  s_note=$(printf '%s' "$t_note" | tr '\n' '|' | sed 's/§/ …/g' | cut -c1-220)
  echo "| test-agent-detector | $t_name | $t_status | $s_note |"
  if [ "$VERBOSE" = 1 ] || [ "$t_status" != "PASS" ]; then
    echo "  $s $t_name: $s_note"
  fi
}

if ! command -v go >/dev/null 2>&1; then
  echo "| test-agent-detector | AD | SKIP | go toolchain not installed |"
  echo "AD SKIP: go not in PATH — agent-detector battery idle"
  exit 0
fi

TMP="$(mktemp -d /tmp/agent-detector.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

cd "$MOD_DIR" || exit 1

# AD01: vet
out=$(go vet ./... 2>&1); rc=$?
if [ "$rc" = 0 ]; then
  t "AD01 go vet" PASS "go vet ./... clean"
else
  t "AD01 go vet" FAIL "rc=$rc: $(printf '%s' "$out" | tail -3)"
fi

# AD02: unit tests (plugin hooks, scorer, CLI env config)
out=$(go test ./... 2>&1); rc=$?
if [ "$rc" = 0 ]; then
  t "AD02 go test" PASS "$(printf '%s' "$out" | grep -c '^ok' | tr -d ' ') packages ok"
else
  t "AD02 go test" FAIL "rc=$rc: $(printf '%s' "$out" | tail -3)"
fi

# AD03: build via the house script
out=$(bash "$BUILD_SH" 2>&1); rc=$?
if [ "$rc" = 0 ] && [ -x "$BIN" ]; then
  t "AD03 build via scripts/build-agent-detector.sh" PASS "$(printf '%s' "$out" | tail -1)"
else
  t "AD03 build via scripts/build-agent-detector.sh" FAIL "rc=$rc: $(printf '%s' "$out" | tail -2)"
fi

# AD04/AD05/AD06: hermetic CLI smoke — headless UA + tools scores as agent
SIG='{"user_agent":"HeadlessChrome/124","tool_call_count":6,"has_system_prompt":true,"tool_choice":"required","message_count":1}'

if [ -x "$BIN" ]; then
  out=$(printf '%s' "$SIG" | AGENT_DETECTOR_BLOCK_MODE=observe "$BIN" 2>&1); rc=$?
  if [ "$rc" = 0 ] && grep -q '"would_block":true' <<<"$out" && grep -q '"blocked":false' <<<"$out"; then
    t "AD04 observe scores would_block, allows exit 0" PASS "$out"
  else
    t "AD04 observe scores would_block, allows exit 0" FAIL "rc=$rc: $out"
  fi

  out=$(printf '%s' "$SIG" | AGENT_DETECTOR_BLOCK_MODE=block AGENT_DETECTOR_THRESHOLD=0.5 "$BIN" 2>&1); rc=$?
  if [ "$rc" = 2 ] && grep -q '"blocked":true' <<<"$out"; then
    t "AD05 block mode exits 2 on agent traffic" PASS "rc=2 $out"
  else
    t "AD05 block mode exits 2 on agent traffic" FAIL "rc=$rc: $out"
  fi

  out=$(printf '%s' "$SIG" | AGENT_DETECTOR_BLOCK_MODE=nope "$BIN" 2>&1); rc=$?
  if [ "$rc" = 1 ] && [ -n "$out" ]; then
    t "AD06 invalid AGENT_DETECTOR_BLOCK_MODE rejected (rc=1)" PASS "$out"
  else
    t "AD06 invalid AGENT_DETECTOR_BLOCK_MODE rejected (rc=1)" FAIL "rc=$rc: $out"
  fi
else
  t "AD04 observe scores would_block, allows exit 0" FAIL "binary missing: $BIN"
  t "AD05 block mode exits 2 on agent traffic" FAIL "binary missing: $BIN"
  t "AD06 invalid AGENT_DETECTOR_BLOCK_MODE rejected (rc=1)" FAIL "binary missing: $BIN"
fi

echo "test-agent-detector: pass=$pass warn=$warn fail=$fail"
[ "$fail" -eq 0 ]
