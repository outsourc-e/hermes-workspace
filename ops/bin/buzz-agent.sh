#!/usr/bin/env bash
# buzz-agent.sh <name> [buzz-acp-flags...] — eine Harness-Identitaet via buzz-acp starten
# Secrets: ops/secrets/agent-keys.env (KEY_<name>), Konfiguration: ops/config/agents/<name>.env
set -euo pipefail
NAME="${1:?usage: buzz-agent.sh <name> [flags]}"
shift
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
set -a
# shellcheck disable=SC1091
source "$ROOT/ops/secrets/agent-keys.env"
[ -f "$ROOT/ops/config/agents/$NAME.conf" ] && source "$ROOT/ops/config/agents/$NAME.conf"
set +a
KEYVAR="KEY_${NAME//-/_}"
export BUZZ_PRIVATE_KEY="${!KEYVAR:?kein Schluessel $KEYVAR in ops/secrets/agent-keys.env}"
exec buzz-acp "$@"
