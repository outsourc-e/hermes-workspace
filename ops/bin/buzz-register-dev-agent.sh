#!/usr/bin/env bash
# buzz-register-dev-agent.sh <name> <channel-name>
# Oeffnet das vorausgefuellte Agent-Formular im Owner-Desktop (buzz agents draft-create).
# Vorbedingungen: CLI gepaart, Kanal existiert, KEY_<name> in ops/secrets/agent-keys.env,
# optional BUZZ_AUTH_TAG in ops/secrets/buzz-auth-tag.env (NIP-OA; ohne Tag nur 'prepared').
set -euo pipefail
NAME="${1:?usage: buzz-register-dev-agent.sh <name> <channel-name>}"
CHANNEL_NAME="${2:?usage: buzz-register-dev-agent.sh <name> <channel-name>}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
set -a
# shellcheck disable=SC1091
source "$ROOT/ops/secrets/agent-keys.env"
[ -f "$ROOT/ops/secrets/buzz-auth-tag.env" ] && source "$ROOT/ops/secrets/buzz-auth-tag.env"
set +a
KEYVAR="KEY_${NAME//-/_}"
export BUZZ_PRIVATE_KEY="${!KEYVAR:?kein Schluessel $KEYVAR in ops/secrets/agent-keys.env}"
UUID="$(buzz channels list | python3 -c 'import json,sys
ch = json.load(sys.stdin)
m = [c["channel_id"] for c in ch if c["name"] == sys.argv[1]]
print(m[0] if m else "")' "$CHANNEL_NAME")"
[ -n "$UUID" ] || { echo "Kanal '$CHANNEL_NAME' nicht gefunden - zuerst im Desktop anlegen"; exit 1; }
PROMPT="$ROOT/ops/run/buzz-register/$NAME.system-prompt.txt"
[ -f "$PROMPT" ] || { echo "kein System-Prompt: $PROMPT"; exit 1; }
buzz agents draft-create --channel "$UUID" --display-name "$NAME" --system-prompt "$PROMPT"
