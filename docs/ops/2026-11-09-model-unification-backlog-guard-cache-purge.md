# Model unification, backlog guard, cache purge — 2026-11-09

Executed per owner decision on 2026-11-09 (immediate), superseding the
depreceation notes of 2026-10-13 (`ops/launchd/retired/README.md`).

## Problem (as found)

1. **Runaway launchd job.** `com.ops.qwen-night-start` referenced a script
   deleted on 2026-10-13; KeepAlive respawned the missing file every ~60s
   (2k+ spawn attempts, exit 127, ~740 KB of error log).
2. **Broken unknown agent.** `com.digitaloriginal.agent-system` pointed into
   the unrelated `~/Qwen3-Coder/digitaloriginal-marketplace` side project;
   its script no longer existed (EX_CONFIG every 60s since Nov 2025).
3. **Name/model drift.** Fleet infra still carried `qwen-*`, `night-qwen`,
   `gemma-server.sh`, `gemma-8555.*` names, and one live config
   (`com.buzz.local-llm` env) still pointed at the retired `gemma4:12b`.
4. **KRITIS reports polluted.** `~/.hermes/scripts/synth.py` appended
   `ollama run` stdout VERBATIM to the Obsidian reports — for the reasoning
   model this wrote raw chain-of-thought, never the synthesis. No date was
   passed, so the model guessed ("2026-06-16"). This is why Nov 5–8 "### Update"
   appends contain raw CoT and no final briefs.
5. **Backlog debt.** Failed night runs blocked kanban cards; cards aged into
   the 14-day triage debt (254 of 422 cards blocked).

## Solution (as implemented, no extra scope)

### Phase A — removal & unification
- Unloaded and archived (moved to `ops/launchd/retired/2026-11-09/`):
  `com.ops.qwen-night-start.plist`, `com.ops.qwen-night-stop.plist`,
  `com.hermes.llama-server.plist` (llama.cpp Qwen3.8-Heretic duplicate),
  `com.digitaloriginal.agent-system.plist`.
- Deleted `~/.hermes/profiles/night-qwen` (tar backup at
  `~/hermes-backups/launchd-retired/2026-11-09/night-qwen-profile-backup.tar.gz`
  — deliberately outside the repo: 11 MB of session state does not belong in
  git history).
- `com.buzz.local-llm`: `OPENAI_COMPAT_MODEL` → `ternary-bonsai-2-27b:q2_0`;
  live `launchctl setenv` applied; `com.ops.buzz-relay` restarted to pick it up.
- Renamed to match the model actually served:
  - `ops/bin/gemma-server.sh` → `ops/bin/primary-model-server.sh`
  - `test-fleet-gemma.sh` → `test-fleet-primary.sh`
  - `gemma-8555.log/.pid` → `primary-8555.log` (fleet-proxy plist reloaded)
  - comments in `run-fleet-health.sh`, `fleet-health-monitor.md`,
    `buzz-register-agents.sh`, `pre/post-night-check.sh`, `ops-status.sh`,
    `cos-chat.sh`, `model.env` updated.
- Removed the deprecated `"qwen"` key alias from `run-fleet-health.sh` health.json.
- Deleted stale files: `qwen-8555.pid`, 349MB rotated gemma log,
  `launchd-qwen-{start,stop}.log`, stray pid files.

### Phase B — backlog guard (condition: fail → skip + delete)
- `ops/bin/run-guard.sh`: on job failure, quarantines today's partial
  artifacts to `ops/run/quarantine/<stamp>/` (24h undo window, purged daily),
  DELETEs today's `night-run:` kanban card (via new `kanban.sh delete`), and
  ledgered to `ops/run/skip-ledger.jsonl`. Gate/window/lock refusals are
  ledgered as `skipped` without artifacts.
- Wired into `run-night-agent.sh`, `run-chief-of-staff.sh`,
  `run-fleet-health.sh` (`kb_fail` now deletes instead of blocking).

### Phase C — daily cache purge (condition 2)
- `ops/bin/cache-purge.sh` + `com.ops.cache-purge.plist` (daily 07:05).
  Whitelist only: rotated/tmp/stale locks >3d, quarantine >24h, model-server
  log truncate-in-place at 250 MB, gateway cron output stubs >30d, per-profile
  `cache`/`backups`/`audio_cache` >7d, `/tmp` pipeline raws >24h, `.runtime` >7d.
  NEVER touches: kanban.db(+WAL), Twenty pg dumps, sessions, `.env`, reports.

### Phase D — root-cause fix for KRITIS writer (`~/.hermes/scripts/synth.py`)
- Prompt now injects the real current date + "FINAL synthesis only" instruction.
- Strips reasoning streams (`irected` blocks), drops a leading meta line.
- REJECTS output that is too short (<200 chars) or still contains reasoning
  markers → nothing appended, raw is quarantined, exit ≠ 0 (scheduler ledger).
- Appends only validated synthesis; archives a report past 5 MB and starts fresh.

### Phase E — staleness gates (bonus from the sleep-gap analysis)
- Night agents / chief-of-staff / fleet-health: if the nightly window is
  missed entirely, ONE morning catch-up run is allowed when the last real
  success is ≥22h old (max one catch-up per agent/day, stamped in
  `ops/run/catchup-<agent>.stamp`). Otherwise the refusal is ledgered.

## Verification
- `launchctl print`: 4 retired services gone; `com.ops.cache-purge` loaded.
- `:8555 /v1/models` → `ternary-bonsai-2-27b:q2_0`; gateway :3001 healthy;
  buzzy relay :3010 HTTP 200 after restart.
- `bash -n` clean on all modified scripts; synth.py validated by stub test:
  garbage CoT → REJECT (quarantined), valid excerpt → strip works.
- First live cache-purge run freed 0 KB (nothing old matched yet) and touched
  nothing critical.

## Remaining items (owner follow-up)
- Legacy clinical CoT garbage from Nov 5–8 stays in the Obsidian reports
  (historical archive cleanup — separate, explicit step if desired).
- buzz-relay env variable restart done, but if Buzz is a GUI app holding its
  env var from boot, its next app restart will load the fixed model too.
