# Optional integrations: Buzz & Slack (opt-in)

Since 2026-11-30 both integrations are **off by default**, and "off" is a first-class state:

- `ops/config/integrations.env` is the single flag source (`ENABLE_BUZZ=0`, `ENABLE_SLACK=0`).
- Gated call sites print one calm skip line instead of error spam
  (`buzz: disabled …`, `slack: disabled …`, `buzz-kanban-sync: disabled — skipped`).
- The buzz launchd jobs are renamed `.plist.disabled` (same convention as `tailscale-alive`):
  `com.ops.buzz-relay` and `com.ops.buzz-kanban-sync` do not tick while off.
- Health surfaces show SKIP, not FAIL: `post-night-check.sh` prints `SKIP buzz relay :3010 (disabled)`;
  `run-fleet-health.sh` records `"buzz": "SKIP"` in `fleet-inputs-<DATE>/health.json`.
- Explicit env vars (`ENABLE_BUZZ=1`, `ENABLE_SLACK=1`) win over the config file — that is how the
  hermetic batteries (`test-buzz-kanban.sh`, `test-slack-hermes.sh`) force the enabled path.

Switch with `ops/bin/integrations.sh status | enable|disable buzz|slack`.

## Files that carry the gate

| File | Gate |
|---|---|
| `ops/bin/buzz-kanban-sync.sh` | early exit 0 when buzz off (DRYRUN exempt for the battery) |
| `ops/bin/run-night-agent.sh` | Buzz digest-post block + calm skip line |
| `ops/bin/run-product-intel.sh` | Buzz digest/approval block; DRYRUN semantics kept |
| `ops/bin/run-chief-of-staff.sh` | phase 0 harvest (dry semantics), phase 1 dumps, phase 4 publish, phase 5 approvals |
| `ops/bin/run-fleet-health.sh` | L1 probe → SKIP, publish block |
| `ops/bin/post-night-check.sh` | relay check → SKIP row |
| `ops/lib/notify-slack.sh` | one line + exit 0 when slack off |
| `ops/bin/kanban-triage.sh` | (B6) kernel block refused on queued cards → fallback delete + skip-ledger audit |

## Enable runbook — Buzz

1. Verify the CLI is on PATH — `ops/bin/integrations.sh status` must show a buzz CLI path.
   As of 2026-11-30 it is a symlink to `/Applications/Buzz.app/Contents/Resources/bin/buzz` (the
   desktop app links it into `~/.local/bin`); during the Nov 19–30 outage it was absent. If it is
   missing again: `cd ~/srv/buzz && cargo build --release && install -m 0755 target/release/buzz ~/.local/bin/buzz`
2. Auth check with the orchestrator key from `ops/secrets/agent-keys.env`:
   `BUZZ_PRIVATE_KEY="$KEY_orchestrator" BUZZ_RELAY_URL=http://localhost:3010 buzz channels list`
   If this fails while the port answers: the `FAIL relay unreachable / orchestrator not authenticated`
   message in `buzz-kanban-sync.sh` conflates binary-missing / relay-down / 401 — split it before trusting it.
3. `ops/bin/integrations.sh enable buzz` (flips the flag, reloads both launchd jobs).
4. Decide the replay window: the sync state (`ops/run/buzz-kanban-sync.json`) is frozen at its last
   successful sweep (2026-11-19). Either accept the replay of owner verdicts since then, or delete the
   state file for a cold start (B3 precedent — no post storm, lanes re-primed on first sweep).
5. Verify: `tail ops/run/sync.log` shows `sync done: applied=…` within 15 min; `launchctl list | grep buzz`.
6. Known debt when re-enabling: the relay runs a DEBUG build from `~/srv/buzz/target/debug` and
   `buzz-relay.log` has no rotation (65 MB as of 2026-11-30) — build release + add rotation.

## Enable runbook — Slack

1. `cp ops/secrets/slack.env.example ops/secrets/slack.env` and fill
   `SLACK_HERMES_AGENTS_WEBHOOK_URL` (or `SLACK_BOT_TOKEN` + `SLACK_HERMES_AGENTS_CHANNEL`), mode 600.
2. `ops/bin/integrations.sh enable slack`.
3. Smoke test: `ops/tests/test-slack-hermes.sh` (13/13), then one manual
   `ops/lib/notify-slack.sh docs/ops/research/<today>-chief-of-staff.md "Morning Brief"`.

## Why this design (incident 2026-11-19 → 30)

The buzz CLI went missing from `~/.local/bin` around Nov 19. Every 15-min sync tick then failed with a
misleading `FAIL relay unreachable / orchestrator not authenticated` (exit 2) while the relay itself was
healthy; night agents tracebacked `buzz: command not found`; chief-of-staff lost its buzz-channel dumps.
Nothing surfaced it for 11 days. Off-by-default + SKIP-not-FAIL + the switch helper close that class of
silent outage: an integration that is intentionally off is visible as `disabled`, and one that is on but
broken fails loudly at its single reachability check instead of spamming every agent log.
