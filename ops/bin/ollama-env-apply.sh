#!/bin/bash
# ollama-env-apply.sh — keep the local Ollama serve at ONE decode slot.
#
# 2026-11-11: reverted the R7 OLLAMA_NUM_PARALLEL=3 fan-out. Ollama 0.40.16
# does support qwen35 slots (the 0.40.14 "architecture does not support
# parallel requests" limitation is gone), but three 64K slots cost 12 GiB of
# KV cache and pushed the 64 GB Mac into swap. One 64K slot is ~13 GB resident
# and matches the actual Hermes workload. Raise the count only if queueing is
# observed (see docs/ops/2026-11-11-operations-report.md §9).
#
# Why this script: the running server is Ollama.app's GUI-spawned `ollama serve`
# (unsupervised besides the app). Env vars only take effect at server start, so
# the script is idempotent: set GUI-domain env, verify the LIVE server carries
# it (ps eww), and only if it does not — restart the app gracefully, wait for
# the port, re-verify. A login LaunchAgent (com.ops.ollama-env.plist) re-asserts
# this after every reboot.
#
# Side effect of a restart: interactive `ollama run` CLI carts are dropped (they
# reconnect trivially). Nothing scheduled depends on :11434 continuity.
#
# Usage: ollama-env-apply.sh [parallel-count]   (default 1)
# Exit 0 PASS / 1 FAIL. Log: ops/run/ollama-env.log
set -u
VAL="${1:-1}"
CTX="${OLLAMA_CONTEXT_LENGTH_TARGET:-65536}"
# 2026-11-13: a research agent's gap between tool turns is 2-4 min, so the 5 min
# default keep-alive expired mid-run. Each expiry costs a ~100 s reload plus a
# full re-prefill of the 20-60K context on the next turn — enough to blow a
# 35 min slot on its own (measured: 3 sessions + 2 reloads = 7 tok/s prefill).
# The model is the 24/7 fleet model anyway, so keep it resident.
KA="${OLLAMA_KEEP_ALIVE_TARGET:--1}"
LOG="${OLLAMA_ENV_LOG:-$(cd "$(dirname "$0")/../run" 2>/dev/null && pwd)/ollama-env.log}"
PORT=11434
log(){ echo "[$(date +%F_%T)] $*" >> "$LOG"; }

# 2026-11-11: `open -a` hands the CALLING shell's environment to the app, and
# the Ollama Electron main (runningboard job) snapshots it at launch. If this
# script is run from a shell that still exports OLLAMA_NUM_PARALLEL=3, the app
# (and the serve it spawns) inherits 3 no matter what launchctl setenv says.
# Export the target values here so every (re)launch is self-consistent.
export OLLAMA_NUM_PARALLEL="$VAL"
export OLLAMA_CONTEXT_LENGTH="$CTX"
export OLLAMA_KEEP_ALIVE="$KA"

log "--- ollama-env-apply start (target OLLAMA_NUM_PARALLEL=$VAL keep_alive=$KA) ---"
launchctl setenv OLLAMA_NUM_PARALLEL "$VAL" || { log "FAIL launchctl setenv"; exit 1; }
launchctl setenv OLLAMA_KEEP_ALIVE "$KA" || { log "FAIL launchctl setenv KEEP_ALIVE"; exit 1; }
log "set GUI-domain OLLAMA_NUM_PARALLEL=$VAL OLLAMA_KEEP_ALIVE=$KA"

serve_pid(){ pgrep -f '/Applications/Ollama.app/Contents/Resources/ollama serve' | head -1; }
port_up(){ curl -s -m 3 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/" 2>/dev/null | grep -q 404 \
  || curl -s -m 3 "http://127.0.0.1:$PORT/api/version" >/dev/null 2>&1; }
env_ok(){ local p; p=$(serve_pid); [ -n "$p" ] && ps eww -p "$p" 2>/dev/null \
  | tr ' ' '\n' | grep -qx "OLLAMA_NUM_PARALLEL=$VAL" \
  && ps eww -p "$p" 2>/dev/null | tr ' ' '\n' | grep -qx "OLLAMA_KEEP_ALIVE=$KA"; }

if ! serve_pid >/dev/null; then
  log "server not running — launching Ollama.app"
  open -ga Ollama
  i=0; while [ $i -lt 30 ] && ! { serve_pid >/dev/null && port_up; }; do sleep 2; i=$((i+1)); done
fi

if serve_pid >/dev/null && env_ok; then
  log "PASS live server (pid $(serve_pid)) already carries OLLAMA_NUM_PARALLEL=$VAL"; exit 0
fi

p=$(serve_pid)
if [ -n "$p" ]; then
  log "live server pid=$p lacks the env — restarting the whole Ollama.app (interactive ollama run carts will drop)"
  osascript -e 'tell application "Ollama" to quit' >/dev/null 2>&1
  i=0; while [ $i -lt 10 ] && pgrep -f 'Ollama.app/Contents/MacOS/Ollama' >/dev/null 2>&1; do sleep 2; i=$((i+1)); done
  # Electron ignores AppleScript quit when its menu-bar app is torn: SIGTERM the main process
  pgrep -f 'Ollama.app/Contents/MacOS/Ollama' >/dev/null 2>&1 && { log "WARN AppleScript quit ignored — SIGTERM the Electron main"; pkill -TERM -f 'Ollama.app/Contents/MacOS/Ollama' 2>/dev/null; sleep 3; }
  pkill -TERM -f 'Ollama.app.*ollama serve' 2>/dev/null
  sleep 4
fi
unset p

log "launching Ollama.app"
# `open -ga` on a RUNNING app is a no-op: a pre-existing Electron process keeps
# its stale env snapshot and respawns the serve without the var — enforced by
# the full kill above.
open -ga Ollama
i=0; while [ $i -lt 30 ] && ! { serve_pid >/dev/null && port_up; }; do sleep 2; i=$((i+1)); done

p=$(serve_pid)
if [ -n "$p" ] && port_up && env_ok; then
  log "PASS restarted server pid=$p carries OLLAMA_NUM_PARALLEL=$VAL (port $PORT up)"; exit 0
fi
log "FAIL server not serving with env (pid=${p:-none}, port_up=$(port_up && echo yes || echo no), env_ok=$(env_ok && echo yes || echo no))"
exit 1
