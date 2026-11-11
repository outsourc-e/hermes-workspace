# Ollama Serving Runbook — fleet model, memory and env

> Created 2026-11-11. Describes the **single-instance / single-slot** layout that
> replaced the R7 dual-lane fan-out. Supersedes the capacity reasoning in
> [`remediation-2026-11-04-cron-integrity.md`](./remediation-2026-11-04-cron-integrity.md) §3.3/R7
> and the lane-2 parts of [`fixing chron jobs and kanban localy.md`](<./fixing chron jobs and kanban localy.md>).
> Evidence: [`2026-11-11-operations-report.md`](./2026-11-11-operations-report.md) §10 + `test-log.md` (row `2026-11-11 R8`).

## 1. Current layout

```
Hermes profiles / night fleet
        │  OpenAI /v1
        ▼
:8555  fleet_proxy.py            one lane, least-in-flight, /health
        │
        ▼
:11434 ollama serve (Ollama.app) OLLAMA_NUM_PARALLEL=1
        │                         OLLAMA_CONTEXT_LENGTH=65536
        ▼
llama-server  -c 65536 -np 1     n_ctx=65536, n_slots=1, KV 4096 MiB
        │
        ▼
ternary-bonsai-2-27b:q2_0        blob 7,626,008,928 bytes
```

| Component | Setting | Where |
|---|---|---|
| Proxy | one lane → `127.0.0.1:11434` | `ops/bin/fleet_proxy.py` (`LANES`) |
| Proxy supervisor | `com.hermes.fleet-proxy`, KeepAlive | `~/Library/LaunchAgents/com.hermes.fleet-proxy.plist` |
| Serve | `ollama serve` from Ollama.app | started by the Electron main |
| Slots | `OLLAMA_NUM_PARALLEL=1` | `ops/bin/ollama-env-apply.sh` (default arg) |
| Context | `OLLAMA_CONTEXT_LENGTH=65536` | same script + `com.ops.ollama-context.plist` |
| Env supervisor | `com.ops.ollama-env`, every 1805 s | `ops/launchd/com.ops.ollama-env.plist` |
| Second instance | **retired** (`:21434`) | `ops/launchd/com.ops.ollama-2.plist`, disabled |

Measured idle-with-model-loaded state:

```
$ curl -s :11434/api/ps | jq
ternary-bonsai-2-27b:q2_0   11.44 GiB   100% VRAM   context_length 65536
```

## 2. Model identity — what is actually on disk

There is **one** model. Sizes that look contradictory are different measurements:

| Number | What it is |
|---:|---|
| 7.63 GB | `Ternary-Bonsai-2-27B-Q2_0.gguf` — the language model |
| 0.93 GB | `Ternary-Bonsai-2-27B-mmproj-BF16.gguf` — vision projector, **deleted 2026-11-11** (never loaded) |
| 8.56 GB ≈ "8.6 GB" | the **download bundle** (Q2_0 + mmproj), the number the operator remembered |
| 11.44 GiB | **resident** runner memory (`ollama ps`) — model + KV + buffers |
| 21.66 GiB | the old 3-slot resident figure — same weights, 12 GiB of KV |
| 262,144 | `n_ctx_train`, the model's native ceiling. **Not** the served context |

Ollama blob: `~/.ollama/models/blobs/sha256-4f99aed01b8a877e153f9aa6569a4440fe17c59701cc0953e36d7f460549e70e`
= 7,626,008,928 bytes, byte-identical in size to the HF `Q2_0` file.

Identity check (no GPU needed, ~1 s):

```bash
python3 - <<'PY'
import struct, os
p = os.path.expanduser("~/.ollama/models/blobs/sha256-4f99aed01b8a877e153f9aa6569a4440fe17c59701cc0953e36d7f460549e70e")
f = open(p, "rb")
assert f.read(4) == b"GGUF"
f.read(4)                                   # version
n_tensors = struct.unpack("<Q", f.read(8))[0]
n_kv = struct.unpack("<Q", f.read(8))[0]
print("size", os.path.getsize(p), "tensors", n_tensors, "kv", n_kv)
PY
```

Expected: `size 7626008928 tensors 851 kv 49`. The GGUF metadata must contain
`general.architecture = qwen35`, `prism.hadamard.version = 1`,
`prism.hadamard.weight_names = array[401]` — that is what distinguishes Prism's
ternary pack from a plain 2-bit GGUF. `ollama show` lists capabilities
`completion, tools, thinking` and **no** `vision`, which is why the mmproj was
dead weight.

## 3. Where the memory goes

```
resident = weights + KV cache + recurrent state + compute buffers
```

| Parts (measured 2026-11-11) | Size |
|---|---:|
| `MTL0_Mapped model buffer` (weights, GPU) | 6,580 MiB |
| `CPU_Mapped model buffer` (weights, CPU) | 341 MiB |
| `MTL0 KV buffer` (1 slot × 64K) | 4,096 MiB |
| recurrent SSM state | ~449 MiB |
| compute buffers (MTL0 + CPU) | 889 + 416 MiB |
| **`ollama ps` total** | **11.44 GiB** |

The KV cache is **64 KiB per token** for this architecture (16 full-attention
layers; the rest is SSM). So:

```
KV bytes = slots × context_tokens × 65,536        (64 KiB per token)
KV GiB   = slots × context_tokens × 65,536 / 1,073,741,824
```

| Context per slot | KV / slot | 1 slot | 2 slots | 3 slots |
|---:|---:|---:|---:|---:|
| 16K | 1 GiB | ~8.4 GiB | ~9.4 | ~10.4 |
| **64K** | **4 GiB** | **11.4 GiB (measured)** | ~15.4 | ~19.4 (21.66 measured) |
| 128K | 8 GiB | ~15.4 | ~23.4 | ~31.4 |
| 256K | 16 GiB | ~23.4 ⚠️ | ~39.4 ❌ | ~55.4 ❌ |

Rows beyond the measured 64K×1 cell are linear extrapolations of the 4 GiB KV
delta, ±1 GiB — except that the real 3×64K run measured 21.66 GiB, because the
compute buffers also scale with total `n_ctx`. Treat the table as a sizing
guide, `ollama ps` as the truth.

On this 64 GB M2 Max (~55 GB usable GPU working set) the practical envelope is:

- **64K × 1 or 2** — comfortable, the current setting and the first fallback if queueing appears.
- **128K × 1** — fine, but only if a single request genuinely needs >64K.
- **256K** — the model can do it, the machine should not. 16 GiB of KV per slot is pure reservation.

Context ceiling vs actual cost — raising `num_ctx` **does not** slow short
prompts; per-token cost follows the **actual** sequence length. What costs time:

| Prompt | Prefill at ~180 tok/s |
|---:|---:|
| 2K | ~11 s |
| 8K | ~45 s |
| 20K | ~110 s |
| 64K | ~6 min |
| 128K | ~12 min |

Decode is ~21 tok/s on this box. A larger allocated ceiling only costs memory
and leaves less unified memory for macOS — which is what actually caused the
swap (`vm.swapusage used = 3.4–5.1 GB`) before the consolidation.

## 4. Configuration surface — and the env precedence trap

Four layers decide what the serve gets, in increasing precedence:

1. launchd GUI-domain env — `launchctl setenv OLLAMA_NUM_PARALLEL 1`
   (also `com.ops.ollama-context.plist` for the context length).
2. The **calling shell's** environment at the moment Ollama.app is started.
3. The Electron/runningboard job's own `environment` block, snapshotted at app
   launch (`launchctl print gui/501/application.com.electron.ollama.<id>`).
4. The `ollama serve` process env, inherited from (3).

**Layers 2–3 beat layer 1.** `open -a` hands the caller's environment to the
app, so a terminal that still exports `OLLAMA_NUM_PARALLEL=3` produces a
3-slot server no matter what `launchctl setenv` says — and the app's
runningboard job keeps that snapshot until the whole app is quit and relaunched.
This is exactly why `ollama-env-apply.sh` failed three times in a row on
2026-11-11 with `rc=1` while `launchctl getenv` already read `1`.

The script therefore exports the target values itself before launching:

```bash
export OLLAMA_NUM_PARALLEL="$VAL"
export OLLAMA_CONTEXT_LENGTH="$CTX"
open -ga Ollama
```

Do not "fix" a wrong slot count with `launchctl setenv` alone, and do not
restart only `ollama serve` — the serve inherits from the Electron main, so a
serve-only respawn re-uses the stale snapshot. The script quits the app
(AppleScript, then SIGTERM the Electron main), kills the serve, and relaunches.

## 5. Verification checklist

After any change, all five must agree:

```bash
# 1. live env — check BOTH the serve and the Electron main
for p in $(pgrep -f '/Applications/Ollama.app/Contents/Resources/ollama serve') \
         $(pgrep -f 'Ollama.app/Contents/MacOS/Ollama'); do
  echo "pid $p:"; ps eww -p "$p" | tr ' ' '\n' | grep -E '^OLLAMA_(NUM_PARALLEL|CONTEXT_LENGTH)='
done
# expect OLLAMA_NUM_PARALLEL=1  OLLAMA_CONTEXT_LENGTH=65536

# 2. runner flags
ps -Ao pid,command | grep 'llama-server.*4f99aed' | grep -v grep
# expect: -c 65536 -np 1

# 3. server log
grep -aE 'n_ctx + =|n_ctx_seq|n_slots =|KV buffer size' ~/.ollama/logs/server.log | tail -5
# expect: n_ctx 65536 · n_ctx_seq 65536 · n_slots 1 · KV buffer 4096.00 MiB

# 4. resident size
curl -s :11434/api/ps
# expect: ~11.4 GiB, context_length 65536

# 5. proxy
curl -s :8555/health
# expect: {"status":"ok","lanes":[{...127.0.0.1:11434...}]}
```

Behavioural check (must succeed, ~2–3 s warm):

```bash
curl -s :8555/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"ternary-bonsai-2-27b:q2_0","messages":[{"role":"user","content":"Reply: ok"}],"max_tokens":8}'
```

Note: with `max_tokens` this small the reasoning phase can consume the whole
budget and `content` comes back empty with `finish_reason: "length"` — that is
the thinking model, not a failure. Use ≥300 tokens when you care about the text.

## 6. Changing capacity

**Queueing observed (a second request waiting minutes behind the first):**

```bash
bash ops/bin/ollama-env-apply.sh 2        # same instance, 2 × 64K slots, ~15.4 GiB
launchctl bootout gui/$(id -u)/com.ops.ollama-env
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.ops.ollama-env.plist
```

Then persist it: edit the `<string>1</string>` argument in **both**
`ops/launchd/com.ops.ollama-env.plist` and `~/Library/LaunchAgents/com.ops.ollama-env.plist`,
and change the default (`VAL="${1:-1}"`) in `ops/bin/ollama-env-apply.sh`.
Do **not** re-enable a second serve for capacity — one instance shares the
weights; a second instance duplicates them.

**More context per request (only if a single request must exceed 64K):**

```bash
OLLAMA_CONTEXT_LENGTH_TARGET=131072 bash ops/bin/ollama-env-apply.sh 1
```

and set `context_length: 131072` in the Hermes profiles + `OLLAMA_CONTEXT_LENGTH`
in `com.ops.ollama-context.plist`. Keep `num_parallel=1` at 128K.

## 7. Rollback to the R7 dual-lane layout

Only if a single instance is ever insufficient or suspect:

```bash
launchctl enable  gui/$(id -u)/com.ops.ollama-2
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.ops.ollama-2.plist
# restore the second lane dict in ops/bin/fleet_proxy.py LANES:
#   {"url": "http://127.0.0.1:21434", "name": "upstream-lane2", "inflight": 0, "down_until": 0.0},
launchctl kickstart -k gui/$(id -u)/com.hermes.fleet-proxy
bash ops/bin/ollama-env-apply.sh 3
```

Cost of rollback: ~33 GB resident again (see §3) and renewed swap pressure.

## 8. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `ollama-env-apply.sh` exits 1, `ps eww` still shows 3 | caller shell exports 3; Electron snapshot won | script now exports before launch — re-run it; if it recurs, check for a wrapper that unsets the export |
| `ollama ps` shows 21.66 GiB with one visible model | 3 slots (`n_ctx=196608` in the log is 3 × 65536, not one big context) | `ollama-env-apply.sh 1` |
| `:21434` connection refused | retired on purpose | expected; re-enable only per §7 |
| `:8555` serves `/v1/models` but streams fail | Ollama connection drop under load | `ops/bin/primary-model-server.sh start` (probes a real completion, not just `/v1/models`) |
| Model unloads between jobs | default `OLLAMA_KEEP_ALIVE=5m` | acceptable at 11.4 GiB; set `OLLAMA_KEEP_ALIVE=-1` only if cold-load cost matters |
| `content` empty, `finish_reason: length` | reasoning phase ate `max_tokens` | raise `max_tokens` (≥300) or disable thinking (`--think=false` / `reasoning_effort: none`, see operations report §9) |

Logs: `~/.ollama/logs/server.log` (serve + runner), `ops/run/ollama-env.log`
(env agent), `ops/run/primary-8555.log` (proxy), `ops/run/ollama-2.log`
(retired lane).

## 9. Timeline

| Date | Change |
|---|---|
| 2026-11-03 | Fleet migrated to `ternary-bonsai-2-27b:q2_0` (Prism `Q2_0`, 7.63 GB), served on `:11434`, proxied on `:8555` |
| 2026-11-06 | R7: `OLLAMA_NUM_PARALLEL=3` + second serve on `:21434` + dual-lane `fleet_proxy` — based on the 0.40.14 "qwen35 does not support parallel requests" limitation |
| 2026-11-11 | R8: consolidated to one serve, `NUM_PARALLEL=1`, single lane, mmproj deleted. Ollama 0.40.16 *does* serve qwen35 slots (`n_slots=3` observed), so the R7 rationale was stale; the 3 slots + second instance cost ~33.5 GB and swap |
