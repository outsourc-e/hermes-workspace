#!/usr/bin/env bash
# test-ops-schedules.sh — static battery for the launchd schedule layer.
# Guards the Oct 2026 outage class: stale production launcher (run-server.js),
# repo/installed plist drift, duplicate supervisors, tailnet coupling.
# No mocks, no services needed; anytime-safe. (OS01–OS08, PASS/FAIL/SKIP.)
#
# Usage: ops/tests/test-ops-schedules.sh [-v]
set -u
WS_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
LAUNCHD="$WS_DIR/ops/launchd"
INST="$HOME/Library/LaunchAgents"
VERBOSE="${1:-}"
PASS=0; FAIL=0; CURRENT=""
say() { [ "$VERBOSE" = "-v" ] && echo "    $*"; }
t_pass() { PASS=$((PASS+1)); echo "PASS $CURRENT"; }
t_fail() { FAIL=$((FAIL+1)); echo "FAIL $CURRENT — $*"; }
t_skip() { echo "SKIP $CURRENT ($1)"; }
t_start() { CURRENT="$1"; say ""; say "▶ $1"; }

# ── OS01 all repo plists parse ──
t_start "OS01 all ops/launchd plists parse"
bad=""
for p in "$LAUNCHD"/*.plist; do
  plutil -lint "$p" >/dev/null 2>&1 || bad="$bad $(basename "$p")"
done
[ -z "$bad" ] && t_pass || t_fail "unparseable:$bad"

# ── OS02 installed workspace plist in sync with repo ──
t_start "OS02 installed com.ops.hermes-workspace.plist in sync with repo"
if [ ! -f "$INST/com.ops.hermes-workspace.plist" ]; then
  t_fail "not installed"
elif diff -q "$LAUNCHD/com.ops.hermes-workspace.plist" "$INST/com.ops.hermes-workspace.plist" >/dev/null 2>&1; then
  t_pass
else t_fail "drift — copy ops/launchd over ~/Library/LaunchAgents and reload"; fi

# ── OS03 no installed ops plist references run-server ──
t_start "OS03 no installed plist references stale run-server.js"
hits=$(grep -l "run-server" "$INST"/com.ops.*.plist 2>/dev/null || true)
[ -z "$hits" ] && t_pass || t_fail "stale refs in: $hits"

# ── OS04 tailscale-alive unloaded in local mode ──
t_start "OS04 tailscale-alive unloaded in local-only mode"
if [ "${TAILNET_OPTIONAL:-0}" = "1" ]; then t_skip "TAILNET_OPTIONAL=1"
elif launchctl list 2>/dev/null | grep -q "com.ops.tailscale-alive"; then
  t_fail "loaded — bootout gui/$(id -u)/com.ops.tailscale-alive"
else t_pass; fi

# ── OS05 stale duplicate supervisor absent ──
t_start "OS05 stale com.hermes.workspace not loaded"
if launchctl list 2>/dev/null | grep -q "com.hermes.workspace"; then
  t_fail "loaded — bootout gui/$(id -u)/com.hermes.workspace"
else t_pass; fi

# ── OS06 net.env gateway URL is localhost in local mode ──
t_start "OS06 net.env HERMES_GW_URL is localhost in local-only mode"
if [ "${TAILNET_OPTIONAL:-0}" = "1" ]; then t_skip "TAILNET_OPTIONAL=1"
else
  gw=$(grep -E "^HERMES_GW_URL=" "$WS_DIR/ops/config/net.env" 2>/dev/null | cut -d= -f2)
  [ "$gw" = "http://127.0.0.1:8642" ] && t_pass || t_fail "got: ${gw:-missing}"
fi

# ── OS07 every plist entrypoint exists and is executable ──
t_start "OS07 every launchd entrypoint script exists + executable"
missing=""
for p in "$LAUNCHD"/*.plist; do
  while IFS= read -r arg; do
    case "$arg" in
      *.sh)
        # inline `-c` command lines end with the script token — test that
        # token, not the whole command string (2026-11-06: production plist
        # runs `exec bash scripts/start-stable.sh` inside a single arg).
        shp="${arg##* }"
        case "$shp" in
          */*) ;;
          *) [ -f "$WS_DIR/$shp" ] && shp="$WS_DIR/$shp" ;;
        esac
        [ -x "$shp" ] || missing="$missing $(basename "$p"):$arg" ;;
      *cd\ *)
        dir=$(printf '%s' "$arg" | sed -E 's/.*cd[[:space:]]+([^ ;]+).*/\1/; s#^~/#'"$HOME"'/#')
        [ -d "$dir" ] || missing="$missing $(basename "$p"):cdir:$dir" ;;
    esac
  done < <(python3 -c "
import plistlib
d=plistlib.load(open('$p','rb'))
for a in d.get('ProgramArguments',[]):
    print(a)" 2>/dev/null)
done
[ -z "$missing" ] && t_pass || t_fail "missing:$missing"

# ── OS08 workspace job healthy (loaded + exit 0) ──
t_start "OS08 com.ops.hermes-workspace loaded and healthy"
# Healthy = loaded AND (a live pid, or last exit 0). A deliberate
# `launchctl kickstart -k` records -15 (the SIGTERM it sent) and keeps that in
# the "last exit" column for the whole life of the new instance, so requiring
# exactly 0 turned every planned restart into a red battery.
line=$(launchctl list 2>/dev/null | awk '$3=="com.ops.hermes-workspace"')
if [ -z "$line" ]; then
  t_fail "not loaded"
else
  pid=$(printf '%s' "$line" | awk '{print $1}')
  code=$(printf '%s' "$line" | awk '{print $2}')
  if [ "$pid" != "-" ]; then
    t_pass
  elif [ "$code" = "0" ]; then
    t_pass
  else
    t_fail "not running and last exit=$code"
  fi
fi

# ── OS09 pinned night timetable (2026-11-12: jobs must not overlap) ──
# One Ollama slot. Every model job needs a deterministic, non-overlapping start;
# interval-based cron had drifted them into the same minute. This asserts the
# exact launchd times so a future edit cannot silently reintroduce collisions.
t_start "OS09 launchd night timetable is pinned and non-overlapping"
declare -a EXPECT=(
  "com.ops.night-power:1:35"
  "com.ops.pre-night-check:1:40"
  "com.ops.agent-competitor-scout:1:50"
  "com.ops.agent-customer-watcher:2:35"
  "com.ops.agent-product-intel:3:20"
  "com.ops.agent-partner-radar:4:5"
  "com.ops.agent-chief-of-staff:5:15"
  "com.ops.fleet-health-monitor:6:5"
  "com.ops.kanban-reconcile:6:20"
  "com.ops.post-night-check:6:35"
  "com.ops.kanban-triage:6:40"
  "com.ops.model-hygiene:6:25"
  "com.ops.cache-purge:6:50"
)
drift=""
for e in "${EXPECT[@]}"; do
  IFS=: read -r lbl want_h want_m <<< "$e"
  p="$LAUNCHD/$lbl.plist"
  [ -f "$p" ] || { drift="$drift $lbl:missing"; continue; }
  got_h=$(/usr/libexec/PlistBuddy -c "Print :StartCalendarInterval:Hour" "$p" 2>/dev/null)
  got_m=$(/usr/libexec/PlistBuddy -c "Print :StartCalendarInterval:Minute" "$p" 2>/dev/null)
  { [ "$got_h" = "$want_h" ] && [ "$got_m" = "$want_m" ]; } || drift="$drift $lbl:${got_h:-?}:${got_m:-?}≠$want_h:$want_m"
done
# also assert repo == installed so launchd runs what the test checked
for e in "${EXPECT[@]}"; do
  IFS=: read -r lbl _ <<< "$e"
  diff -q "$LAUNCHD/$lbl.plist" "$INST/$lbl.plist" >/dev/null 2>&1 || drift="$drift $lbl:installed-drift"
done
[ -z "$drift" ] && t_pass || t_fail "timetable:$drift"

# ── OS10 cron-health refresher is installed and loaded ──
# cron-gate.sh fails closed when last-24h-health.json is older than 90 min, and
# com.ops.cron-health is the only writer. On 2026-11-13 the plist existed in the
# repo but had never been installed, so the snapshot was 14 h old and every
# gate consumer would have been refused (2026-11-12 remediation, §2.9).
t_start "OS10 com.ops.cron-health installed, loaded, refreshes gate snapshot"
if [ ! -f "$INST/com.ops.cron-health.plist" ]; then
  t_fail "not installed — cp ops/launchd/com.ops.cron-health.plist ~/Library/LaunchAgents/ && launchctl bootstrap gui/$(id -u) …"
elif ! diff -q "$LAUNCHD/com.ops.cron-health.plist" "$INST/com.ops.cron-health.plist" >/dev/null 2>&1; then
  t_fail "installed drift — reinstall from ops/launchd"
elif ! launchctl list 2>/dev/null | grep -q "com.ops.cron-health"; then
  t_fail "installed but not loaded"
else
  iv=$(/usr/libexec/PlistBuddy -c "Print :StartInterval" "$INST/com.ops.cron-health.plist" 2>/dev/null)
  case "$iv" in ''|*[!0-9]*) t_fail "no StartInterval (must be ≤1800 s, gate closes at 90 min)";;
    *) [ "$iv" -le 1800 ] && t_pass || t_fail "StartInterval ${iv}s > 1800s (gate closes at 90 min)";;
  esac
fi

# ── OS11 every installed com.ops plist matches the repo copy ──
# OS09 pins the six night jobs by time; this catches the rest (comments, env,
# paths). 2026-11-13: the repo was the only place OLLAMA_KEEP_ALIVE=-1 existed
# until the installed copy was refreshed.
t_start "OS11 every installed com.ops plist matches the repo copy"
drift=""
for p in "$LAUNCHD"/com.ops.*.plist; do
  b=$(basename "$p")
  [ -f "$INST/$b" ] || continue          # not installed is OS10's/another job's concern
  diff -q "$p" "$INST/$b" >/dev/null 2>&1 || drift="$drift $b"
done
[ -z "$drift" ] && t_pass || t_fail "drift — reinstall:$drift"

# ── OS12 the gateway kanban dispatcher claims nothing ──
# 2026-11-14: the fleet is driven by launchd + `hermes cron`. While the gateway
# dispatcher also claimed `night-run:` cards it spawned a second agent session
# for a job the runner already had, competing for the one Ollama slot; it
# claimed product-intel's mid-run card, crashed on a sleeping host, retried and
# left the card stuck in `ready`. `kanban.dispatch_profiles: []` is fail-closed:
# no claims, while reconcile/notify keep working.
t_start "OS12 gateway kanban dispatcher is fail-closed (claims no cards)"
if ! command -v hermes >/dev/null 2>&1; then
  t_skip "hermes not on PATH"
else
  allow=$(hermes kanban diagnostics 2>/dev/null | sed -n 's/^kanban\.dispatch_profiles: //p' | head -1)
  case "$allow" in
    "none"*) t_pass ;;
    "")      t_fail "no diagnostics output — cannot prove the dispatcher is fail-closed" ;;
    *)       t_fail "dispatcher claims: $allow — the gateway will spawn a second session per night-run card; set kanban.dispatch_profiles: [] in ~/.hermes/config.yaml" ;;
  esac
fi

# ── OS13 every scheduled ops job runs inside the night window (2026-12-08) ──
# Night-only policy: NIGHT_START_HOUR..NIGHT_END_HOUR from ops/config/window.env.
# Interval-based watchdogs (cron-health, ollama-env) are exempt by design.
t_start "OS13 no scheduled ops job starts outside the night window"
. "$WS_DIR/ops/bin/night-window.sh"
out=""
for p in "$LAUNCHD"/com.ops.*.plist; do
  lbl=$(basename "$p" .plist)
  h=$(/usr/libexec/PlistBuddy -c "Print :StartCalendarInterval:Hour" "$p" 2>/dev/null) || continue
  in_night_window "$h" || out="$out $lbl:${h}h"
done
for lbl in com.ops.day-catchup com.ops.day-power; do
  [ -f "$INST/$lbl.plist" ] && out="$out $lbl:still-installed"
done
[ -z "$out" ] && t_pass || t_fail "outside window or not retired:$out"

echo
echo "== ops-schedules battery: $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
