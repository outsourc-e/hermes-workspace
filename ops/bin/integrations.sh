#!/usr/bin/env bash
# integrations.sh — switch the optional Buzz / Slack integrations on or off.
# Off is a first-class state: gated scripts skip calmly, the buzz launchd jobs
# get the .plist.disabled rename (tailscale-alive convention), health rows show
# SKIP instead of FAIL. The full enable runbook (buzz CLI build, orchestrator
# auth, replay window, slack.env setup) lives in docs/ops/integrations.md —
# read it before running `enable buzz`.
# Usage: ops/bin/integrations.sh status | enable|disable buzz|slack
set -u
OPS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CFG="$OPS_DIR/config/integrations.env"
LA="$HOME/Library/LaunchAgents"
GUID="gui/$(id -u)"
[ -f "$CFG" ] || printf 'ENABLE_BUZZ=0\nENABLE_SLACK=0\n' > "$CFG"

flag() { grep -E "^ENABLE_$1=" "$CFG" | tail -1 | cut -d= -f2; }
set_flag() { sed -i '' -E "s/^ENABLE_$1=.*/ENABLE_$1=$2/" "$CFG"; }

plist_state() {
  if   [ -f "$LA/$1.plist" ];          then echo "loaded"
  elif [ -f "$LA/$1.plist.disabled" ]; then echo "disabled(.plist.disabled)"
  else echo "missing"
  fi
}

cmd_status() {
  echo "integrations — $CFG"
  echo "  buzz : ENABLE_BUZZ=$(flag BUZZ) · relay: $(plist_state com.ops.buzz-relay) · sync: $(plist_state com.ops.buzz-kanban-sync)"
  if command -v buzz >/dev/null 2>&1; then
    echo "  buzz CLI : $(command -v buzz)"
  else
    echo "  buzz CLI : NOT installed — follow docs/ops/integrations.md before enabling"
  fi
  echo "  slack: ENABLE_SLACK=$(flag SLACK) · secrets: $([ -f "$OPS_DIR/secrets/slack.env" ] && echo 'ops/secrets/slack.env present' || echo 'ops/secrets/slack.env MISSING (only .example)')"
}

buzz_plists() { # 1=on 0=off
  for label in com.ops.buzz-relay com.ops.buzz-kanban-sync; do
    if [ "$1" = "1" ]; then
      [ -f "$LA/$label.plist.disabled" ] && mv "$LA/$label.plist.disabled" "$LA/$label.plist"
      if [ -f "$LA/$label.plist" ]; then
        launchctl enable "$GUID/$label" 2>/dev/null || true
        launchctl bootstrap "$GUID" "$LA/$label.plist" 2>/dev/null \
          || launchctl kickstart "$GUID/$label" 2>/dev/null || true
      fi
    else
      launchctl bootout "$GUID/$label" 2>/dev/null || true
      [ -f "$LA/$label.plist" ] && mv "$LA/$label.plist" "$LA/$label.plist.disabled"
      launchctl disable "$GUID/$label" 2>/dev/null || true
    fi
  done
}

case "${1:-status}" in
  status) cmd_status ;;
  enable)
    case "${2:-}" in
      buzz)
        set_flag BUZZ 1; buzz_plists 1
        echo "buzz ON: ENABLE_BUZZ=1, relay + sync launchd jobs reloaded."
        command -v buzz >/dev/null 2>&1 \
          || echo "  WARN buzz CLI not on PATH — every sync tick will FAIL until it is built+installed (docs/ops/integrations.md)."
        echo "  NOTE sync state is frozen at its last successful sweep — decide the replay window (docs/ops/integrations.md §Buzz)."
        ;;
      slack)
        set_flag SLACK 1
        echo "slack ON: ENABLE_SLACK=1."
        [ -f "$OPS_DIR/secrets/slack.env" ] \
          || echo "  WARN ops/secrets/slack.env missing — cp ops/secrets/slack.env.example ops/secrets/slack.env and fill it, or every post logs SLACK-SKIP."
        ;;
      *) echo "usage: $0 status | enable|disable buzz|slack" >&2; exit 64 ;;
    esac ;;
  disable)
    case "${2:-}" in
      buzz)
        set_flag BUZZ 0; buzz_plists 0
        echo "buzz OFF: ENABLE_BUZZ=0, relay + sync unloaded and renamed .plist.disabled; gated scripts now skip calmly."
        ;;
      slack)
        set_flag SLACK 0
        echo "slack OFF: notify-slack.sh prints one 'slack: disabled' line and exits 0."
        ;;
      *) echo "usage: $0 status | enable|disable buzz|slack" >&2; exit 64 ;;
    esac ;;
  *) echo "usage: $0 status | enable|disable buzz|slack" >&2; exit 64 ;;
esac
