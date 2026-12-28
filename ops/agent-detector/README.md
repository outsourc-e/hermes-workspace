# agent-detector (W7)

Go plugin + CLI that flags AI-agent traffic from request signals, with a switchable
`observe` (shadow, never blocks) ↔ `block` mode. Archived boilerplate brought back to
life at `ops/agent-detector/`; `docs/archive/plans/agent-detector/` keeps the original.

What it scores (all local, no network calls):

- `Scorer.Score` — pure rule ensemble over `Signals` (tool count, `tool_choice`,
  system prompt + short message count, temperature 0, headless/puppeteer/playwright/
  selenium UA, empty UA with tools, `computer-use` models). Embedding and LLM-judge
  terms exist in the signature but stay off until wired (see "Next wiring"); weights
  renormalize to rules-only.
- Verdict thresholds: `score >= 0.75` → `agent`, `>= 0.45` → `uncertain`, else `human`.
- `Scorer.PreScore` — 0ms pre-LLM tier (headless/puppeteer UA, empty VK + many tools).

## Bifrost plugin surface

`package agentdetector` implements `schemas.LLMPlugin`, `schemas.HTTPTransportPlugin`
and `schemas.MCPPlugin` (compile-time asserted in `main.go`), pinned to
`github.com/maximhq/bifrost/core v1.8.3` (go 1.27.0).

| `block_mode` | Behavior | When to use |
|---|---|---|
| `observe` (default) | Never blocks. Stamps `x-bf-agent-*` headers, marks `would_block` when over threshold. | Rollout, shadow tuning |
| `block` | Returns `403 agent_blocked` (`AllowFallbacks=false`) when `score >= threshold`. | Enforcement |

`PreLLMHook` blocks early in block mode when `PreScore >= pre_threshold`.
`HTTPTransportPostHook` stamps headers; streaming chunks are never blocked.
Override precedence: `x-bf-agent-block-override` header (if
`allow_per_request_override=true`) > `ctxKeyForcedMode` (per-VK, governance sets it)
> global `block_mode`. `UpdateConfig` swaps the config atomically for hot reload.

Config JSON (validated by `Config.UnmarshalJSON`, defaults applied for omitted keys):

```json
{
  "block_mode": "observe",
  "threshold": 0.75,
  "pre_threshold": 0.95,
  "allow_per_request_override": false,
  "block_response_code": 403,
  "block_message": "Request flagged as automated agent traffic",
  "sampling_rate": 1.0
}
```

Headers added: `x-bf-agent-verdict`, `x-bf-agent-score`, `x-bf-agent-mode`,
`x-bf-agent-blocked: 1`, `x-bf-agent-would-block: 1`.

## CLI (run without a Bifrost gateway)

```bash
# build -> ops/agent-detector/bin/agent-detector (gitignored)
bash scripts/build-agent-detector.sh

# score one Signals JSON (stdin, or a file argument)
echo '{"user_agent":"HeadlessChrome/124","tool_call_count":6,"has_system_prompt":true,"tool_choice":"required","message_count":1}' \
  | AGENT_DETECTOR_BLOCK_MODE=observe ops/agent-detector/bin/agent-detector
# {"blocked":false,"mode":"observe","pre_score":1,"score":0.9,"verdict":"agent","would_block":true}
```

Exit codes: `0` not blocked, `2` blocked (block mode + agent + `score >= threshold`),
`1` bad config/input. Env config (same validation as the plugin config):

| env | config key | default |
|---|---|---|
| `AGENT_DETECTOR_BLOCK_MODE` | `block_mode` | `observe` |
| `AGENT_DETECTOR_THRESHOLD` | `threshold` | `0.75` |
| `AGENT_DETECTOR_PRE_THRESHOLD` | `pre_threshold` | `0.95` |
| `AGENT_DETECTOR_SAMPLING_RATE` | `sampling_rate` | `1.0` |
| `AGENT_DETECTOR_BLOCK_RESPONSE_CODE` | `block_response_code` | `403` |
| `AGENT_DETECTOR_BLOCK_MESSAGE` | `block_message` | built-in message |

Signals JSON keys: `user_agent`, `virtual_key_id`, `model`, `provider`, `tool_choice`,
`temperature`, `has_system_prompt`, `message_count`, `mcp_client_count`,
`tool_call_count`, `request_id`, `observed_at`.

There is **no** openai-compat endpoint / key / model setting: the detector makes no
outbound calls and has no rate limiter, because scoring is pure and in-process. Add
those only if the LLM-judge tier below is wired.

## Tests

```bash
cd ops/agent-detector
go vet ./...
go test ./...
go build ./...

# battery from repo root (skips cleanly when go is missing)
bash ops/tests/test-agent-detector.sh
```

## Next wiring (not built)

- Vector phase: inject `embeddingHit` in `PostLLMHook` from `framework/vectorstore`.
- LLM judge: call an openai-compat / ollama model and pass `llmJudgeScore` into `Score`
  (this is the only thing that would need endpoint/key/model config and a rate limit).
- Logstore: extend `TableLog` with `agent_*` columns or JSONB `extra`.
- Upstream drop-in: copy this package into a bifrost fork as `plugins/agent-detector`.
