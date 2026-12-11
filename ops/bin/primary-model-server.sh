#!/usr/bin/env bash
# primary-model-server.sh — start/stop/status the fleet primary model endpoint on :8555.
# LEGACY FILENAME: docs and ops scripts reference this name. The proxy itself is
# ops/bin/fleet_proxy.py, managed by launchd (com.hermes.fleet-proxy). This script
# only drives that job; it must never start a second proxy on the same port.
# Which model is served is decided by ~/Modelfiles/local (see: llm-switch).
set -euo pipefail

OPS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$OPS_DIR/config/model.env" 2>/dev/null || true
PORT="${PRIMARY_BASE_URL:-http://127.0.0.1:8555/v1}"
PORT="${PORT##*:}"; PORT="${PORT%%/*}"
MODEL="${PRIMARY_MODEL_ID:-local}"
LABEL="com.hermes.fleet-proxy"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
UID_N="$(id -u)"

serving() {
  curl -sf -m 5 "http://127.0.0.1:$PORT/v1/models" 2>/dev/null | grep -q "\"$MODEL\""
}

case "${1:-status}" in
  start)
    if serving; then echo "PASS already serving on :$PORT ($MODEL)"; exit 0; fi
    launchctl print "gui/$UID_N/$LABEL" >/dev/null 2>&1 \
      || launchctl bootstrap "gui/$UID_N" "$PLIST"
    launchctl kickstart -k "gui/$UID_N/$LABEL"
    for i in $(seq 1 20); do
      sleep 1
      if serving; then echo "PASS serving on :$PORT ($MODEL)"; exit 0; fi
    done
    echo "FAIL proxy not serving $MODEL on :$PORT — check $OPS_DIR/run/primary-8555.log"
    exit 1
    ;;
  stop)
    launchctl bootout "gui/$UID_N/$LABEL" 2>/dev/null || true
    echo "PASS stopped (launchd job $LABEL booted out; 'start' bootstraps it again)"
    ;;
  status)
    if serving; then echo "PASS serving on :$PORT ($MODEL)"; exit 0
    else echo "FAIL not serving $MODEL on :$PORT"; exit 1; fi
    ;;
  *) echo "usage: primary-model-server.sh {start|stop|status}"; exit 64 ;;
esac
