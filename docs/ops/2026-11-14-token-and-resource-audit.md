# Token & Resource Audit — 2026-11-14

Scope: every scheduled cron job, every kanban role, and one measured DEEP
product-intel run, with a cost-reduction concept for approval.

Baseline assumption: `gemma4:12b` stays resident (it is the model used by the
pi agent). The fleet gets whatever is left. Nothing below proposes removing it.

---

## 0. TL;DR

| Finding | Number |
|---|---|
| One product-intel DEEP run, 23 min | **13 API calls, 290K tokens of context traversed, 246,867 chars of tool output, 1,676 tokens of output** |
| That run's final context | 46.7K tokens, of which **81 % is raw tool output** |
| Content that was identical to the previous run | **~16K tokens (29 %)** — taxonomy, own-product baseline, 5 competitor profiles, comparison matrix, 4 old reports |
| Raw web text pulled into context | **97,264 chars ≈ 24K tokens (51 %)** from 4 searches + 2 extracts |
| Fixed overhead per call | 3,664 tokens (system prompt + tool schemas), re-sent 13× |
| Fleet spend, last 7 days (billed input) | **4.63 M tokens / 632 calls / 390K output** |
| Of that, avoidable by design | **~95 %** |
| Cron jobs that need a model at all | **5 of 12** (7 are pure scripts) |
| Cron jobs currently wrapped in an agent | **3** — all three failed overnight with `waiting for model response (1012 s)` |

The model is not doing research. It is re-reading its own notes, re-downloading
pages it already has, and re-sending both to itself once per turn.

---

## 1. Residency budget

Live allocation on the single Ollama instance:

| Model | Size | Context | Keep-alive | Owner |
|---|---|---|---|---|
| `gemma4:12b` | 1.9 GB | 65,536 | Forever | pi agent / Lusha cron snapshot |
| `ternary-bonsai-2-27b:q2_0` | 12 GB | 65,536 | 4 min (per request) | fleet, all 6 profiles |

- Total 13.9 GB of 51.8 GB GPU — fits, **but** two 65K contexts mean two
  KV allocations and Ollama will evict one when a third request arrives.
- Observed during the audit: while gemma4 held `Forever`, ternary showed
  `Stopping...` and then had to reload (~100 s cold).
- `OLLAMA_NUM_PARALLEL=1` serialises requests per model, not across models —
  so pi traffic and a night job can run at the same time and halve each other's
  throughput.

**Rule for the new design:** the fleet may hold at most **one** 65K context at a
time, never two; the model gets a per-request `keep_alive` so it is not evicted
between turns; no rehearsal or manual session runs during the 01:40–06:45 window.

---

## 2. Where the tokens go — one measured DEEP run

`FORCE=1 ops/bin/run-product-intel.sh`, 2026-11-14 12:16 → 12:45, profile
`product-intel`, session `local-079045da…`.

### 2.1 The call curve

| # | in (tok) | Δ | latency | cache hit | what was added |
|---|---|---|---|---|---|
| 1 | 5,569 | — | 25 s | 50 % | prompt (7,618 chars ≈ 1,905 tok) + 3,664 tok system/tools |
| 2 | 10,247 | +4,678 | 40 s | 56 % | 3 × `read_file`: taxonomy (5,374 ch), own-product baseline (7,661 ch), targets.json (2,509 ch) |
| 3 | 17,762 | +7,515 | 53 s | 59 % | 5 × `read_file`: competitor profiles Protecto, Straiker, Harmonic, Nightfall, TrueFoundry (24,740 ch) |
| 4 | 20,179 | +2,417 | 42 s | 88 % | `search_files` (1,572 ch) + comparison matrix (5,002 ch) |
| 5 | 20,968 | +789 | 18 s | 97 % | 3 tiny candidate notes (294+677+992 ch) |
| 6 | 22,867 | +1,899 | 28 s | 92 % | report 2026-09-17 (4,373 ch) + change log (1,746 ch) |
| 7 | 26,756 | +3,889 | 37 s | 86 % | `web_extract` of **5 target sites** → 17,096 ch |
| 8 | 33,931 | +7,175 | 76 s | 79 % | 2 × `web_search` → 5,582 + 24,224 ch |
| 9 | 41,307 | +7,376 | 90 s | 82 % | 2 more web results → 25,299 ch + 7,234 ch |
| 10 | 46,706 | +5,399 | 76 s | 88 % | report 2026-09-08 (4,239 ch) + `web_search` 17,829 ch |
| — | **compaction fires at 12:34** | | | | 17,991-char summary + old outputs replaced by stubs |
| 11 | 21,453 | −25,253 | **283 s** | **0 %** | compaction invalidated the prefix cache → full cold prefill |
| 12 | 22,479 | +1,026 | 16 s | 96 % | report 2026-09-05 (6,374 ch) |
| 13 | 26,055 | +3,576 | 38 s | 86 % | reports 2026-09-11 + 2026-09-14 (4,591 + 4,288 ch) |

### 2.2 Composition of the 246,867 chars of tool output

| Class | Chars | ≈ tokens | Share | Verdict |
|---|---|---|---|---|
| Static knowledge base (taxonomy, baseline, 5 competitor profiles, matrix) | 46,684 | 11.7K | 19 % | **identical every run** — Python should diff it, not the model |
| Own old reports re-read (`read_file` of 4–7 previous digests) | 19,492 | 4.9K | 8 % | the model is re-reading its own memory |
| Raw web: 4 searches + 2 extracts | 97,264 | 24.3K | 39 % | nav/footer/duplicate press releases; needs pre-filtering |
| Small structured files (targets, candidates, change log) | 8,417 | 2.1K | 3 % | should be injected as 10 lines of facts |
| Compaction summary | 17,991 | 4.5K | 7 % | pure overhead of the growing transcript |
| Duplicated stubs after compaction | ~1.7K | 0.4K | 1 % | transcript rewrite artefact |

**81 % of the final context is tool output. 27 % is content the model already
had on disk, unchanged, from the previous run.**

### 2.3 The four mechanisms that make it grow

1. **Re-read of unchanged state.** Every run starts by reading the knowledge
   base into context. If nothing changed, all 46.7K chars are wasted.
2. **Raw web ingestion.** `web_search` returns 5–25 KB per call; `web_extract`
   returns 17 KB for 5 pages. The useful delta (a release note, a pricing change)
   is typically 1–3 KB.
3. **Multi-turn accumulation.** Each new tool result is appended and the whole
   transcript is re-prefilled next turn. Cost is quadratic in tool calls, which
   is why turn 9 (90 s) cost 5× turn 5 (18 s).
4. **Context compaction cliff.** At ~46K the compressor rewrote the transcript,
   which killed the prefix cache and cost **283 s in one call** — 20 % of the
   whole run in a single avoidable prefill.

### 2.4 What the model actually produced

1,676 output tokens across 13 calls, and most of the calls emitted 100–170
tokens ("Now fetching all five target URLs…"). The deliverable is a ~2K-token
digest. **Input:output ratio 173:1.**

### 2.5 The same job, both paths, same day

The measurement above is the *legacy* path. Two more data points from the same
afternoon make the comparison concrete.

**Legacy path, re-run to completion (12:16 → 12:45).** The DEEP run in §2.1
finished in 29 min with 13 calls. A supervised repeat started right after the
rewrite was interrupted by the host at **rc=130 after ~45 min** (session turn
lease lost / SIGINT — the failure class from
`2026-11-12-reasoning-timeout-remediation.md`, not a model fault). Its
auto-retry was killed on purpose rather than spending another 45 minutes to
re-measure a number already known.

**One-shot path, real call (13:0x).** Same agent, same model, same machine,
after the collector emitted a one-paragraph delta:

```
PASS oneshot model=ternary-bonsai-2-27b:q2_0 in=674 ctx=8192 out=284 prompt_eval=691 17.0s
```

| | legacy DEEP | one-shot |
|---|---|---|
| wall time | 29 min (45 min on the interrupted retry) | **17 s** |
| model calls | 13 | **1** |
| input tokens | 5,569 → 46,000+ per call | **674** |
| output tokens | 1,676 | 284 |
| tool output consumed | 246,867 chars | **0** |
| tokens traversed | ~290,000 | ~1,400 |

The other three runners measured the same afternoon: competitor-scout 415 in /
179 out / 10.6 s; fleet-health 1,262 in / 201 out / 19 s; chief-of-staff 1,986
in / 1,623 out / 90.5 s. Every one is a single call, and every job that found
no change spent zero calls.

Design, failure modes and rollback: `2026-11-14-fleet-oneshot-architecture.md`.

---

## 3. Cron inventory — all 12 jobs

`agent=YES` means Hermes wraps the script output in a full agent session (system
prompt + tools + model turns). `agent=NO` means the script's stdout is delivered
as-is.

| # | Job | Schedule | Mode | What it is for | Model needed? | Today's cost | Target design |
|---|---|---|---|---|---|---|---|
| 1 | Shadow AI Update | 04:50 daily | **agent** | `shadow_ai_gatherer.py` already fetches HN + Algolia, dedupes, appends to Obsidian. The agent was only meant to summarise. | **No** for gather; 1 short call for the daily note, only if new hits | 1,012 s timeout, then `interrupted` — 0 output | Set `no_agent: true`; the script already writes the note. Add a 1-call digest only when `raw` changed (≤2 KB). |
| 2 | Lusha-Twenty Inbox Sync | 05:05 daily | **agent** | `lusha_inbox_watcher.py` — pure ETL Lusha → Twenty CRM. Pinned to `gemma4:12b`. | **Never** | 1,012 s timeout, `interrupted` — pure waste | `no_agent: true`, drop `model_snapshot`, alert only on row-count mismatch (Python). |
| 3 | KRITIS East | 00:05, 12:05 | no-agent | RSS vacuum + `synth.py kritis_east` (8.9 KB raw → 1 call) | 1 call | ~3K tok | Keep; add `if hash(raw)==last: exit 0`; pre-dedupe RSS to new items only |
| 4 | KRITIS West | 00:30, 12:30 | no-agent | same, 8.0 KB | 1 call | ~3K tok | same |
| 5 | KRITIS Master | Sun 13:40 | no-agent | consolidate 3 regional reports | 1 call | ~4K tok | feed the 3 stored summaries, not the raw |
| 6 | Shadow AI Vacuum | Sun 22:30 | no-agent | RSS vacuum only | **No** | 0 | unchanged |
| 7 | Shadow AI Distiller | Sun 22:45 | no-agent | 1 call over 257 B raw | 1 call | ~0.5K tok | unchanged (already minimal) |
| 8 | AI-Protect Vacuum | 00:55, 12:55 | no-agent | RSS vacuum only | **No** | 0 | unchanged |
| 9 | AI-Protect Distiller | 01:00, 13:00 | no-agent | 1 call over 6.0 KB raw | 1 call | ~2K tok | skip when raw hash unchanged |
| 10 | KRITIS South Vacuum | 01:15, 13:15 | no-agent | vacuum only | **No** | 0 | unchanged |
| 11 | KRITIS South Distiller | 01:18, 13:18 | no-agent | 1 call over 8.2 KB raw | 1 call | ~3K tok | skip when raw hash unchanged |
| 12 | Topic news digest | 21:00 daily | **agent** | "search the web for shadow AI news, dedupe, ≤5 bullets" — an agent with web tools, no script | 1 call after Python fetch | **3 consecutive failures**, 1,095 s each | Replace with script: RSS/API fetch → dedupe → 1 call over ≤2 KB, or `[SILENT]` |

**Cron verdict:** 7 of 12 jobs are already pure scripts and cost 0 tokens. The
three agent-mode jobs are the only cron-side defect, and all three failed
overnight for the same reason: a model turn wrapped around work that needs no
model. Total cron model spend is ~20K tokens/day — small next to the fleet, but
100 % of the cron *failures*.

---

## 4. Kanban roles

15 profiles exist; 10 have agent definitions in `ops/agents/`. Only six run on a
schedule; the rest are manual.

| Role | Aim | Model needed? | Current shape | Target |
|---|---|---|---|---|
| **fleet-health-monitor** | Turn raw fleet logs into a morning ping | Only for the last sentence | 11 calls / 75K tok per run; 899K tok last week | Python collector → JSON → rule engine for anomalies → **1 call** to phrase the 3-line brief; 0 calls if all green |
| **competitor-scout** | Detect competitor changes, sourced digest | Only for judging significance | 2.6 calls / 22K per session, 826K tok last week, 38 sessions (= retries) | Python diff of stored page snapshots → 1 call over changed paragraphs only |
| **customer-watcher** | Customer news for outreach timing | Only for judging significance | 7 calls / 78K per session; 546K last week | same: snapshot diff → 1 call; skip CRM outage gracefully (today rc=3) |
| **partner-radar** | Partner announcements | Only for judging significance | 4 calls / 36K per session; 364K last week | same |
| **product-intel** | Living KB of competitor features | Only for comparison + decisions | **13 calls / 290K tok in one run** | Python maintains the matrix; 1 call writes "changes + decisions" from a 6K-token delta |
| **chief-of-staff** | Morning brief from approvals, Buzz, inbox | Only for prioritisation prose | 11.6 calls / 73K per session; **1.83 M tok last week (40 % of fleet)** | Python harvests facts into a JSON (already half-exists) → 1 call, 6K in |
| **watchdog** | Daily health digest + alerts | **No** | read-only digest | deterministic; 0 tokens, alert only on threshold breach |
| **crm-sync** | Twenty CRM nightly pipeline | **No** | mandatory pipeline with checksums/rollback | deterministic; already has rollback logic — the agent adds nothing |
| **doc-agent** | Draft SOC2/ISO27001 docs | Yes, but on demand | manual | 1 call per requested control, no scheduled loop |
| **orchestrator** | Decompose goals into cards | Yes, but on demand | manual | unchanged; never scheduled |
| builder, sage, scribe, night-qwen, ops | project/manual work | on demand | — | unchanged |

### 4.1 Measured fleet spend, 7 days

| Profile | Input tok | Output tok | API calls | Sessions | Tokens / session |
|---|---|---|---|---|---|
| chief-of-staff | 1,834,055 | 181,872 | 289 | 25 | 73 K |
| fleet-health-monitor | 899,276 | 58,597 | 135 | 12 | 75 K |
| competitor-scout | 825,806 | 56,912 | 97 | 38 | 22 K |
| customer-watcher | 546,376 | 56,140 | 50 | 7 | 78 K |
| partner-radar | 364,402 | 31,946 | 40 | 10 | 36 K |
| product-intel | 162,731 | 4,648 | 21 | 12 | 14 K |
| **Total** | **4,632,646** | **390,115** | **632** | **104** | |

These are billed input tokens; prefix-cache reads are reported separately
(product-intel alone logged 224,710 cache-read tokens in one session). The
compute actually spent on prefill is higher than the table.

Note the session counts: chief-of-staff ran 25 sessions in 7 days, i.e. ~3.5
attempts per night, and competitor-scout 38. Retries are a spend multiplier, not
a separate problem.

---

## 5. The 80 % concept

One structural change produces almost all of the saving:

> **The model never fetches, never reads the knowledge base, and never keeps a
> multi-turn history. Python collects, diffs and stores; the model receives one
> bounded delta and writes one section.**

### 5.1 Levers and their measured effect

| Lever | Mechanism | Measured saving |
|---|---|---|
| **L1 — No tool loop** | One model call per job, no web/file tools in the agent. Tools become pre-processing. | 13 calls → 1; removes the quadratic transcript growth and the 283 s compaction cliff |
| **L2 — Delta inputs** | Python stores a snapshot per target (hash + extracted text). Pass only changed text since last run. Empty delta ⇒ **no call at all** (the "only if there is a result" rule). | removes 46.7K chars of unchanged KB (19 %) + 19.5K of re-read old reports (8 %) |
| **L3 — Pre-filtered web** | Readability extract, drop nav/footer/menus, dedupe near-identical press releases, cap 1.5 KB per changed page, titles+URLs+snippets for search hits. | 97.3K → ~12K chars (−88 %) |
| **L4 — Fresh session** | Every scheduled run starts a new session; no inherited transcript, no compaction block, no cache-invalidating rewrite. | −4.5K tokens of summary and −283 s cold prefill |
| **L5 — Deterministic write path** | Python writes the report skeleton and the KB/matrix; the model fills 3–5 named sections. Validation becomes structural, not prose-guessing. | output budget 4K → 600 tokens; removes "model wrote to stdout not file" failures |
| **L6 — Rule engine for ops jobs** | fleet-health, watchdog, crm-sync, Lusha sync: thresholds and checksums in Python. | those three roles → **0 model tokens** |
| **L7 — Prompt diet** | `ops/agents/*.md` 2.4–6.9 KB → ~1.5 KB spec + JSON output contract. Tool schemas removed with the tools. | fixed overhead 3,664 → ~800 tokens per call |
| **L8 — Residency policy** | gemma4 pinned, ternary pinned with `keep_alive`, one fleet context at a time, no manual runs inside the night window. | removes cold reloads (~100 s) and 2× throughput loss |

### 5.2 Projected spend after the concept

Assumption: 1 call per job per night at 6K input (4K facts + 1K prompt + 1K
output), 0 calls when the delta is empty; ~30 % of nights have an empty delta.

| Job | Now (7 d) | After (7 d) | Cut |
|---|---|---|---|
| chief-of-staff | 1,834,055 | 42,000 | 98 % |
| fleet-health-monitor | 899,276 | 42,000 (or 0 if green) | 95 % |
| competitor-scout | 825,806 | 42,000 | 95 % |
| customer-watcher | 546,376 | 35,000 | 94 % |
| partner-radar | 364,402 | 35,000 | 90 % |
| product-intel | 162,731 + today's 290K | 56,000 | 74–90 % |
| **Fleet total** | **4.63 M** | **~250 K** | **95 %** |
| Cron (3 agent jobs + 5 distillers) | ~140 K | ~25 K | 82 % |
| Watchdog / crm-sync / Lusha | 3 agent sessions | 0 | 100 % |

Even at 2 calls per job (a cautious floor), the fleet lands at ~500K, a **89 %**
reduction. The 80 % target is met with margin.

### 5.3 Supporting numbers

At ~193 tok/s prefill and ~15 tok/s decode, the current product-intel run burns
roughly **290K / 193 ≈ 25 minutes of GPU prefill** (reduced to ~12 min by cache
hits) to produce 1.7K tokens. The proposed run is 6K tokens: **~30 s of prefill,
~40 s of decode**, inside a 5-minute slot instead of a 45-minute one. That frees
the night window for pi and for a second daily cycle if wanted.

### 5.4 What it removes from the system

- The 6 briefing prompts and their tool budgets (turn budgets become irrelevant
  — there are no turns).
- The reaper's reason to exist for research jobs (1 call cannot run 40 min).
- The gate's per-consumer complexity (a job with no model call needs no gate).
- The compaction path entirely.
- Three cron agent jobs and one whole class of "model wrapped a script" failure.

Net: 12 cron jobs → 12 scripts (5 with one optional model call); 6 fleet roles →
6 collectors + 6 writers; 4 roles → 0 tokens.

---

## 6. Risks / what this gives up

| Risk | Mitigation |
|---|---|
| Python decides significance; a subtle change may be filtered out | keyword + entity + numeric-diff rules are conservative (any number, price, version, or entity change passes); the filtered text is still archived and greppable |
| No multi-step investigation for a genuinely novel target | keep an **on-demand** `hermes` session for deep dives; the nightly job only reports deltas |
| Model writes less prose | accepted: the briefs are read for decisions, not for style |
| Snapshot store grows | one SQLite table, hash + extracted text, pruned to 90 days |
| Fewer retries means less self-healing | Python handles transport errors itself (3 tries, backoff); a failed call is retried once, not by re-running a 13-turn agent |

---

## 7. Approval gates

The concept is four separable changes; each can be approved independently:

- **A. Cron hygiene** — set `no_agent: true` on Shadow AI Update, Lusha sync;
  replace Topic news digest with a script + one call. (removes 100 % of cron
  failures; ~0 tokens)
- **B. Snapshot store + delta collectors** — Python per target, skip when
  unchanged. (removes ~30 % of fleet input)
- **C. One-call writers** — strip tools and sessions from the 6 fleet roles,
  new prompt contract. (removes the remaining ~65 %)
- **D. Residency policy** — keep_alive pinning, one fleet context, no rehearsal
  in the window. (removes reloads and contention with pi)

Phases B and C are the ones that require rewriting `ops/agents/*.md` and adding
~600 lines of Python. A and D are small.
