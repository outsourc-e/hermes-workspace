# 2026-11-12 — Reasoning / timeout / gate remediation

Owner decision: stop the fleet from burning GPU on jobs that cannot succeed, and
make the schedule deterministic. Everything below was applied the same day.

## 1. Root causes (evidence)

| # | Cause | Evidence |
|---|---|---|
| 1 | Thinking was never disabled for the distiller path | `synth.py` used `ollama run <model>` with no `think` control. Raw inputs are only 1.5–2.3k tokens, so this was decode, not prefill: every distiller run hit the 3600 s cron kill (8/8 attempts Nov 8–11, 4/4 on Nov 11–12). |
| 2 | No output cap | `synth.py` had no `num_predict`; a degenerate decode could consume the whole hour. |
| 3 | Both distiller cron jobs ran **all 7 targets** | `AI-Protect Distiller (Step 2)` and `KRITIS South Distiller (Step 2)` were configured with `script: synth.py` and **no argument**. Two jobs × 7 targets × 2 runs/day = 28 syntheses/day where 4 are needed. |
| 4 | Timeouts killed the launcher, not the worker | `run-*.sh` did `kill -TERM $H_PID` on the `hermes` CLI. The gateway-supervised `agent.managed_worker` survived. On 2026-11-12 the chief-of-staff worker from the 05:15 run was still issuing 50–63k-token requests at 09:50 (4 h 38 m), and the fleet-health worker from 06:15 was still running (3 h 38 m). Both held the single Ollama slot. |
| 5 | Gate was global | Any distiller failure closed the gate for every consumer. competitor-scout / customer-watcher / product-intel / partner-radar were skipped `rc=4` on both nights of Nov 11–12. |
| 6 | Interval schedules drifted | `every 720m` / `every 1440m` are anchored to `created_at`. Both distillers landed on the same minute (15:50, 04:50) and serialised on the single slot. |
| 7 | chief-of-staff prompt file race | `--query-file` was read by a process after composition; retries hit `cannot read --query-file … (No such file)` (rc=2), and every rc=2 was retried blindly. |
| 8 | `model-check.sh --completion` false negative | `max_tokens: 600` with reasoning on → empty `content`; 15 false `WARN primary completion failed` lines in `pre-night.log`. |

## 2. What changed

### 2.1 Distillation (`~/.hermes/scripts/synth.py`)
- Calls Ollama's `/api/chat` directly (urllib, no new dependency).
- `think: false`, `options.num_ctx=65536`, `options.num_predict=4000`, per-target timeout **600 s** (was 3300 s inside a 3600 s cron kill).
- Fails fast on `done_reason=length` (a truncated report is not appended).
- Keeps the `RE_THINK` / `RE_PLAN` / `RE_META` guards and quarantine; logs `done_reason` + `eval_count` per target.
- If an older server rejects `think`, it retries without it at `num_predict<=1200`.

Measured: `ai_protect` distillation **97.6 s**, `done_reason=stop`, `eval_count=1404`, clean report (previously: guaranteed timeout).

### 2.2 Dedicated wrappers
- `~/.hermes/scripts/distill_ai_protect.sh` → `synth.py ai_protect`
- `~/.hermes/scripts/distill_kritis_south.sh` → `synth.py kritis_south`

Cron jobs `02ec11171558` and `87f724438caf` now point at these wrappers.

### 2.3 Reasoning off everywhere
- `--reasoning none` + `--run-budget` in `run-night-agent.sh`, `run-chief-of-staff.sh`, `run-fleet-health.sh`, `run-product-intel.sh`.
- Cron jobs Shadow AI Update, Lusha sync, Topic digest: `--reasoning-effort none`.
- Agent runs: `--run-budget` = timeout − 300 s, so the gateway worker wraps up
  before the watchdog fires. This is a **soft** deadline, not a kill: the
  gateway injects a one-time wrap-up notice at 80% and caps each *implicit*
  request timeout at `max(60 s, 50% of remaining)` (`cap_to_run_budget`), so a
  model that ignores the notice can overshoot. The watchdog (SIGTERM, then
  SIGKILL) and `worker-reaper.sh` remain the hard enforcement. Measured caveat
  (2026-11-13): a 90 s probe budget did not stop a gateway-hosted turn that
  ignored the nudge; see the defect table in §2.10.

### 2.4 Orphan-worker reaping (`ops/bin/worker-reaper.sh`)
Kills only `agent.managed_worker` processes whose `HERMES_HOME` matches the
profile, older than a minimum age. Wired into:
- every runner at start (>3600 s, cannot belong to a live run because the lock serialises),
- every runner after a failed attempt (min age 0),
- `pre-night-check.sh` step 5/7 (reap >1 h, then **fail** if any live worker remains),
- `cache-purge.sh` (daily, >2 h).

### 2.5 Gate scoping (`ops/bin/cron-gate.sh --scope …`)
- `--scope all` (default) = legacy behaviour.
- `--scope none` = only the snapshot-freshness precondition; used by
  `run-night-agent.sh` and `run-product-intel.sh`, whose real dependency is the
  model (checked by pre-flight), not the distiller pipeline.
- `--scope A,B` = only matching job names.
- Snapshot missing/stale/corrupt always closes the gate. The two consumers
  refresh it (`cron-health.sh`) immediately before asking, so the 90 min rule
  does not depend on another daemon having fired.

### 2.6 Fixed timetable

Every slot ≥ its internal timeout. Cron times (local):

| Time | Job | Budget |
|---|---|---|
| 00:05 / 12:05 | KRITIS East pipeline | 20 min |
| 00:30 / 12:30 | KRITIS West pipeline | 20 min |
| 00:55 / 12:55 | AI-Protect vacuum | 1 min |
| 01:00 / 13:00 | AI-Protect distiller | 15 min |
| 01:15 / 13:15 | KRITIS South vacuum | 1 min |
| 01:18 / 13:18 | KRITIS South distiller | 15 min |
| 04:50 | Shadow AI Update | 10 min |
| 05:05 | Lusha–Twenty sync | 5 min |
| 21:00 | Topic news digest | 40 min |
| Sun 13:40 | KRITIS master audit | 20 min |
| Sun 22:30 / 22:45 | Shadow AI weekly vacuum / distill | 15 min |

launchd times:

| Time | Job | Budget |
|---|---|---|
| 01:35 | night-power (caffeinate, 6 h) | — |
| 01:40 | pre-night-check (gate snapshot + power assertion, then 7 steps) | 2 min |
| 01:50 | competitor-scout | 40 min (timeout 35) |
| 02:35 | customer-watcher | 40 min |
| 03:20 | product-intel | 40 min |
| 04:05 | partner-radar | 40 min |
| 05:15 | chief-of-staff | 55 min (timeout 45) |
| 06:15 | fleet-health-monitor | 20 min |
| 06:45 | post-night-check | 5 min |
| 07:05 | cache-purge | 5 min |
| every 30 min | cron-health (gate snapshot; fails closed at 90 min) | 1 min |
| 14:10 | day-power (caffeinate, 170 min) | — |
| 14:15 | day-catch-up | up to 4×40 min |

`ops/tests/test-ops-schedules.sh` OS09 asserts these exact times plus repo/installed
plist parity, so the timetable cannot drift silently.

### 2.7 chief-of-staff
- Prompt composed inside the attempt loop.
- `--query-file -` with a stdin redirect: the shell opens the prompt before exec,
  so the CLI cannot hit the missing-file race.
- `--reasoning none`, `--run-budget 2400`.
- `rc=2` fails fast with the real `Error:` line instead of a blind retry.

### 2.8 Probes and telemetry
- `model-check.sh --completion`: `max_tokens` 600 → 2000, timeout 180 → 300 s,
  `reasoning_effort: none`, accepts non-empty `reasoning_content` as alive.
- `cron-health.sh`: adds `last_duration_min` per job.
- Board: 263 auto-generated `night-run:` blocked cards, 4 stale queued cards and
  30 stale `ready` night-run cards (2026-10-31 → 11-07) deleted (7 human cards
  retained). The `ready` lane mattered: the dispatcher turns each `ready` card
  into a live agent session, and those sessions compete with the runner.

### 2.9 Model stays resident

`OLLAMA_KEEP_ALIVE=-1` (was the 5 min default) via `ops/bin/ollama-env-apply.sh`,
which now also sets and verifies the variable in the live serve env.
A research agent gap between tool turns is 2–4 min, so the model unloaded in the
middle of a run; every unload costs ~100 s reload plus a full re-prefill of the
20–60K context. With sibling sessions queued behind it, prefill fell to ~7 tok/s.
The model is the 24/7 fleet model, and one 64K slot is ~12 GB resident.

### 2.10 Turn budgets in the research templates

The four research agents were written for a fast hosted model: "for each company
check homepage, /blog, /news, /pricing, /changelog, /about", "fetch each active
target URL". On one local slot that is 18–30 tool calls, and at 1–4 min per turn
(§3.1) no slot on this machine can hold it. Measured: a supervised competitor-scout
run made 30 completed tool calls and still never reached its writing turn.

Each template now carries an explicit **TURN BUDGET** block: the local numbers,
a hard tool-call cap (8 for the three night agents, 12 LIGHT / 16 DEEP for
product-intel), an allocation per company, and an instruction to write a partial
digest and mark the gaps `[UNVERIFIED — not checked this cycle]` instead of
continuing to call tools. customer-watcher additionally checks at most 6 of its
up-to-20 companies per cycle and lists the rest under "Not checked this cycle".
A partial, sourced digest in the slot is worth more than a complete one that the
watchdog kills.

### 2.11 Defects found while verifying (fixed here)

| Defect | Effect | Fix |
|---|---|---|
| `trap … EXIT ERR TERM` in the runners | The expected non-zero `wait` after a watchdog timeout fired the ERR trap, which quarantined the prompt; the retry then failed with `cannot read --query-file` (the 2026-11-11 chief-of-staff failure class). On chief-of-staff the same trap called `kb_fail` on **every** exit, including success, so a delivered brief was quarantined and its card deleted. | Dropped `ERR`; every lifecycle handler (`kb_done`, `kb_fail`, `kb_gate_skip`) sets `ALL_CLEAN=1`, so the trap fires only for genuinely unhandled exits/signals. |
| `kb_done` set `ALL_CLEAN=1` only when a card existed and closed | A successful digest was quarantined on exit whenever the board was unavailable. | Success sets the flag unconditionally; card handling is best-effort. |
| `worker-reaper.sh` used `ps -o etimes` | macOS `ps` has no `etimes`; age was always 0, so the >1 h / >2 h guards never fired (and would reap too eagerly if they did). | Parse `etime` (`[[dd-]hh:]mm:ss`) into seconds. |
| `--run-budget` could be ≤ 0 | With a short `TIMEOUT_SECS` (tests use 3–20 s) the gateway refused the session: `invalid_params field=run_budget must be a positive number`. | Clamp the budget to a positive value. |
| `run-guard.sh` / `cache-purge.sh` hardcoded `/Users/andreasnahrgang/…` | Battery runs quarantined files into the real workspace instead of the fixture. | Derive paths from the script location. |
| `mock-hermes-cos.sh` only accepted a prompt **file** | After chief-of-staff switched to `--query-file -`, the mock exited 3 and the retry path was exercised instead of the contract. | Buffer stdin when the flag value is `-`. |
| `test-scout-radar.sh` fixture lacked `cron-gate.sh`, `worker-reaper.sh`, `run-guard.sh` | Once the runner called them, the fixture silently ran a different code path. | Copy them; give SR02 a fresh success stamp so it still tests the window refusal. |
| `run-all.sh` still referenced `test-fleet-gemma.sh` (deleted) | The suite could not run after the rename. | Point at `test-fleet-primary.sh`. |
| `com.ops.cron-health.plist` existed in the repo but was never installed | It is the only writer of `last-24h-health.json`, and `cron-gate.sh` fails closed when that snapshot is >90 min old. The snapshot was 14 h stale, so every gate consumer would have exited 4 tonight — the remediation would have looked like "the gate is still broken". | Installed + bootstrapped it, ran once to refresh, and added `OS10` so the battery fails if the refresher disappears again (installed, loaded, `StartInterval ≤ 1800`). Defense in depth: `pre-night-check.sh` refreshes the snapshot at 01:40 and fails if it is still >90 min old, and the gate consumers refresh it immediately before they ask. |
| 30 stale `ready` `night-run:` cards (2026-10-31 → 11-07) survived the board cleanup | The gateway's kanban dispatcher claims `ready` cards and runs each one as its own agent session. Those sessions compete with the live runner for the single slot (three concurrent sessions observed at 16:43), so a "35 minute" run stalls. Deleting `blocked` and `queued` cards had missed this lane. | Deleted after a backup (`/tmp/kanban-before-ready-cleanup-*.db`); pre-night now only creates `queued` cards, which the dispatcher does not claim. The 7 human cards stay. |
| AC idle sleep is 1 minute | Two research runs and chief-of-staff died with `Computer slept for 952s during a model request` → `session_turn_lease_lost` → rc=130. One of five jobs produced a digest on the first unsupervised night. | `ops/bin/night-power.sh` + `com.ops.night-power` (01:35, 6 h) and `com.ops.day-power` (14:10, 170 min); `pre-night-check.sh` step `[0b/7]` asserts it. |
| The gateway kanban dispatcher claimed `night-run:` cards | It spawned a second agent session for a job the launchd runner already held (product-intel: reconciled → claimed → crashed → retried → card stuck `ready`). Two model sessions, one slot. | `kanban.dispatch_profiles: []` in `~/.hermes/config.yaml` (fail-closed: claims nothing, reconcile/notify intact); OS12 asserts it. |
| Failures were recorded as `hermes exited rc=130` | rc=130 is a SIGINT/lease-loss symptom, and it hid the sleep cause for a whole night. | `ops/bin/failure-reason.sh` classifies sleep/interrupt/disconnect/timeout; runners use it for `kb_fail`, and reject `rc=0` interruption stubs. |
| Research templates assumed a fast hosted model | `competitor-scout` fetched six pages per company, `product-intel` every profile plus every target: 18–30 tool calls at 1–4 min each. Measured 2026-11-13: 30 tool calls, no digest, watchdog kill at 35 min. | Explicit `TURN BUDGET` block in all four templates (§2.10): hard call caps, one search per company, partial-digest instruction, `customer-watcher` capped at 6 of ≤20 companies per cycle. |
| `--run-budget` treated as a hard stop | It is a soft deadline (§2.3): a cramped probe budget did not end a gateway-hosted turn that ignored the wrap-up notice. Orphan sessions can therefore outlive both the CLI and the reaper (the agent runs in a gateway thread, not always an `agent.managed_worker`). | Documented; the hard stops are the watchdog and the reaper, and the dispatcher feed (previous row) is what actually produced the extra sessions. A gateway-level "one live session per profile" gate is listed under follow-up. |

### 2.12 The host must stay awake (`ops/bin/night-power.sh`)

The first unsupervised night after the remediation (2026-11-13 01:40 → 06:45)
produced **one** real digest out of five. The cause was not the model, the gate
or the budget: **the Mac slept**.

```
agent.chat_completion_stream_monitor: Computer slept for 952s during a model request
Turn ended: reason=interrupted_during_api_call(session_turn_lease_lost)
```

AC idle sleep is **1 minute**. A research turn takes 1–4 minutes, so sleep landed
inside the request; Hermes tolerates the wall-clock gap but the session turn
lease expires and the turn aborts. The CLI then exits 130, which every wrapper
recorded as "hermes exited rc=130" — a message that reads like a model fault and
sent the diagnosis in the wrong direction. competitor-scout (twice),
partner-radar and chief-of-staff all died this way; product-intel wrote the
literal string `Operation interrupted: waiting for model response (674.4s
elapsed).` as its 68-byte "delta".

- `ops/bin/night-power.sh {start [secs]|status|stop}` holds
  `caffeinate -i -s -t <secs>`; `status` fails when nothing is held.
- `com.ops.night-power` fires at **01:35** for 6 h (through post-night-check
  06:45 and cache-purge 07:05); `com.ops.day-power` fires at **14:10** for
  170 min, covering the four possible day-catch-up slots.
- `pre-night-check.sh` step `[0b/7]` asserts the assertion and starts it if it
  is missing; it fails closed, because a night that runs on a sleeping Mac
  produces nothing.
- Both plists are pinned in `test-ops-schedules.sh` OS09.

### 2.13 The gateway dispatcher must not run fleet cards

The second half of the same night: the gateway's kanban dispatcher **also**
claimed the `night-run:` cards and spawned its own agent sessions for jobs the
launchd runners already had. Board evidence for product-intel, 2026-11-14:

```
03:32:20 reconciled {"reason": "orphaned_running"}
03:32:20 claimed    {"lock": "Mac:53206", "run_id": 1198}
03:32:21 worker_bound {"pid": 79252}
03:48:36 worker_lost {"reason": "EOFError"}
03:59:41 crashed    {"exit_kind": "nonzero_exit", "exit_code": 1}
03:59:41 claimed    {"run_id": 1199}      ← retry, second session on one slot
04:15:15 promoted                          ← card left in `ready`
```

The runner had the card in `running`; the dispatcher's orphan reconciliation
re-queued it because the host slept, then claimed it, spawned a worker, crashed,
retried, and finally left the card `ready` with a stale claim — which the
dispatcher would have claimed again on the next tick.

`~/.hermes/config.yaml` now sets `kanban.dispatch_profiles: []`, which is
fail-closed by design ("present but names no valid profile → claims nothing"):
reconcile and notifications keep working, nothing spawns. The fleet is driven by
launchd and `hermes cron`, so the dispatcher has no job it should be doing.
`test-ops-schedules.sh` OS12 asserts `hermes kanban diagnostics` reports
`none (fail-closed …)`.

The stuck card was deleted after a board backup
(`/tmp/kanban-before-sleep-fix-*.db`).

### 2.14 Failure reasons, not exit codes

`ops/bin/failure-reason.sh <rc> [log] [output]` classifies a failed run:
host sleep / lease loss, interrupted response, gateway disconnect, watchdog
timeout, or a plain exit code. All four runners use it for `kb_fail` and the
ledger, and each runner also rejects an **interruption stub** delivered with
`rc=0` (the product-intel 68-byte digest) instead of letting it reach the
validator.

## 3. Verification

- `ops/tests/test-cron-gate.sh` — 22 PASS / 0 FAIL (adds G19–G22 scoping).
- `ops/tests/test-ops-schedules.sh` — 11 PASS / 0 FAIL (adds OS09 timetable pins,
  OS10 cron-health refresher, OS11 repo/installed plist parity).
- `ops/tests/test-scout-radar.sh` — 11 PASS / 0 FAIL.
- `ops/tests/test-product-intel.sh` 17/17, `test-chief-of-staff.sh` 12/12,
  `test-buzz-kanban.sh` 20/20, `test-slack-hermes.sh` 13/13,
  `test-fleet-health.sh` 7/7, `test-fleet-primary.sh` 20 PASS / 1 SKIP.
- `tests/test-night-services.sh` — 17 PASS / 3 FAIL, all three Docker-only
  (daemon down at verification time), not code.
- Live distillation — 97.6 s (`done_reason=stop`), no reasoning leak.
- `model-check.sh --completion` — PASS in <1 s on a warm model.
- `launchctl print` confirms the six changed jobs run the new times.

### 3.1 Measured latency (why slots must stay generous)

On the single 64K slot with `ternary-bonsai-2-27b:q2_0`:

- decode ≈ **35.5 tok/s**; prefill ≈ **110–235 tok/s**.
- a cold model load costs **~100 s** before the first token (the 5-min
  `OLLAMA_KEEP_ALIVE` unloads between jobs).
- `reasoning_effort: "none"` is honored end-to-end through `fleet_proxy`:
  the trivial probe returned `completion_tokens=2` with an empty
  `reasoning_content` (vs 28 tokens with reasoning).

Consequence: a research agent that performs several web-tool turns re-prefills
a 30–60K context every turn. Budgets in §2.6 are sized for that, not for a
single-shot completion. If a run exceeds its slot repeatedly, reduce turns
(fewer tool calls in the agent template) rather than raising the timeout past
the next job's start.

Additional measurements from the 2026-11-13 supervised run:

- with the model resident (`KEEP_ALIVE=-1`, §2.9) and no competing session, one
  tool turn = ~140 s prefill for a 20.6K context + ~12 s decode (194 tokens at
  15.7 tok/s). That turn's total was 156 s.
- decode degrades with context: 35.5 tok/s at short context, 15.7 tok/s at 20K.
- a 5 min keep-alive expiry between turns turns the next turn into reload (~100 s)
  + full re-prefill, and with siblings queued the prefill fell to ~7 tok/s.

### 3.2 Field evidence: a research run now fits its slot

Supervised `FORCE=1 ops/bin/run-night-agent.sh competitor-scout`, 2026-11-13,
after the template turn budget (§2.10) and with a freshly restarted gateway:

| Metric | Value |
|---|---|
| wall clock | **10 min 0 s** (slot 01:50→02:35, timeout 2100 s) |
| model turns | 4 API calls — in 4147 → 11667 → 18718 → 20404 |
| tool calls | 1 `web_search` (multi-query), 0 retries |
| output | 60-line digest, 8.6 KB, `EXIT=0`, sections + 24 source URLs |
| decode | 14.6 tok/s on the final 2360-token turn |

Source URLs were spot-checked live (3/4 HTTP 200; the fourth is a
GlobeNewswire bot block, not a dead link). Compare: the same runner earlier the
same day made **30** tool calls, produced no digest, and was killed at 2100 s.

`FORCE=1 ops/bin/pre-night-check.sh` then passed all seven steps, including
step 5 (no live fleet workers) and step 7 (all five night cards queued).

## 4. Rollback

- Cron: `/tmp/cron-jobs-before-fix.json` (pre-change `jobs.json`).
- launchd + code: `git revert` of the remediation commit.
- Board: `/tmp/kanban-before-cleanup.db`.
- No model, context length, or `OLLAMA_NUM_PARALLEL` change is part of this work.

## 5. Acceptance

Two unsupervised nights with: the host awake for the whole window
(`night-power.sh status` held), **no** dispatcher-claimed cards (`hermes kanban
diagnostics` → `none (fail-closed …)`), 0 timeouts, 0 gate skips, ≥1 fresh digest
per research agent, a chief-of-staff brief, no `agent.managed_worker` older than
its budget at 07:00, `cron-health` 12/12 ok, GPU idle 07:10–12:00, swap ≤ 3.5 GB.

Night 1 (2026-11-13→14) is **not** counted: it produced 1/5 digests and is the
source of §2.12–2.14.

## 6. Follow-up (not done here)

- **Gateway session gate.** `hermes chat` with a local gateway runs the turn in a
  gateway thread, so killing the CLI (and even the reaper, which sees only
  `agent.managed_worker`) does not always end inference. Today's mitigation is
  structural: no stale `ready` cards, a lock per profile, and a timetable with
  one job per slot. A real guard would ask the gateway for live sessions per
  fleet profile at pre-night and fail if any exist without a lock holder; the
  interrupt RPC is websocket-only, so this needs a small client.
