# Hermes Workspace — Operations Report

**Window:** 2026-11-09 → 2026-11-11 (last 72 h, data as of 11 Nov ~10:25 CET)
**Author:** OpenCode agent
**Sources:** `~/.hermes/cron` (jobs + executions), `~/.hermes/kanban.db`, `http://localhost:3001/api/profiles/list`, `~/Documents/Obsidian Vault`, launchd logs in `ops/run/`

---

## 1. Executive summary

| System | Verdict | Key number |
|---|---|---|
| **Cron (Hermes)** | 🔴 Degraded | 17 of 31 runs failed (55%) |
| **Cron (launchd fleet)** | 🟠 Gated / blocked | 4 intel agents skipped 2 nights |
| **Kanban** | 🟠 Frozen backlog | 265 of 424 cards blocked (62%) |
| **Profiles** | 🟠 Unified but fragile | 16 profiles, all on one model |
| **Obsidian** | 🟠 Stale + corrupted | No new intel since 8 Nov; 115k control chars |

**One-line diagnosis:** the fleet was unified onto a single reasoning model (`ternary-bonsai-2-27b:q2_0`, one decode lane). The synthesis script rejects that model's reasoning output and times out on it. Those failures make 4–5 cron jobs "acute broken", which closes the cron gate, which skips the nightly intel agents, which stops writing to Obsidian, while the Kanban board slowly parks old cards. Everything downstream is a cascade of one model/script mismatch.

---

## 2. Cron jobs — last 72 hours

### 2.1 Hermes cron (12 configured jobs)

| Job | Cadence | Runs | ✅ / ❌ | Result | Root cause |
|---|---|---:|---|---|---|
| KRITIS Sync – East | every 12 h | 4 | 0 / 4 | 🔴 | `synth.py`: "reasoning still present after strip" |
| KRITIS Sync – West/Central | every 12 h | 4 | 0 / 4 | 🔴 | same reasoning guard |
| AI-Protect Distiller (Step 2) | every 12 h | 4 | 0 / 4 | 🔴 | script timeout after 3600 s |
| KRITIS South Distiller (Step 2) | every 12 h | 4 | 0 / 4 | 🔴 | script timeout after 3600 s |
| KRITIS Master Audit | weekly | 1 | 0 / 1 | 🔴 | `ollama` command error, exit 1 |
| Shadow AI Update | daily | 2 | 2 / 0 | 🟢 | — |
| Lusha–Twenty Inbox Sync | daily | 2 | 2 / 0 | 🟢 | — |
| AI-Protect Vacuum (Step 1) | every 12 h | 4 | 4 / 0 | 🟢 | — |
| KRITIS South Vacuum (Step 1) | every 12 h | 4 | 4 / 0 | 🟢 | — |
| Topic news digest | daily 21:00 | 2 | 2 / 0 | 🟢 | — |
| Shadow AI Vacuum / Distiller | weekly | 0 | — | ⚪ | Next run 15 Nov |

**Totals:** 31 executions → **14 completed (45%)**, **17 failed (55%)**.
**Per day:** Nov 9 → 7 ✅ / 6 ❌ · Nov 10 → 7 ✅ / 7 ❌ · Nov 11 (partial) → 0 ✅ / 4 ❌.

**Stale artifact ages at the last cron-health check (SLA = 26 h):**
- AI-Protect Distiller **70.2 h**
- KRITIS South **69.6 h**
- KRITIS East **59.2 h**
- KRITIS West **59.0 h**

### 2.2 Failure classes

1. **Reasoning-model vs. output guard (East/West).** `synth.py` strips `<think>` blocks and then rejects text containing planning language ("We need…", "Let's…"). The unified model emits that style, so the run is quarantined every time. 41 quarantine files exist, newest 11 Nov 03:39.
2. **Single-lane decode timeouts (AI-Protect, KRITIS South).** `synth.py` runs `ollama run` with a 3300 s internal timeout inside a 3600 s job wrapper. The 27B model on one lane needs longer (or stalls), so both distillers die at exactly 3600 s.
3. **Upstream command error (KRITIS Master).** The pipeline exits 1 from the `ollama` call before synthesis.

### 2.3 launchd fleet

| Job | Schedule | Last exit | Status in window |
|---|---|---|---|
| pre-night-check | 01:00 daily | 0 | 2 PASS / 1 FAIL; passes needed the fallback probe |
| post-night-check | 06:45 daily | 0 | 1 FAIL (gateway + dashboard down), then PASS |
| competitor-scout | 01:30 | **4** | gate closed → skipped |
| customer-watcher | 02:15 | **4** | gate closed → skipped |
| product-intel | 02:45 | **4** | gate closed → skipped |
| partner-radar | 03:00 | **4** | gate closed → skipped |
| chief-of-staff | 05:15 | **10** | `rc=130` / `rc=2`; missing `ops/run/chief-of-staff.prompt` |
| fleet-health-monitor | 06:15 | 0 | 🟢 ran and posted digest all 3 days |
| cron-health | every 30 min | **1** | persistent stale-artifact FAIL |
| kanban-triage | 06:50 | 0 | parks ~5 cards/day |
| kanban-reconcile | 06:40 | 0 | "no stale running cards" |
| buzz-kanban-sync | every 15 min | 0 | 🟢 syncing 420 lanes |
| day-catchup | 12:10 | 0 / **3** | 9 Nov failed (empty target list); 10 Nov "PASS" but all 4 agents gate-closed |

**Effect:** the last successful intel digests are:
- competitor-scout → **9 Nov**
- customer-watcher, partner-radar, product-intel → **5 Nov**
- chief-of-staff → **7 Nov** (empty file)
- fleet-health → **11 Nov** (only healthy lane)

### 2.4 Services

All core endpoints respond: workspace `:3001` (200), dashboard `:9119` (200), Twenty `:3000` (200), Buzz relay `:3010` (200), primary model `:8555` and Ollama `:11434`/`:21434` (200/404 root = alive; `:21434` was retired later the same day, see §10), gateway `:8642` (404 root = alive). The Nov 9 post-night FAIL was a transient gateway/dashboard outage that recovered.

---

## 3. Kanban board

**424 cards total**

| Status | Count | Share |
|---|---:|---:|
| blocked | 265 | 62.5% |
| done | 115 | 27.1% |
| ready | 39 | 9.2% |
| queued | 5 | 1.2% |

### What the board actually is
- **258 blocked + 115 done are auto-generated `night-run:` cards.** Only 7 are human setup cards (all from 26 Aug, all blocked).
- **`fleet-health-monitor` is the only agent that closes its cards:** 70 of 70 done. Every other agent's cards end up blocked or deleted.
- **Blocked cards were created 26 Aug → 3 Nov.** Triage still parks old ones (16 `blocked` events in the last 72 h), so the pile is draining but grows by ~5/day until `ready` clears.
- **`ready` is stale:** 39 cards spanning 29 Oct → 7 Nov. **`queued` is current:** 5 cards, 6–11 Nov.
- **Failed runs now delete their card** (`kb_fail` → `kanban.sh delete`). That is why no new blocked cards appear after 3 Nov — but it also means the board hides failures instead of recording them.

### Recommendation
The board is behaving as a **run ledger**, not a work board. Either embrace that (separate "agent runs" view, auto-close no-op/gated runs) or archive the 265 blocked legacy cards and reset `ready` to genuine human work.

---

## 4. Profiles (`http://localhost:3001/profiles`)

**16 profiles, active = `default`** (`~/.hermes/active_profile` is empty — minor inconsistency).

| Profile | Model | Skills | Sessions | Last activity | State |
|---|---|---:|---:|---|---|
| default | ternary-bonsai-2-27b:q2_0 | 306 | 40 | 11 Nov 09:25 | 🟢 active |
| fleet-health-monitor | same | 62 | 58 | 11 Nov 05:15 | 🟢 |
| chief-of-staff | same | 62 | 64 | 11 Nov 04:15 | 🟠 failing |
| competitor-scout | same | 87 | 251 | 9 Nov 12:40 | 🟠 gated |
| partner-radar | same | 87 | 230 | 9 Nov 12:18 | 🟠 gated |
| customer-watcher | same | 87 | 233 | 9 Nov 11:33 | 🟠 gated |
| product-intel | same | 62 | 221 | 9 Nov 11:03 | 🟠 gated |
| watchdog | same | 86 | 0 | 9 Nov 11:03 | ⚪ unused |
| scribe / sage / ops | same | 98 | 0 | 9 Nov 11:03 | ⚪ unused |
| orchestrator / doc-agent / crm-sync | same | 86 | 0 | 9 Nov 11:03 | ⚪ unused |
| builder | same | 98 | 0 | 8 Nov 16:30 | ⚪ unused |
| night-qwen | — | 0 | 0 | 11 Nov 10:25 | 🔴 empty shell |

### Observations
1. **Total model monoculture.** All 16 profiles point at the same local `ternary-bonsai-2-27b:q2_0`. There is no alternative model to route around a failure — this is the structural cause of the cron cascade.
2. **9 of 16 profiles have never run a session** (0 sessions), including `night-qwen`, which has no config, env, skills, or sessions — likely a leftover/half-created profile.
3. **Skill drift:** 306 (default) vs. 62–98 for the rest. Fleet agents have inconsistent capabilities.
4. **Profiles were bulk-cloned / touched 8–9 Nov**, then only the active fleet updated. This matches the "model unification" change referenced in `docs/ops/2026-11-09-model-unification-backlog-guard-cache-purge.md`.

---

## 5. Obsidian vault

**Location:** `~/Documents/Obsidian Vault` · **67 Markdown files · 12 MB total**

### Size concentration

| Note | Size | Lines | `### Update` blocks |
|---|---:|---:|---:|
| AI-Protect Intelligence.md | 4.30 MB | 82,680 | 712 |
| KRITIS South Report.md | 3.85 MB | 72,474 | 667 |
| KRITIS East Report.md | 760 KB | 23,401 | 8 |
| KRITIS West Report.md | 430 KB | 11,887 | 9 |
| KRITIS Master Audit.md | 332 KB | 6,412 | 5 |
| Shadow AI Report.md | 305 KB | 5,306 | 28 |

**83% of the vault is six append-only cron output files.** They are the write target of `synth.py`; updates stopped on **8 Nov** because the distillers stopped succeeding.

### Content health
- **115,000+ ANSI/control characters** embedded in notes:
  - KRITIS South: **56,830** ESC sequences
  - AI-Protect Intelligence: **58,126**
  - Shadow AI Report: **1,184**

  These are terminal erase artifacts (`\x1b[10D\x1b[K`) from model stdout — they corrupt headings and search.
- **Duplicate H1 headings:** 114 in AI-Protect, 36 in West, 28 in South, 25 in East, 17 in Master — every appended block repeats its own document title.
- **The 5 MB archive guard never fired** because AI-Protect is 4.3 MB; files are racing toward the cap without rotation.

### Staleness by section
- `Intelligence/Morning-Brief/` — last **15 Sep** (6 weeks)
- `Intelligence/Product-Intel/` — last **17 Sep**
- `KRITIS_Logs/` and `logs/` — **May–Jun 2026** (5–6 months)
- `Shadow AI Research.md` — **10 Nov** (manual update, still current)
- `Weekly Strategy Note.md` / `Strategy_AI_Protect_Growth.md` — **Jun / Jul**

### Data quality in `KRITIS/`
- `Master_Registry.csv`: **93 entities**, no duplicate names. Health 33, Energy 26, Electricity 12, Water 8, Transport 6. Regions: Upper Austria 26, Styria 21, Tyrol 16, Salzburg 12, Carinthia 11.
- `Regional_Sync_WestCentral.csv` is **corrupted**: it contains literal `\n` escapes and `1|`, `2|` line-number prefixes — the CSV is effectively one concatenated cell. It cannot be parsed as CSV.
- Artifacts like `"uma Tyrol"` / `"uma Salzburg"` appear in region fields (model insertion noise).

### Plugin state
No community plugins. Core plugins only. Last opened files include the KRITIS CSVs and old logs — the vault is being used as a file dump, not a linked knowledge base.

---

## 6. How the failures connect

```
model unification (ternary-bonsai, 1 lane)
        │
        ├── synth.py rejects reasoning text ──► KRITIS East/West fail 100%
        ├── synth.py 3600s timeout ──────────► AI-Protect/South fail 100%
        └── ollama error ────────────────────► KRITIS Master fails
                        │
                        ▼
        artifacts older than 26h ──► cron-health exit 1
                        │
                        ▼
        cron gate closed (acute failures) ──► competitor-scout, customer-watcher,
                                              partner-radar, product-intel skip (exit 4)
                        │
                        ├──► no new digests after 5–9 Nov
                        ├──► Obsidian stops receiving updates (last 8 Nov)
                        └──► day-catchup runs but does zero work

chief-of-staff fails independently:
  missing ops/run/chief-of-staff.prompt + gateway rc=130/2
```

---

## 7. Prioritized recommendations

### P0 — break the cascade (this week)
1. **Fix the synth/model mismatch.** Either point `synth.py` at a non-reasoning synthesis model, or relax the `RE_PLAN` guard and set an explicit "final answer only" system prompt. This alone clears 3 of 5 failing jobs.
2. **Raise / split the distiller timeout** (or run AI-Protect and KRITIS South sequentially). They currently fight for the same single decode slot. ~~Use the second lane `:21434`~~ — that lane was retired in §10; if concurrency is genuinely needed, raise `OLLAMA_NUM_PARALLEL` on `:11434` instead.
3. **Decouple the gate.** KRITIS distiller failures should not block unrelated intel agents. Scope the gate per lane, or run intel agents with `FORCE=1` while the distillers are repaired.
4. **Restore `ops/run/chief-of-staff.prompt`** and fix the `rc=130` gateway backoff path.
5. **Repair `Regional_Sync_WestCentral.csv`** and strip ANSI escapes from the three affected notes.

### P1 — hygiene
6. **Obsidian:** rotate the six monoliths now (monthly archive), lower the cap to ~1 MB, dedupe H1s, and add a control-char filter at write time.
7. **Kanban:** archive the 265 legacy blocked cards; make triage delete-or-archive instead of accumulating sticky blocks; add a "gated/no-op" terminal state so failed runs leave a trace instead of deleting their card.
8. **Profiles:** delete or populate `night-qwen`; prune the 8 zero-session profiles; align skill counts; document profile → job ownership.
9. **Scheduling:** stagger the 12 h jobs (they currently launch in pairs at 22:41, 03:49, etc.) to avoid head-of-line blocking on the single lane.

### P2 — observability
10. **Stop the permanent `cron-health` exit 1.** It has been failing continuously; that trains everyone to ignore it. Emit a structured health file and alert only on state transitions.
11. **Surface job health on the dashboard/profiles page** — the profiles UI shows models and sessions but not the 55% cron failure rate.
12. **Add a cloud/alternate provider fallback** so a single local model cannot take down the whole fleet.

---

## 8. Bottom line

The workspace's plumbing (services, backup, sync, health monitor) is healthy. The **intelligence pipeline is not**: one model choice broke synthesis, the fail-closed gate correctly stopped spend but also stopped all four intel agents for two nights, and the output sink (Obsidian) has been stale since 8 Nov while accumulating 115k control characters. Fixing the `synth.py` ↔ reasoning-model contract and decoupling the gate would restore ~80% of the failed work immediately.

---

## 9. Reasoning / thinking investigation — `ternary-bonsai-2-27b:q2_0`

**Verdict: yes. Thinking can be disabled, and it is the single highest-leverage performance fix.**

Model facts (`ollama show`):
- Architecture `qwen35`, 26.9B params, Q2_0, 262k native context (served at 65536).
- Capabilities: `completion`, `tools`, `thinking`.
- GGUF chat template supports `enable_thinking` (bool) and `reasoning_effort` = `xhigh` (default) | `medium` | `low`.
- Runtime: Ollama **0.40.16** (`:11434`) / **0.40.14** (`:21434` — retired 2026-11-11, see §10), Apple M2 Max, 64 GB RAM.

### Working controls

| Surface | Control | Works? |
|---|---|---|
| `ollama run` CLI | `--think=false` | ✅ removes reasoning phase |
| Ollama native API | `"think": false` in `/api/generate` or `/api/chat` | ✅ |
| OpenAI-compatible `:8555/v1` (used by Hermes) | `"reasoning_effort": "none"` | ✅ |
| OpenAI-compatible `:8555/v1` | `"think": false` | ❌ ignored |
| Hermes config / CLI | `agent.reasoning_effort: none` (or `false`), `--reasoning none` | ✅ (maps to the above) |
| `--hidethinking` | hides thinking from display only | ❌ no speed gain |

### Measured results

**Short prompt** (`/api/generate`, 180-token cap):

| Setting | Wall | Eval tokens | Output |
|---|---:|---:|---|
| `think=false` | **5.0–5.7 s** | 102–103 | clean final answer |
| `think=low` | 9.5 s | 180 (cap) | reasoning text leaked, answer cut |
| default (`xhigh`) | 9.7 s | 180 (cap) | reasoning text leaked, answer cut |

**Representative synthesis** (4.1k-char KRITIS raw file, 450-token cap):

| Setting | Wall | Eval tokens | Output |
|---|---:|---:|---|
| `think=false` | **15.3 s** (warm) | 283 | clean 6-bullet report |
| default (`xhigh`) | **36.7 s** | 450 (cap) | starts `"Wir müssen die Anfrage des Nutzers beantworten…"` — pure reasoning, no report |

That is **~2.4× faster**, **~37% fewer tokens**, and — critically — it reproduces and eliminates the exact production failure in `synth.py`.

**OpenAI-compatible `:8555`** (160-token cap):

| Request | Wall | Completion tokens | Output |
|---|---:|---:|---|
| `reasoning_effort: "none"` | **2.3 s** | 40 | clean 3 bullets, `finish=stop` |
| `reasoning_effort: "low"` | 8.2 s | 160 | empty content, `finish=length` |
| `"think": false` | 8.4 s | 160 | empty (ignored) |
| default | 7.7 s | 160 | truncated reasoning, `finish=length` |

### Important caveats

1. **`low` is not "off".** It still emits a reasoning phase; on tight token budgets it consumes the whole answer. Use `none` / `--think=false` for batch work.
2. **Quality trade-off.** Disabling thinking is safe for summarization, extraction, and digest formatting. Keep `medium` for interactive chat and genuinely multi-step analysis.
3. **ANSI pollution is independent of thinking.** `ollama run` emits spinner/erase sequences even when piped: a one-word reply produced **32 ESC bytes**. This is the source of the 115k control characters in Obsidian. `--nowordwrap` does not remove them; `synth.py` must strip `\x1b\[[0-9;?]*[A-Za-z]` before validation and before appending.

### Exact patches (recommended, not yet applied)

**`~/.hermes/scripts/synth.py`** — disable thinking and sanitize output:

```python
p = subprocess.run(
    ["ollama", "run", model, "--think=false"],
    input=stdin_text, capture_output=True, text=True, timeout=3300,
)
...
ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
out = ANSI_RE.sub("", raw_out)
```

**Fleet profiles** (`competitor-scout`, `customer-watcher`, `partner-radar`, `product-intel`, `chief-of-staff`, `fleet-health-monitor`) — add to each `config.yaml`:

```yaml
agent:
  reasoning_effort: none
```

or pass it per invocation in `ops/bin/run-night-agent.sh` / `run-chief-of-staff.sh`:

```bash
"$HERMES_BIN" --profile "$AGENT" --reasoning none chat --query-file "$PROMPT_FILE" -Q -t web,file
```

**Interactive default profile** — leave `agent.reasoning_effort: medium` as-is; add a per-model override only if a specific profile should stay fast.

Expected impact: the two 3600 s timeout jobs drop well under their budget, the East/West "reasoning still present" quarantine disappears, and summary quality stays acceptable because the task is synthesis, not open-ended reasoning.

---

## 10. Applied 2026-11-11 — single-instance / single-slot consolidation

Option A from §7 was executed the same day. The reasoning fix in §9 is **not** applied yet.

### 10.1 What changed

| Item | Before | After |
|---|---|---|
| Ollama instances | `:11434` + `:21434` (`com.ops.ollama-2`, KeepAlive) | `:11434` only; `com.ops.ollama-2` booted out, disabled, `RunAtLoad/KeepAlive=false` |
| `OLLAMA_NUM_PARALLEL` | 3 | **1** |
| `OLLAMA_CONTEXT_LENGTH` | 65536 | 65536 (unchanged — Hermes needs 64K) |
| `fleet_proxy.py` lanes | 2 (`:11434`, `:21434`) | 1 (`:11434`) |
| mmproj (`Ternary-Bonsai-2-27B-mmproj-BF16.gguf`) | 0.93 GB in HF cache, unused | deleted (blob + both symlinks) |

Files: `ops/bin/ollama-env-apply.sh`, `ops/launchd/com.ops.ollama-env.plist` (+ installed copy), `ops/launchd/com.ops.ollama-2.plist` (+ installed copy), `ops/bin/fleet_proxy.py`, `docs/ops/model-policy.md`.

### 10.2 The actual blocker (and the fix)

`bash ops/bin/ollama-env-apply.sh 1` returned `rc=1` three times even though `launchctl getenv OLLAMA_NUM_PARALLEL` read `1`. Root cause:

- `open -a` passes the **calling shell's** environment to the app.
- Ollama is an Electron app launched as a runningboard job; `launchctl print gui/501/application.com.electron.ollama…` showed `inherited environment = OLLAMA_NUM_PARALLEL => 1` but the job's own `environment` block still had `OLLAMA_NUM_PARALLEL => 3` — i.e. it snapshotted the shell that launched it, and that shell exported 3.
- The job's own `environment` wins over the inherited one, so every restart re-created a server with 3.

Fix: `ollama-env-apply.sh` now exports `OLLAMA_NUM_PARALLEL="$VAL"` and `OLLAMA_CONTEXT_LENGTH="$CTX"` before any `open -ga Ollama`. The `com.ops.ollama-env` agent was then booted out and re-bootstrapped so its stored argument became `1` (it had kept `3` from before the plist edit).

### 10.3 Verified result

```
$ ps eww -p <serve>  → OLLAMA_NUM_PARALLEL=1  OLLAMA_CONTEXT_LENGTH=65536
$ ps eww -p <electron main> → same

~/.ollama/logs/server.log (runner cmdline): -c 65536 -np 1
  llama_context: n_ctx      = 65536
  llama_context: n_ctx_seq  = 65536
  llama_kv_cache: MTL0 KV buffer size = 4096.00 MiB
  sched_reserve:  MTL0 compute buffer =  889.77 MiB
  srv load_model: n_slots = 1, n_ctx_slot = 65536

$ curl :8555/health
{"status":"ok","lanes":[{"name":"upstream-app","url":"127.0.0.1:11434","inflight":0,"down":false}]}

$ ollama ps
ternary-bonsai-2-27b:q2_0   11.44 GiB   (100% VRAM), ctx 65536
```

| | Before | After |
|---|---:|---:|
| `:11434` resident | 21.66 GiB | **11.44 GiB** |
| `:21434` resident | ~11.8 GiB | — (retired) |
| Total | ~33.5 GB | **~11.4 GB** |
| KV cache | 12,288 MiB (3 × 64K) | **4,096 MiB** (1 × 64K) |

Swap was `used = 5123.94M` before the restart and `used = 4963.94M` shortly after; the freed 22 GB of pressure does not return swap that other processes already own, but it stops the inference footprint from driving further pageouts.

### 10.4 Notes / rollback

- **Model unchanged:** blob `sha256-4f99aed…` is still 7,626,008,928 bytes — the Prism `Q2_0` GGUF. Nothing about this change touches the weights.
- **64K preserved:** `n_ctx_seq = 65536` per request, which is the Hermes requirement. The 262,144 figure is only `n_ctx_train`.
- **mmproj is safe to re-fetch:** `hf download prism-ml/Ternary-Bonsai-2-27B-gguf --include "Ternary-Bonsai-2-27B-mmproj-BF16.gguf"` restores it if vision is ever needed.
- **Rollback:** `launchctl enable gui/501/com.ops.ollama-2 && launchctl bootstrap gui/501 ~/Library/LaunchAgents/com.ops.ollama-2.plist`, restore the second lane dict in `fleet_proxy.py`, and run `bash ops/bin/ollama-env-apply.sh 3`.
- **When to revisit:** if the 01:30–06:15 fleet visibly queues (second request waiting > a few minutes behind the first), raise `OLLAMA_NUM_PARALLEL` to 2 on the same instance (≈17.7 GB) rather than re-enabling a second serve. Check: `ollama ps` after the first request shows the new size.

### 10.5 Documentation updated

| Doc | What it now says |
|---|---|
| [`ollama-serving-runbook.md`](ollama-serving-runbook.md) | **new** — layout, model identity checks, memory/KV tables, env precedence trap, verification checklist, capacity changes, rollback, troubleshooting, timeline |
| [`model-policy.md`](model-policy.md) | 2026-11-11 note: one instance, one 64K slot, ~11.4 GiB; links the runbook |
| [`system-operations-manual.md`](system-operations-manual.md) | v1.5 — serving line in the header, §9 operator summary (shape, why it changed, the 8.6 GB question, the env trap, when to add capacity); `gemma-server.sh`/`test-fleet-gemma.sh` references updated to `primary-model-server.sh`/`test-fleet-primary.sh` |
| [`port-registry.md`](port-registry.md) | `:11434` row carries the slot/context/resident numbers, `:21434` added as RETIRED, `:8555` marked single-lane |
| [`remediation-2026-11-04-cron-integrity.md`](remediation-2026-11-04-cron-integrity.md) | new §10 "R8 — R7 superseded" (why the 0.40.14 finding expired, what the env agent actually tripped on, capacity policy) |
| [`fixing chron jobs and kanban localy.md`](fixing%20chron%20jobs%20and%20kanban%20localy.md) | new §8 addendum — lane 2 retired, do not rebuild it, env lesson extended, pointer to the runbook |
| [`test-log.md`](test-log.md) | row `2026-11-11 R8` with the verification evidence |
| `CHANGELOG.md` | Unreleased → Changed bullet with the same measurements |
