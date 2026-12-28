#!/usr/bin/env bash
# build-agent-detector.sh — build the agent-detector CLI from ops/agent-detector.
# Output: ops/agent-detector/bin/agent-detector (gitignored).
# Skips cleanly (exit 0) when the Go toolchain is not installed.
# Usage: bash scripts/build-agent-detector.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/ops/agent-detector"
OUT="$SRC/bin/agent-detector"

if ! command -v go >/dev/null 2>&1; then
  echo "[agent-detector] SKIP: go toolchain not found in PATH — install Go 1.27+ to build" >&2
  exit 0
fi

cd "$SRC"
mkdir -p "$(dirname "$OUT")"
go build -o "$OUT" ./cmd/agent-detector
echo "[agent-detector] built $OUT"
