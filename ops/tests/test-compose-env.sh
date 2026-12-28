#!/usr/bin/env bash
# test-compose-env.sh — OS12 compose env-file battery (2026-12-28).
#
# Guards the .env/docker-compose parse breakage class: docker compose reads
# the project .env TWICE with a strict dotenv parser — for ${} interpolation
# (auto-load) and for every env_file: directive. `docker compose config -q`
# in the repo root exercises both paths, which is exactly what
# `docker compose up` (and the VS Code devcontainer) do before anything else.
# A .env that vite/node accept can still break compose — the original case:
# a double-quoted value containing unescaped inner double quotes.
#
# Checks (whole suite skips when docker is unavailable — daemon state itself
# is night-services' job):
#   OS12-1  .env.example + docker-compose.yml parse (hermetic: env_file
#           directives reset via temp override — never reads a local .env)
#   OS12-2  same with the docker-compose.dev.yml overlay
#   OS12-3  local .env (when present) parses through BOTH compose paths
#
# Usage: ops/tests/test-compose-env.sh [-v]; exit 0 = green, 1 = any FAIL.
set -u
OPS_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
VERBOSE=0; [ "${1:-}" = "-v" ] && VERBOSE=1
pass=0; warn=0; fail=0

t(){ t_name="$1"; t_status="$2"; t_note="$3"
  case "$t_status" in
    PASS) pass=$((pass+1)); s="PASS";;
    WARN) warn=$((warn+1)); s="WARN";;
    *)    fail=$((fail+1)); s="FAIL";;
  esac
  s_note=$(printf '%s' "$t_note" | tr '\n' '|' | sed 's/§/ …/g' | cut -c1-220)
  echo "| test-compose-env | $t_name | $t_status | $s_note |"
  if [ "$VERBOSE" = 1 ] || [ "$t_status" != "PASS" ]; then
    echo "  $s $t_name: $s_note"
  fi
}

if ! command -v docker >/dev/null 2>&1; then
  echo "| test-compose-env | OS12 | SKIP | docker not installed |"
  echo "OS12 SKIP: docker not installed — compose env guard idle"
  exit 0
fi
if ! docker info >/dev/null 2>&1; then
  echo "| test-compose-env | OS12 | SKIP | docker daemon unreachable |"
  echo "OS12 SKIP: docker daemon unreachable (daemon alarms belong to night-services)"
  exit 0
fi

FIX="$(mktemp -d /tmp/compose-env.XXXXXX)"
trap 'rm -rf "$FIX"' EXIT

# Hermetic override: drop every env_file directive so the template checks can
# never be poisoned by a developer's private .env (and work on machines that
# have none — incl. CI runners).
{
  echo "services:"
  awk '/^services:/{s=1;next} s && /^[A-Za-z0-9_-]+:/{s=0} s && /^  [A-Za-z0-9_-]+:/{n=$1; sub(/:$/,"",n); print "  " n ":"; print "    env_file: !reset []"}' "$OPS_DIR/docker-compose.yml"
} > "$FIX/no-envfile.yml"

cd "$OPS_DIR" || exit 1

if docker compose -f docker-compose.yml -f "$FIX/no-envfile.yml" --env-file .env.example config -q >/dev/null 2>"$FIX/e1"; then
  t "OS12-1 template parse" PASS ".env.example as interpolation source + compose model"
else
  t "OS12-1 template parse" FAIL "$(head -1 "$FIX/e1")"
fi

if docker compose -f docker-compose.yml -f docker-compose.dev.yml -f "$FIX/no-envfile.yml" --env-file .env.example config -q >/dev/null 2>"$FIX/e2"; then
  t "OS12-2 dev overlay parse" PASS "docker-compose.dev.yml overlay validated"
else
  t "OS12-2 dev overlay parse" FAIL "$(head -1 "$FIX/e2")"
fi

if [ -f .env ]; then
  if docker compose -f docker-compose.yml config -q >/dev/null 2>"$FIX/e3"; then
    t "OS12-3 local env parse (both paths)" PASS "interpolation auto-load + env_file directives"
  else
    t "OS12-3 local env parse (both paths)" FAIL "$(head -1 "$FIX/e3") — see docs/troubleshooting.md"
  fi
else
  t "OS12-3 local env parse (both paths)" WARN "no local .env — skipped (create one from .env.example)"
fi

echo "test-compose-env: pass=$pass warn=$warn fail=$fail"
[ "$fail" -eq 0 ]
