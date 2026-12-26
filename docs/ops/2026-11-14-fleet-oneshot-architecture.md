# The one-shot fleet — architecture, failure modes, and how to fix it next time

**Date:** 2026-11-14
**Status:** implemented, batteries green, local commit on `refactor/full-sweep` (not pushed)
**Companion:** `docs/ops/2026-11-14-token-and-resource-audit.md` (the measurements that justify this)

This file exists for the next person — probably me, six weeks from now, at 06:40,
with a red fleet-health note. Read §1 to understand the shape, §6 to diagnose the
failure, §7 to fix it, §9 to roll back.

---

## 0. Diagnosis quick card

| Symptom | First command | Likely cause | Fix |
|---|---|---|---|
| Night job red, `collector rc=10` | `tail -30 ops/run/<agent>.log` | every fetch failed (network, parser, URL) | §6.2 |
| Night job exits 4, `gate closed` | `ops/bin/cron-health.sh` then `ops/bin/cron-gate.sh` | a cron job logged a non-zero "skip" or its artifact went stale | §6.8 |
| Night job "PASS … 0 model calls" but nothing collected for days | `ops/bin/collect.py status` | whole-collector outage *or* genuinely quiet | §6.2 |
| `FAIL oneshot hit the N-token output cap` | `wc -c ops/run/<agent>.delta.md` | delta too large or model rambling | §6.4 |
| Failed night, then the next run finds `new=0` | `sqlite3 ops/state/snapshots.db "select * from pages_pending;"` | delta pending after a failed digest (expected) | §6.9 |
| Digest cites `[n]` but has no `### Sources` | `ls ops/run/<agent>.delta.md.refs.json` | sidecar missing or numbers mismatched | §6.4 |
| Night digest and kanban card gone by afternoon | `grep card-deleted ops/run/skip-ledger.jsonl` | day catch-up treated a no-op as a crash | §6.10 |
| `FAIL oneshot fleet slot busy` (rc 13) | `cat ops/state/fleet-slot.lock/owner` | another 65K job is running | §6.5 |
| Job hangs > budget then rc 9 | `ps -ef \| grep oneshot` | wedged model call | watchdog fires; §6.6 |
| `WARN report missing explicit mention of target` | — | soft: only some targets changed | ignore |
| Everything green but the digest is generic | `cat ops/run/<agent>.delta.md` | delta is thin (no real change) | expected |
| Ollama reloading models at night | `ollama ps` | context/keep_alive mismatch | §6.7 |

Copy-paste triage:

```bash
cd ~/hermes-workspace
ops/bin/collect.py status                       # what the store remembers
tail -40 ops/run/competitor-scout.log            # last run, collector + writer
cat ops/run/competitor-scout.delta.md            # exactly what the model saw
cat ops/run/competitor-scout.prompt              # exactly what was sent
cat docs/ops/research/$(date +%F)-competitor-scout.md   # what it produced
ollama ps                                        # residency right now
hermes cron list                                 # schedule + no_agent flags
```

---

## 1. What changed, and why (the 30-second version)

The fleet used one mechanism for everything: a multi-turn `hermes chat` agent with
`web` and `file` tools. It read the knowledge base, searched the web, re-read its
own old reports, and wrote a digest. Every turn re-sent the whole transcript, so
one product-intel digest became **13 calls, 290K traversed tokens, 246,867 chars
of tool output** (§2 of the audit) to produce 1,676 output tokens.

The new shape inverts the responsibility:

```
   deterministic Python                     one model call
 ┌──────────────────────────┐          ┌────────────────────────┐
 │ collect.py               │          │ oneshot.py             │
 │  fetch / extract / diff  │  delta   │  prompt = contract     │
 │  dedupe against SQLite   │ ───────► │         + delta        │
 │  emit DELTA … header     │  (1–3K   │  no tools. no session. │
 └──────────────────────────┘   tokens)│  no compaction.        │
              │                        └───────────┬────────────┘
              │ new=0 && changed=0                 │ one section
              └──────────► 0 model calls           ▼
                                            artifact + delivery
```

Invariants (break one and the savings evaporate):

1. **The model never fetches.** No `web`/`file` toolsets in the fleet path.
2. **The model never sees raw HTML or the knowledge base.** Only the delta.
3. **No change ⇒ no call.** A baseline run is not news.
4. **One call per job per night**, with a hard input cap and a hard output cap.
5. **Every call is bounded in time** by a watchdog, not just a socket timeout.
6. **At most one fleet model call at a time** (one 65K slot), and `gemma4:12b`
   stays resident for pi.

Measured result (today, real runs, same machines, same model):

| Job | Before (7-day avg) | After (measured single call) | Calls/night |
|---|---|---|---|
| chief-of-staff | 1,834,055 in / 289 calls / week | 1,706–1,986 in, 1,375–1,623 out, 77–91 s | 1 |
| fleet-health-monitor | 899,276 in / 135 calls | 1,262 in, 201–220 out, 19–21 s | 0 (all green) or 1 |
| competitor-scout | 825,806 in / 97 calls (38 sessions) | 296–415 in, 108–179 out, 8–14 s | 1 or 0 |
| customer-watcher | 546,376 in / 50 calls | same shape as competitor-scout | 1 or 0 |
| partner-radar | 364,402 in / 40 calls | same shape | 1 or 0 |
| product-intel | 162,731 in / 21 calls | 448–674 in, 199–284 out, 12–19 s | 1 or 0 |
| topic news digest (cron) | 3 consecutive timeouts | ~380 in, ≤150 out, 7 s | 1 or 0 |
| shadow-ai / lusha (cron) | 1 agent job each, timed out | **0 calls, pure script** | 0 |
| distillers (synth.py × 5) | full price nightly | 0 calls when raw bytes unchanged | 0–5 |

**Projected: ~4.63 M billed input tokens/week → ~40 K/week (−99 %).**
The conservative number in the audit (−89 %) assumed some jobs would still need
a second turn. None do.

---

## 2. Components

### 2.1 `ops/bin/oneshot.py` — the only writer

One Ollama `/api/chat` request. No tools, no history, `think: false`.

| Flag | Default | Meaning |
|---|---|---|
| `--prompt-file` | — | the composed contract + delta |
| `--out` | — | artifact path |
| `--max-in-tokens` | 12,000 (`ONESHOT_MAX_IN`) | head+tail cap, line-aligned |
| `--max-out-tokens` | 900 (`ONESHOT_MAX_OUT`) | `num_predict` |
| `--timeout` | 420 (`ONESHOT_TIMEOUT`) | socket timeout |
| `--no-slot` / `--slot-wait` | off / 900 | fleet slot (§3) |

`num_ctx` is rounded to the actual call: `max(8192, ceil(tokens×1.15 / 1024)×1024)`,
capped at 65,536. A 400-token prompt allocates an 8K context, not 64K — that is
what keeps the KV cache small next to pi's gemma4.

Exit codes (the runners map these, so they are API):

| rc | meaning | runner reaction |
|---|---|---|
| 0 | ok | validate artifact |
| 10 | transport / HTTP | retry once, then fail |
| 11 | empty or planning-only output | retry once, then fail |
| 12 | hit the output cap (`done_reason=length`) | **fail**, never accept a truncated digest |
| 13 | fleet slot busy past the wait | retry once |

### 2.2 `ops/bin/collect.py` — deterministic collector

| Mode | What it does | First run |
|---|---|---|
| `news` | one Google News RSS query per target, dedupe by link, drop headlines that do not contain **all significant tokens** of the name | seeds store, `new=0` |
| `pages` | fetch each URL, extract readable text (stdlib `html.parser`, prefers `<main>`/`<article>`), diff paragraphs against the stored snapshot, emit **added and removed** paragraphs; a redesign (≥8 paragraphs, >60 % churn) collapses to `page redesigned` plus three examples | seeds baseline, `changed=0` |
| `dossier` | news + pages in one file with one `DELTA` line | as above |
| `status` | what the store knows | — |

Store: `ops/state/snapshots.db` (SQLite, gitignored). Override with `SNAPSHOT_DB`.

Machine-readable header, parsed by the runners:

```
DELTA targets=6 new=0 changed=1 baseline=0 unchanged=2 failed=0
```

Exit codes: `0` ok (including nothing new), `3` no usable targets,
`10` **total** outage (every target failed). Note the last one: a partial failure
is `0` with `failed=N`; an all-targets failure is a failure, never "no change".

Caps: `COLLECT_MAX_TARGETS` (25), `--days`, `--per-target`, `--per-target-chars`.

**A delta is a promise.** News rows land in `seen` with `committed=0`, page
snapshots land in `pages_pending`; the runner calls
`collect.py commit --agent <name>` only *after* the digest validates. A failed,
timed-out or killed writer therefore re-offers the same delta next run instead
of reporting "unchanged" for intelligence nobody saw. Baselines are the
exception: they carry no information, so they commit immediately (otherwise a
download that never produced a digest would re-baseline forever).

**News is numbered, not linked.** Each news line is `- [n] date | source |
title`, and the collector writes `<delta>.refs.json` with
`{n: {url, title, source}}`. The model cites `[n]`; the runner appends a
`### Sources` block. Google News URLs are ~400-char redirect blobs — eight of
them overran a 900-token output cap twice on 2026-11-15, and inlining them in
the digest turned 12 readable lines into unreadable soup.

```bash
ops/bin/collect.py commit --agent customer-watcher   # COMMIT agent=… news=N pages=N
ops/bin/collect.py status                            # what is committed
```

### 2.3 Runners

| Runner | Collect | Prompt | Cap out |
|---|---|---|---|
| `run-night-agent.sh <scout|watcher|partner>` | `dossier` (names + URL watchlist) | `ops/agents/<agent>.md` | 900 |
| `run-product-intel.sh` | `pages` over `product-intel-targets.txt` | `ops/agents/product-intel.md` | 700 LIGHT / 2,200 DEEP |
| `run-chief-of-staff.sh` | in-Python FACTS dossier (per-source char caps) | `ops/agents/chief-of-staff.md` | 1,800 |
| `run-fleet-health.sh` | L1 matrix + `health.json` + `ollama ps` | `ops/agents/fleet-health-monitor.md` | 600 |

All four: collect → parse `DELTA` → `0` new/changed means write a no-change
artifact and exit **before** any model call → else compose prompt → oneshot →
validate headings → publish. rc 12 is a hard failure. The call runs under a
`TIMEOUT_SECS` watchdog (TERM, then KILL after 15 s).

`run-product-intel.sh` reads §6 "Candidate targets" out of the report and writes
`candidates/<date>-candidates.md` deterministically, because the one-shot writer
cannot use file tools. The old agent used to write that file itself.

### 2.4 Cron jobs — all deterministic now

All 12 jobs are `no_agent` (script stdout delivered verbatim; **empty stdout
delivers nothing**; non-zero exit raises an error alert). Zero scheduled agent
sessions exist.

| Job | Script (`~/.hermes/scripts/`) | Model calls |
|---|---|---|
| Shadow AI Update | `shadow_ai_update.sh` | 0 — runs the gatherer, prints ≤5 hit lines |
| Lusha-Twenty Inbox Sync | `lusha_digest.sh` | 0 — runs the sync, prints today's non-empty log lines |
| Topic news digest | `topic_digest.sh` | 0 or 1 — `collect.py news` + one call for selection |
| KRITIS ×4, AI-Protect, Shadow AI distill | `synth.py <target>` | 0 when raw bytes unchanged (hash gate) |

`topic_digest.sh` deliberately does **not** ask the model for URLs. Google News
links are ~400-char redirect blobs; four of them exceed a sane output cap
(observed: `done_reason=length` at 400 and 800 tokens). The model cites `[n]`;
the script maps `[n]` back to the stored URL.

`synth.py` stores the raw-input hash in `ops/state/synth-hashes.json` and exits 0
silently on a match. Only a successful synthesis records the hash, so a failed
run retries next night.

---

## 3. Residency policy

The machine runs pi's `gemma4:12b` (1.9 GB, 65,536 ctx, `keep_alive: Forever`) and
the fleet model `ternary-bonsai-2-27b:q2_0` (12 GB, context allocated per call).

Rules:

1. `gemma4` is never evicted, never resized, never the fleet's fallback.
2. The fleet holds **one** context at a time. `oneshot.py` takes an exclusive
   slot at `ops/state/fleet-slot.lock` (mkdir is atomic; the owner file carries
   pid + timestamp so a killed process cannot wedge the fleet; a slot older than
   `FLEET_SLOT_MAX_AGE` (3600 s) or owned by a dead pid is reclaimed).
3. `keep_alive` is sent per request (`FLEET_KEEP_ALIVE`, default `30m`) so the
   fleet model is not unloaded between two nearby calls.
4. No manual/rehearsal runs inside the 01:40–06:45 night window. The timetable
   is fixed; jobs do not overlap by design, the slot is the belt to that braces.
5. `OLLAMA_NUM_PARALLEL=1` serialises per model, **not** across models — that is
   why the slot exists at process level.

Check residency at any time:

```bash
ollama ps
cat ops/state/fleet-slot.lock/owner 2>/dev/null || echo "slot free"
```

---

## 4. How to run it by hand

```bash
cd ~/hermes-workspace

# realistic rehearsal — collector runs for real, model call is real
FORCE=1 ops/bin/run-night-agent.sh competitor-scout
FORCE=1 DEEP=1 ops/bin/run-product-intel.sh
FORCE=1 DRYRUN=1 ops/bin/run-chief-of-staff.sh     # DRYRUN: no Buzz/Slack/gh
FORCE=1 ops/bin/run-fleet-health.sh

# collector only — costs zero tokens, shows what a run would send
ops/bin/collect.py dossier --agent competitor-scout \
  --names ops/config/competitors.txt --urls ops/config/competitors-urls.txt \
  --out /tmp/d.md --days 7
cat /tmp/d.md

# simulate a change (no need to wait for a real site edit)
python3 -c "
import sqlite3
c=sqlite3.connect('ops/state/snapshots.db')
c.execute(\"update pages set hash='stale' where agent='competitor-scout' and target='Protecto'\")
c.commit()"
```

`FLEET_LEGACY=1` runs the old multi-turn path for one job (rollback, §9).

---

## 5. Test batteries

| Battery | Covers | Result today |
|---|---|---|
| `ops/tests/test-ops-schedules.sh` | launchd timetable, plists in sync | 12/12 |
| `ops/tests/test-cron-gate.sh` | gate, scopes, catch-up, card claims | 22/22 |
| `ops/tests/test-scout-radar.sh` | night agents incl. no-change, outage, legacy, `[n]` sources, catch-up no-op | 16/16 (SR11 skipped: Twenty down) |
| `ops/tests/test-product-intel.sh` | DEEP/LIGHT, cadence, candidates, guards | 17/17 |
| `ops/tests/test-chief-of-staff.sh` | facts dossier, proposals, harvest | 12/12 |
| `ops/tests/test-fleet-health.sh` | L1 matrix, L2 accept/degrade | 7/7 |
| `ops/tests/test-collect-pending.py` | pending→commit for news and pages, refs sidecar | 11/11 |

The batteries are hermetic. New in this change:

- `ops/tests/fixtures/mock-collect.py` — canned DELTA, honors `MOCK_COLLECT`,
  `MOCK_COLLECT_RC`, and mirrors the `rc=3` empty-target contract.
- `ops/tests/fixtures/mock-oneshot.py` — mode-aware double (DEEP/LIGHT/brief/
  health/digest) honoring `MOCK_BAD`, `MOCK_FAIL`, `MOCK_SLOW`, `MOCK_ONESHOT_RC`.
- Runner seam: `COLLECT_BIN` / `ONESHOT_BIN` env override (test-only).
- `ops/tests/test-collect-pending.py` — pure-logic checks against a temp SQLite
  store with `requests` stubbed: a change stays pending until `commit`, news
  re-offers, baselines commit immediately, and the refs sidecar is written (and
  removed) correctly. Runs in `ops/tests/run-all.sh`.

**Tests must never hit the network or a model.** If a battery starts taking
minutes, something is calling the real thing.

---

## 6. Failure modes observed on day one (and how to diagnose them)

These are not hypotheticals. Every one happened while building this.

### 6.1 The launchd PATH trap

**Symptom.** Same command works in the terminal, fails from cron/launchd.

**Cause.** The runners set
`PATH="$HOME/.local/bin:$HOME/.hermes/hermes-agent/venv/bin:/opt/homebrew/bin:…"`.
`python3` resolves to the **hermes venv**, which has `requests` but **not `bs4`**.
The original collector imported BeautifulSoup lazily inside the fetch `try:`,
so every page failed with `ModuleNotFoundError` — reported as
`(fetch failed)`.

**Fix applied.** Extraction is now stdlib `html.parser` only; no third-party
parser anywhere in the fleet path.

**Diagnose:**
```bash
env PATH="$HOME/.local/bin:$HOME/.hermes/hermes-agent/venv/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" \
  python3 -c "import sys;print(sys.executable)"
```

**Rule.** Never introduce a dependency that the venv lacks. If you must, check
it at import time *outside* the per-target try-block, so it fails loudly.

### 6.2 An outage that looked like "nothing changed"

**Symptom.** `PASS competitor-scout → no new material, 0 model calls` for days,
but nobody remembers a quiet week.

**Cause.** The collector counted *per-target* failures and still returned 0, and
the runner had a "collector failure is not a model failure" branch that wrote a
no-change digest. A total outage therefore looked exactly like a quiet cycle.

**Fix applied.** `collect.py` returns **10 when every target failed** and writes
`COLLECTOR OUTAGE: every one of the N targets failed.` into the dossier. The
runners turn rc 10 into a red run that still spends **zero** tokens.

**Diagnose:**
```bash
ops/bin/collect.py dossier … ; echo rc=$?    # 0 ok, 3 no targets, 10 outage
grep -c "fetch failed" ops/run/<agent>.delta.md
```

**Future improvement.** Track consecutive `failed>0` runs in the store and warn
before it becomes total.

### 6.3 Google News is not a search engine

**Symptom.** A "Harmonic Security" query returns `Harmonic Inc. (HLIT) stock
quote` and `ChannelCon EMEA`.

**Cause.** Google News matches loosely on tokens.

**Fix applied.** `relevant()` requires every significant token (≥3 chars) of the
target name in the headline. For *topics* (not company names) this is wrong —
`shadow AI` would match almost nothing — so `news` accepts `--no-relevance` and
the topic digest lets the model do the topical cut instead.

**Lesson.** The filter is a *name* filter. Do not reuse it for themes.

### 6.4 The output cap is real, and the payload is the reason

**Symptom.** `FAIL oneshot hit the 900-token output cap (done_reason=length)`,
often after the model wrote a perfectly sensible digest — it just could not
finish because it was copying URLs.

**Cause.** A Google News RSS link is a ~400-char redirect blob. Eight of them
plus prose is ~1,000 tokens. The model is not rambling; the payload is. The
first fix (number the items, let the model cite `[n]`) removed the cost but the
first implementation inlined the URLs back into the body, which produced a
12-line digest with 14 URLs in it — technically complete, practically
unreadable.

**Fix applied.** Body keeps `[n]` (grouped citations like `[2, 3, 4]` are
supported); the runner appends one compact `### Sources` block from
`<delta>.refs.json` with title + URL. `topic_digest.sh` does the same in its own
shell. Customer-watcher went from `out=900` (capped, failed twice) to
`out=185` with six sources and eight news items.

**Diagnose:**
```bash
wc -c ops/run/<agent>.delta.md          # payload size
grep -c '^\[' docs/ops/research/<date>-<agent>.md   # sources appended
grep -E "out=[0-9]+" ops/run/<agent>.log | tail -3   # did we hit the cap?
```
A digest that cites `[n]` but has no `### Sources` means the sidecar was missing
or the numbers did not match — check `ls ops/run/<agent>.delta.md.refs.json`.

### 6.5 Two 65K contexts

**Symptom.** `gemma4` disappears from `ollama ps` for ~100 s, or a fleet call
stalls while another one is running.

**Cause.** `OLLAMA_NUM_PARALLEL=1` serialises *per model*. A second fleet call
allocates a second context for `ternary`, and under memory pressure the other
model gets evicted (observed as `Forever` → `Stopping…` → cold reload).

**Fix applied.** One slot (§3). A busy slot waits (`FLEET_SLOT_WAIT`, 900 s) and
then exits 13. Stale slots are reclaimed.

**Diagnose:**
```bash
cat ops/state/fleet-slot.lock/owner; ps -p "$(cut -d' ' -f1 ops/state/fleet-slot.lock/owner)"
ollama ps
```
If the slot is wedged: `rm -rf ops/state/fleet-slot.lock` (safe when no job runs).

### 6.6 A wedged call that outlives the budget

**Symptom.** A job sits for an hour, then the scheduler kills it; or rc 130
(SIGINT / lease loss, usually host sleep) with no useful message.

**Cause.** `--timeout` in `oneshot.py` bounds the *socket*, not the process.
Historically `--run-budget` was advisory and only the outer watchdog was real.

**Fix applied.** Every runner starts the writer in the background and kills it
after `TIMEOUT_SECS` (TERM, then KILL +15 s). rc 124/137/143 → exit 9.

**Diagnose:** `ps -ef | grep -E "oneshot|run-<agent>"`; check `ops/run/*.log`
for `timed out attempt`.

### 6.7 Model residency churn

**Symptom.** Every job pays a cold-load penalty; `ollama ps` shows a different
context size each time.

**Cause.** A fixed `num_ctx=65536` for a 6K prompt wastes KV space and forces a
reload whenever another call chose a different size.

**Fix applied.** `num_ctx` is computed per call (8K steps, floor 8192, ceiling
65536) and `keep_alive` is explicit. Two consecutive small jobs reuse the same
loaded context.

### 6.8 A quiet distiller day that closed the gate

**Symptom.** research agents exit `4` with `gate closed … artifact stale`, even
though every distiller "ran".

**Cause.** two separate quiet-day accounting bugs, both observed on the first
night after the rewrite:

1. `synth.py` returned **2** for "empty raw" (a day with no news). `no_agent`
   cron treats a non-zero exit as a failed run, so a legitimately quiet day
   became a failure; `cron-gate.sh` then closed for every research agent within
   24 h.
2. `cache-purge.sh` deleted `/tmp/shadow_ai_weekly_raw.txt` after **1 day**, but
   the vacuum that writes it runs on Sundays only. For six days out of seven
   `cron-health.sh` reported `artifact missing` — permanent chronic debt.

**Fix applied.** A quiet day is exit **0** with empty stdout (nothing to
deliver); `synth.py` also touches the report's mtime, because `cron-health.sh`
uses artifact mtime as its "did the deterministic step run" signal. A *missing*
raw file still exits 2 — that means the vacuum broke. The weekly raw now
survives 8 days.

**Rule.** In `no_agent` cron, "nothing to do" is exit 0 and silence. Non-zero
means a human must look. Any "skip" that returns non-zero will eventually close
the gate.

**Diagnose:**
```bash
ops/bin/cron-health.sh            # per-job artifact + execution verdicts
ops/bin/cron-gate.sh              # what the gate decided, and why
hermes cron runs --limit 10       # non-zero exits are failures here
```

### 6.9 A failed digest quietly consumed the delta

**Symptom.** The model call failed (rc 12 cap, timeout, bad output), the runner
exited non-zero, and the *next* run reported `DELTA new=0 changed=0` — the news
and page changes were never delivered to anyone.

**Cause.** The first implementation wrote the dedupe row / page snapshot during
collection, before the model ran. Dedupe and delivery were the same event.

**Fix applied.** Pending/commit (§2.2). News rows are `committed=0` and page
snapshots sit in `pages_pending`; only `collect.py commit` after a validated
digest promotes them. Re-running a failed night produces the same delta.

**Diagnose:**
```bash
ops/bin/collect.py status                       # last COMMIT time per agent
sqlite3 ops/state/snapshots.db \
  "select agent,target,count(*) from seen where committed=0 group by 1,2;"
sqlite3 ops/state/snapshots.db "select agent,target from pages_pending;"
```
A non-empty result means a run delivered nothing and the delta is waiting. Do not
"fix" it by deleting rows — just let the next run consume them.

**Note.** Baselines commit immediately; only real changes wait for a digest.

### 6.10 The day catch-up deleted the night's work

**Symptom.** The night run writes `docs/ops/research/<date>-<agent>.md` and a
kanban card. By late afternoon the digest is gone and the card with it, yet the
agent's stamp says it succeeded. `ops/run/skip-ledger.jsonl` has a line like:

```json
{"ts": "2026-11-16T14:15:01", "kind": "card-deleted", "job": "customer-watcher",
 "reason": "signal/early-exit after 0 s", "artifacts": "card=t_801c3282 mv=2"}
```

**Cause.** `day-catchup.sh` re-runs each agent at ~14:15 with `CATCHUP=1`. When
there is no stale card to adopt, the runner exits **before** `kb_begin` sets a
card, and the EXIT trap treated that clean no-op as an early exit
(`ALL_CLEAN=0`), called `kb_fail`, and `run-guard.sh fail` did exactly what it
is designed to do for a crash: quarantine today's digest and delete today's
card. So every day at 14:15 the four bash agents lost the digest and the board
row from the night before — the same "no cards on 11-15/16" symptom that looked
like a kanban bug.

**Fix applied.** The catch-up no-op sets `ALL_CLEAN=1`, and the EXIT trap now
only fails a run that actually claimed a card (`[ -n "$CARD" ]`). A run that
never began has nothing to quarantine.

**Diagnose:**
```bash
grep card-deleted ops/run/skip-ledger.jsonl | tail -5
ls -lt ops/run/quarantine | head
```
Quarantine directories stamped `HH:MM` near 14:15 containing a *good* digest are
this bug, not a failed model call. SR17 in the scout battery is the regression
test: catch-up with nothing to adopt must leave the digest and ledger untouched.

---

## 7. The next failure: where to look, what to change

Ranked by "most likely to bite next":

1. **A target stops being diffable.** JS-rendered pages return an empty shell, so
   `hash` is stable and the job is silently quiet. Check with
   `ops/bin/collect.py pages --agent X --targets … --out /tmp/p.md` and look at
   `baseline captured (N chars)`. If N is small (<1,500), the extractor lost.
   Fix: add a per-target `selector` hint, or move that vendor to `news` only.
2. **Delta inflation.** A site redesign replaces every paragraph → the delta hits
   `--per-target-chars` and the model summarizes noise. Fix: cap *items* per
   target (already 15) and prefer `insert` over `replace` when the replace
   ratio is >60 % (treat as redesign, emit a one-line "page redesigned").
3. **The model drifts from the contract.** Headings get renamed, causing rc 11.
   Fix: tighten the template (one example line per section), or move the check
   to "all required heading *prefixes*" in the validator.
4. **Cron drift.** Someone re-creates a job as an agent job. Check
   `hermes cron list | grep -i "agent"` — there should be none. The audit in §3 of
   the companion doc lists the 12 expected jobs.
5. **Two jobs at once after a schedule edit.** The slot protects the model but
   the second job still fails. Keep the timetable non-overlapping; the
   `test-ops-schedules.sh` OS09 check enforces it for launchd.
6. **Disk.** `ops/state/snapshots.db` grows with page text (one row per target).
   It is bounded by target count, not time. Check `du -h ops/state/snapshots.db`;
   prune with `DELETE FROM pages WHERE agent='<old>'`.
7. **The distiller hash store.** If `ops/state/synth-hashes.json` is deleted,
   every distiller pays one full synthesis, then settles. Harmless.

Deliberate non-goals: no vector DB, no embeddings, no local classifier. The
cheapest filter that works is "did the bytes change" plus "does the headline
contain the name".

---

## 8. Measuring again

```bash
# what the model actually did (per call, from the runner logs)
grep "PASS oneshot" ops/run/*.log | tail -20

# what the store sees
ops/bin/collect.py status

# scheduler truth (calls, failures, lateness)
hermes cron runs --limit 30
hermes cron list

# residency
ollama ps
```

A healthy night looks like: 3–5 `PASS oneshot` lines with `in=` between 300 and
2,200, `ctx=8192`, `out=` under the cap, total wall time under 3 minutes, and at
least one job that printed `0 model calls`.

If you see `in=` in the tens of thousands, something is bypassing the delta.

---

## 9. Rollback

**Per job, no deploy:**

```bash
FLEET_LEGACY=1 ops/bin/run-night-agent.sh competitor-scout
```

The legacy branch composes the old prompt (`{LIST}` = target names) and runs
`hermes chat --query-file … -Q -t web,file --reasoning none --run-budget …`
with the old watchdog. It is kept for one release. It does **not** restore the
old cron agent jobs — see below.

**Cron jobs:** the three converted jobs were agent jobs with these prompts
(archived here because `jobs.json` no longer carries them):

```
Shadow AI Update (2424666b22a9)
  [IMPORTANT: You are running as a scheduled cron job. DELIVERY: … SILENT: if
  genuinely nothing new, respond exactly "[SILENT]".
  The Shadow AI gatherer ALREADY RAN as this job's pre-step … Your ONLY job:
  read /tmp/shadow_ai_raw.txt and produce a <=5-bullet summary of today's hits.]

Lusha-Twenty Inbox Sync (6de6ca2e7086)
  [… The Lusha→Twenty inbox watcher ALREADY RAN as this job's pre-step … Your
  ONLY job: read the tail of ~/twenty/sync_lusha.log and report how many leads
  were found, enriched/upserted, and any errors …]

Topic news digest (ce7963e57fad)
  Search the web for new and noteworthy items about: shadow AI. Dedupe against
  what you sent in previous runs. At most 5 bullets, one line with a link.
  If nothing new, respond [SILENT].
```

To revert one:

```bash
hermes cron edit <id> --agent --prompt "<text above>" --script ""
```

Rolling those back re-introduces the failure mode that motivated this work (all
three timed out with `Operation interrupted: waiting for model response`
(1012–1096 s) on 2026-11-14), so prefer fixing the script.

**Full revert of the code:**

```bash
git revert <this commit>      # keeps history honest
```

Do not `git reset --hard` — `84009d9d` and this commit are local-only and
together they are the record of why the fleet changed shape.

---

## 10. File index

| Path | Role |
|---|---|
| `ops/bin/oneshot.py` | the single model call; slot, caps, exit codes |
| `ops/bin/collect.py` | fetch/extract/diff, SQLite store, DELTA header |
| `ops/bin/run-night-agent.sh` | scout / customer / partner runner |
| `ops/bin/run-product-intel.sh` | DEEP/LIGHT runner + candidate extraction |
| `ops/bin/run-chief-of-staff.sh` | FACTS dossier + brief runner |
| `ops/bin/run-fleet-health.sh` | L1 matrix + optional one-shot note |
| `ops/agents/*.md` | one-shot output contracts (the model's whole world) |
| `ops/config/competitors-urls.txt`, `partners-urls.txt` | page watchlists |
| `ops/config/topic-shadow-ai.txt` | topic-digest queries |
| `ops/state/snapshots.db` | seen links + page snapshots (gitignored) |
| `ops/state/fleet-slot.lock/` | residency slot (transient) |
| `ops/state/synth-hashes.json` | distiller input hashes |
| `~/.hermes/scripts/shadow_ai_update.sh` | cron: gather + print hits (0 calls) |
| `~/.hermes/scripts/lusha_digest.sh` | cron: sync + print log lines (0 calls) |
| `~/.hermes/scripts/topic_digest.sh` | cron: collect + one selection call |
| `~/.hermes/scripts/synth.py` | distillers, now hash-gated |
| `ops/tests/fixtures/mock-collect.py`, `mock-oneshot.py` | hermetic doubles |
| `docs/ops/2026-11-14-token-and-resource-audit.md` | the measurements behind all of this |

`~/.hermes/scripts/*` is **not** version-controlled. If you rebuild this machine,
those four files must be recreated (their content is small and mirrors §2.4).
