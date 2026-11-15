#!/usr/bin/env bash
# cache-purge.sh — daily purge of every cache involved in the Hermes pipeline
# (owner decision 2026-11-09). Whitelist-based: it only touches the item
# classes below, NEVER kanban.db(+WAL), Twenty pg dumps, .hermes sessions,
# .env, or Obsidian reports. Rotates the live model-server log itself.
set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.local/bin:$PATH"
WS_DIR="${WS_DIR:-$(cd "$(dirname "$0")/../.." && pwd)}"
RUN_DIR="$WS_DIR/ops/run"
LOGF="$RUN_DIR/cache-purge.log"
NOW=$(date +%F_%T)
freed() { du -sk "$@" 2>/dev/null | awk '{s+=$1} END {print s+0}'; }
BEFORE_KB=$(freed "$RUN_DIR" "$HOME/.hermes/cache" "$HOME/.hermes"/*/cache "$HOME/.hermes"/*/backups "$HOME/.hermes"/*/audio_cache 2>/dev/null)

log() { echo "[$NOW] $*" >>"$LOGF"; }
log "--- cache-purge start ---"

# 1. ops/run debt: rotated logs, tmp files, stale locks/pids >3d, old ledgers
find "$RUN_DIR" -maxdepth 1 \( -name "*.rotated" -o -name "*.tmp" -o -name "*.tmp.md" \) -type f -mtime +1 -delete -print 2>/dev/null | log
find "$RUN_DIR" -maxdepth 1 \( -name "*.lock" -o -name "*.pid" \) -type f -mtime +3 -delete -print 2>/dev/null | log

# 2. quarantine dir: keep ONLY the last 24h (guard's undo window), purge older
if [ -d "$RUN_DIR/quarantine" ]; then
  find "$RUN_DIR/quarantine" -type f -mtime +1 -delete -print 2>/dev/null | log
  find "$RUN_DIR/quarantine" -mindepth 1 -type d -empty -delete 2>/dev/null
fi

# 3. live model-server log: launchd holds the fd open, so rotate by
# TRUNCATING in place at 250 MB (no mv — a moved file would keep receiving
# the daemon's writes). A pre-launchd-era copy, if any, gets purged below.
PL="$RUN_DIR/primary-8555.log"
if [ -f "$PL" ]; then
  SIZE=$(stat -f%z "$PL" 2>/dev/null || echo 0)
  if [ "$SIZE" -gt 262144000 ]; then
    : > "$PL"
    log "truncated primary-8555.log (${SIZE} bytes)"
  fi
fi
# old rotated copies >7d (legacy naming, except today's)
find "$RUN_DIR" -maxdepth 1 -name "primary-8555.log.*-rotated" -type f -mtime +7 -delete -print 2>/dev/null | log

# 4. gateway cron output stubs >30d (tiny fail notes accumulate forever)
find "$HOME/.hermes/cron/output" -type f -mtime +30 -delete -print 2>/dev/null | log

# 5. per-profile caches: audio_cache, cache, backups >7d
for d in "$HOME/.hermes"/*/audio_cache "$HOME/.hermes"/*/cache; do
  [ -d "$d" ] && find "$d" -type f -mtime +7 -delete -print 2>/dev/null | log
done

# 6. pipeline scratch raws in /tmp (>24h for daily jobs)
find /tmp -maxdepth 1 -type f \( -name "kritis_*_raw.txt" -o -name "shadow_ai_raw.txt" -o -name "ai_protect_raw.txt" \) -mtime +1 -delete -print 2>/dev/null | log
# ...but the WEEKLY Shadow AI vacuum runs on Sundays only (f3221063fb96 at 22:30).
# Purging its raw after 1 day left cron-health reporting "artifact missing" for
# six days out of seven. Keep it for the weekly cadence (7 d + 1 d slack).
find /tmp -maxdepth 1 -type f -name "shadow_ai_weekly_raw.txt" -mtime +8 -delete -print 2>/dev/null | log

# 7. workspace runtime logs >7d
find "$WS_DIR/.runtime" -type f -mtime +7 -delete 2>/dev/null

# 8. orphaned Hermes managed workers (>2h). 2026-11-12 incident: a chief-of-
# staff worker outlived its runner's SIGTERM and held the single Ollama slot
# for 4h38m, issuing 50-63k-token requests the whole time. The reaper is
# conservative: only agent.managed_worker, only fleet profiles, only >2h.
if [ -x "$WS_DIR/ops/bin/worker-reaper.sh" ]; then
  for P in competitor-scout customer-watcher product-intel partner-radar chief-of-staff fleet-health-monitor; do
    "$WS_DIR/ops/bin/worker-reaper.sh" "$P" 7200 2>/dev/null | grep '^REAP' | while IFS= read -r l; do log "$l"; done
  done
fi

AFTER_KB=$(freed "$RUN_DIR" "$HOME/.hermes/cache" "$HOME/.hermes"/*/cache "$HOME/.hermes"/*/backups "$HOME/.hermes"/*/audio_cache 2>/dev/null)
log "--- cache-purge done — approx freed: $((BEFORE_KB > AFTER_KB ? BEFORE_KB - AFTER_KB : 0)) KB (dirs tracked) ---"
exit 0
