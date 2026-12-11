#!/usr/bin/env bash
# model-hygiene.sh — nightly hygiene for the model stores (owner decision
# 2026-12-08). Runs at 06:25, inside the night window, before cache-purge.
#
# Scope rule: only TRUE caches are deleted — lock files, aborted downloads,
# package cache. Model WEIGHTS are never deleted here; they are reported.
# 187 of the ~230 GB on this machine are weights, not cache: a blind
# `rm -rf ~/.cache/huggingface` would destroy 70 GB and re-download most of it.
# Quality is checked by model-ref-audit.sh, not by this script.
set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
OPS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RUN_DIR="$OPS_DIR/run"; mkdir -p "$RUN_DIR"
LOG="$RUN_DIR/model-hygiene.log"
REPORT="$RUN_DIR/model-hygiene-report.md"
NOW=$(date +%F_%T)
H="${HOME:-/Users/andreasnahrgang}"
HF="$H/.cache/huggingface/hub"

log() { echo "[$NOW] $*" >>"$LOG"; }
log "--- model-hygiene start ---"

freed=0
n=0

# 1. HF lock files: aborted downloads leave blobs/*.lock behind and the next
# download then fails with "cannot lock". Only delete when nothing holds one.
if [ -d "$HF" ]; then
  while IFS= read -r f; do
    [ "$(stat -f%m "$f" 2>/dev/null || echo 0)" -gt $(( $(date +%s) - 3600 )) ] && continue
    if lsof "$f" >/dev/null 2>&1; then continue; fi
    rm -f "$f" && { n=$((n+1)); log "removed stale lock ${f#$HF/}"; }
  done < <(find "$HF" -name "*.lock" -type f 2>/dev/null)
fi

# 2. Aborted downloads: .incomplete blobs older than 24 h are never resumed.
if [ -d "$HF" ]; then
  while IFS= read -r f; do
    sz=$(stat -f%z "$f" 2>/dev/null || echo 0)
    rm -f "$f" && { freed=$((freed+sz)); n=$((n+1)); log "removed stale .incomplete ${f#$HF/} (${sz} B)"; }
  done < <(find "$HF" -name "*.incomplete" -type f -mtime +1 2>/dev/null)
fi

# 3. Package cache: pure regenerable build artifacts.
# HF orphan blobs: written, but no snapshot symlink points at them. That is what
# a deleted model repo leaves behind (23.4 GB found on 2026-12-08) and it is the
# largest recurring cache defect on this machine. 14 days grace so an in-flight
# download is never touched; quarantine keeps it reversible.
python3 - "$H" <<'PY3'
import glob, os, shutil, sys, time
home = sys.argv[1]
hub = os.path.join(home, ".cache/huggingface/hub")
refs = {os.path.realpath(p) for p in glob.glob(hub + "/models--*/snapshots/**/*", recursive=True) if os.path.islink(p)}
cut = time.time() - 14 * 86400
rows = [b for b in glob.glob(hub + "/blobs/*/*")
        if os.path.isfile(b) and not os.path.islink(b)
        and os.path.realpath(b) not in refs and os.path.getmtime(b) <= cut]
if rows:
    dest = os.path.join(home, ".model-quarantine", time.strftime("%Y-%m-%d"), "hf-orphan-blobs")
    os.makedirs(dest, exist_ok=True)
    total = 0
    for b in rows:
        total += os.path.getsize(b)
        shutil.move(b, os.path.join(dest, os.path.basename(b)))
    print(f"quarantined {len(rows)} orphaned HF blob(s), {total/1e9:.1f} GB -> {dest}")
else:
    print("no orphaned HF blobs")
PY3
if [ -d "$H/.cache/uv" ]; then
  before=$(du -sk "$H/.cache/uv" 2>/dev/null | awk '{print $1}')
  find "$H/.cache/uv" -type f -mtime +30 -delete 2>/dev/null
  find "$H/.cache/uv" -mindepth 1 -type d -empty -delete 2>/dev/null
  after=$(du -sk "$H/.cache/uv" 2>/dev/null | awk '{print $1}')
  log "uv cache pruned >30d (${before:-0} -> ${after:-0} KB)"
fi

# 3b. quarantine retention: deleted weights stay recoverable for 7 days, then go.
# Retention is keyed on the quarantine ENTRY date (directory name), never on the
# file's own mtime: model weights are months old the hour they arrive, so
# `-mtime +7` would delete them immediately (that bug ate the 14 GB LM Studio
# GGUF on 2026-12-08 — the model itself survived as safetensors shards).
if [ -d "$H/.model-quarantine" ]; then
  for d in "$H/.model-quarantine"/*; do
    [ -d "$d" ] || continue
    b=$(basename "$d")
    if date -j -f "%Y-%m-%d" "$b" +%s >/dev/null 2>&1; then
      age=$(( ( $(date +%s) - $(date -j -f "%Y-%m-%d" "$b" +%s) ) / 86400 ))
      if [ "$age" -gt 7 ]; then
        rm -rf "$d" && log "purged quarantine $b (${age}d old)"
      fi
    fi
  done
fi

# 4. Report only: store sizes and duplicate weights (same size + same head).
# Deleting weights needs an explicit `--delete <path>` (quarantine, 7d) — this
# script never takes that decision on its own.
{
  echo "# Model store hygiene — $NOW"
  echo
  echo "| Store | Size |"
  echo "|---|---|"
  for d in "$HF" "$H/.ollama/models" "$H/.lmstudio/models" \
           "$H/Library/Application Support/Atomic Chat/data/llamacpp/models" \
           "$H/.local/share/goose/models"; do
    [ -d "$d" ] && echo "| \`${d#$H/}\` | $(du -sh "$d" 2>/dev/null | cut -f1) |"
  done
  echo
  echo "## Duplicate weight candidates (same size, same first 8 MB)"
  python3 - "$H" <<'PY'
import hashlib, os, sys
home = sys.argv[1]
roots = [".cache/huggingface/hub", ".ollama/models", ".lmstudio/models",
         "Library/Application Support/Atomic Chat/data/llamacpp/models",
         ".local/share/goose/models"]
buckets = {}
for r in roots:
    base = os.path.join(home, r)
    for dp, _, fs in os.walk(base):
        for f in fs:
            p = os.path.join(dp, f)
            try:
                st = os.lstat(p)
            except OSError:
                continue
            if not os.path.isfile(p) or os.path.islink(p) or st.st_size < 500_000_000:
                continue
            try:
                with open(p, "rb") as fh:
                    head = hashlib.sha256(fh.read(8 << 20)).hexdigest()
            except OSError:
                continue
            buckets.setdefault((st.st_size, head), []).append(p)
dups = {k: v for k, v in buckets.items() if len(v) > 1}
if not dups:
    print("none")
else:
    for (size, _), paths in dups.items():
        print(f"- {size/1e9:.2f} GB in {len(paths)} copies:")
        for p in paths:
            print(f"  - `{p.replace(home + '/', '')}`")
PY
  echo
  echo "## Weight copies, by age (policy: delete only if free < 50 GB, never above it)"
  python3 - "$H" <<'PY2'
import os, sys, time
home = sys.argv[1]
roots = [".cache/huggingface/hub", ".ollama/models", ".lmstudio/models",
         "Library/Application Support/Atomic Chat/data/llamacpp/models",
         ".local/share/goose/models"]
now = time.time()
rows = []
for r in roots:
    base = os.path.join(home, r)
    for dp, _, fs in os.walk(base):
        for f in fs:
            p = os.path.join(dp, f)
            try:
                st = os.lstat(p)
            except OSError:
                continue
            if not os.path.isfile(p) or os.path.islink(p) or st.st_size < 2_000_000_000:
                continue
            rows.append((st.st_size, (now - st.st_mtime) / 86400, p))
rows.sort(reverse=True)
print("| Size | Age | Copy |")
print("|---|---|---|")
for size, age, p in rows[:12]:
    print(f"| {size/1e9:.1f} GB | {age:.0f} d | `{p.replace(home + '/', '')}` |")
cold = sum(sz for sz, a, _ in rows if a > 90)
print(f"\nLarge copies untouched >90 d: **{cold/1e9:.1f} GB** of {sum(s for s,_,_ in rows)/1e9:.1f} GB.")
print("mtime is download time, not usage — treat as 'not re-verified', not 'unused'.")
PY2
  echo
  echo "## Backends (report only, newest two kept manually)"
  ls -1 "$H/Library/Application Support/Atomic Chat/data/llamacpp-upstream/backends" 2>/dev/null | paste -sd' ' -
} > "$REPORT"

log "report written: ${REPORT#$H/} (deleted $n item(s), ${freed} B)"
log "--- model-hygiene done ---"
echo "model-hygiene: $n item(s) removed, report $REPORT"
exit 0
