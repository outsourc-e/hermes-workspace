#!/usr/bin/env bash
# harness-doctor.sh — drift guard for the harness/provider contract.
#
# Contract (docs/ops/harness-provider-contract.md): Buzz Desktop's
# Settings -> Agent setup dialog owns the provider/model record and writes
# ~/.config/goose/config.yaml. This script verifies the three layers agree:
#   (1) goose config.yaml   (2) Buzz agent identities   (3) Ollama
#
# Usage: harness-doctor.sh [--quiet]
# Exit:  0 = no FAIL, 1 = at least one FAIL. WARN never fails the run.
set -u
QUIET=0
[ "${1:-}" = "--quiet" ] && QUIET=1

GOOSE_CFG="${GOOSE_CONFIG:-$HOME/.config/goose/config.yaml}"
BUZZ_AGENTS="$HOME/Library/Application Support/xyz.block.buzz.desktop/agents/identities.json"
OLLAMA_URL="${OLLAMA_URL:-http://127.0.0.1:11434}"

pass=0; warn=0; fail=0
t(){ st="$2"; note="$3"
  case "$st" in PASS) pass=$((pass+1));; WARN) warn=$((warn+1));; *) fail=$((fail+1));; esac
  [ "$QUIET" = 1 ] && [ "$st" = PASS ] && return 0
  printf '| %s | %s | %s |\n' "$1" "$st" "$note"
}

# ---------------------------------------------------------------- layer 1
# Minimal YAML reader: goose config uses two levels only (providers.<name>.<key>).
CFG=$(awk '
  /^active_provider:/ { a=$0; sub(/^active_provider:[ \t]*/,"",a); gsub(/"/,"",a); active=a }
  /^OLLAMA_HOST:/     { h=$0; sub(/^OLLAMA_HOST:[ \t]*/,"",h);     gsub(/"/,"",h); host=h }
  /^providers:[ \t]*$/ { inprov=1; next }
  inprov==1 && /^  [A-Za-z0-9_-]+:/ {
      c=$0; sub(/^  /,"",c); sub(/:.*/,"",c); cur=c
      order=order (order?",":"") c; next }
  inprov==1 && /^    / {
      l=$0; sub(/^    /,"",l); k=l; sub(/:.*/,"",k)
      v=l; sub(/^[^:]*:/,"",v); gsub(/^[ \t]+|[ \t]+$/,"",v); gsub(/"/,"",v)
      if (cur!="") kv[cur "." k]=v; next }
  /^[^ ]/ { inprov=0 }
  END {
      present="no"; for (k in kv) if (index(k, active ".")==1) present="yes";
      print "active=" active;
      print "block=" present;
      print "enabled=" kv[active ".enabled"];
      print "configured=" kv[active ".configured"];
      print "model=" kv[active ".model"];
      print "host=" (kv[active ".host"]!="" ? kv[active ".host"] : host);
      print "providers=" order;
      print "openai_nohost=" ((index("," order ",",",openai,")>0 && kv["openai.host"]=="") ? "1" : "0")
  }' "$GOOSE_CFG" 2>/dev/null)

if [ -z "$CFG" ]; then
  t "H01 goose config readable" FAIL "cannot parse $GOOSE_CFG"
else
  CFG_active=""; CFG_block=""; CFG_enabled=""; CFG_configured=""
  CFG_model=""; CFG_host=""; CFG_providers=""; CFG_openai_nohost=""
  while IFS='=' read -r k v; do
    case "$k" in
      active|block|enabled|configured|model|host|providers|openai_nohost) printf -v "CFG_$k" '%s' "$v" ;;
    esac
  done <<< "$CFG"

  t "H01 goose config readable" PASS "providers: ${CFG_providers:-none}"

  if [ "${CFG_block}" = yes ]; then
    t "H02 active provider block present" PASS "providers.${CFG_active}"
  else
    t "H02 active provider block present" FAIL "no providers.${CFG_active} block — Buzz rejects 'Provider is not configured'"
  fi

  if [ "${CFG_enabled}" = true ]; then
    t "H03 provider enabled" PASS "enabled=true"
  else
    t "H03 provider enabled" WARN "enabled=${CFG_enabled:-<unset>} (Buzz writes true on save)"
  fi

  if [ "${CFG_configured}" = true ]; then
    t "H04 provider configured" PASS "configured=true"
  else
    t "H04 provider configured" FAIL "configured=${CFG_configured:-<unset>} — this is the exact state that fails agent creation"
  fi
fi

# ---------------------------------------------------------------- layer 3
TAGS=$(curl -sf --max-time 5 "$OLLAMA_URL/api/tags" 2>/dev/null)
if [ -z "$TAGS" ]; then
  t "H05 ollama reachable" FAIL "no response from $OLLAMA_URL"
else
  t "H05 ollama reachable" PASS "$OLLAMA_URL"
  M="${CFG_model:-}"
  BASE="${M%%:*}"
  if [ -z "$M" ]; then
    t "H06 active model served" FAIL "no model in providers.${CFG_active}"
  elif printf '%s' "$TAGS" | tr ',' '\n' | grep -q "\"name\":\"$BASE"; then
    t "H06 active model served" PASS "model '$M' present"
  else
    t "H06 active model served" FAIL "model '$M' not served — first agent turn would 404"
  fi
fi

case "${CFG_host:-}" in
  *:8888*) t "H07 endpoint durable" WARN "${CFG_host} is Unsloth Studio (session-scoped key, no launchd)" ;;
  *11434*) t "H07 endpoint durable" PASS "${CFG_host}" ;;
  "")      t "H07 endpoint durable" WARN "no host set — provider default implied" ;;
  *)       t "H07 endpoint durable" WARN "non-standard host '${CFG_host}'" ;;
esac

if [ "${CFG_openai_nohost:-0}" = 1 ]; then
  t "H08 inert provider blocks" WARN "providers.openai has no host — dead but selectable, would fail if picked"
else
  t "H08 inert provider blocks" PASS "no half-configured provider"
fi

# ---------------------------------------------------------------- layer 2
if [ ! -f "$BUZZ_AGENTS" ]; then
  t "H09 Buzz agent identities" WARN "no identities.json (no desktop agent created yet)"
else
  AG=$(python3 -c 'import json,sys
a=json.load(open(sys.argv[1]))
print("count=%d" % len(a))
for x in a: print("agent=|%s|%s|%s|%s" % (x.get("type",""),x.get("name",""),x.get("pubkey","")[:12],x.get("relay","")))' "$BUZZ_AGENTS" 2>/dev/null)
  N=$(printf '%s\n' "$AG" | awk -F= '/^count=/{print $2}')
  if [ "${N:-0}" -ge 1 ]; then
    t "H09 Buzz agent identities" PASS "${N} agent(s) registered"
  else
    t "H09 Buzz agent identities" WARN "0 agents registered"
  fi
  [ "$QUIET" = 0 ] && printf '%s\n' "$AG" | grep '^agent=' | while IFS='|' read -r _ ty nm pk rel; do
    printf '    %-24s %-16s %s… %s\n' "$ty" "$nm" "$pk" "$rel"
  done
  PGA=$(pgrep -f 'Buzz.app/Contents/Resources/bin/goose-acp' | head -1)
  if [ -n "$PGA" ]; then
    t "H10 agent harness running" PASS "goose-acp pid $PGA"
  else
    t "H10 agent harness running" FAIL "identity exists but goose-acp is not running — agent cannot answer"
  fi
fi

[ "$QUIET" = 0 ] && printf '\nSummary: %d PASS / %d WARN / %d FAIL\n' "$pass" "$warn" "$fail"
[ "$fail" -eq 0 ] && exit 0 || exit 1
