#!/usr/bin/env python3
"""oneshot.py — the fleet's single model call.

Replaces `hermes chat --query-file ... -t web,file` for scheduled jobs. One
request, no tools, no session, no transcript growth, no compaction.

Why (measured 2026-11-14, docs/ops/2026-11-14-token-and-resource-audit.md):
a 45-minute product-intel run made 13 calls, traversed 290K tokens and produced
1,676 output tokens, because every turn re-sent the whole transcript and every
tool result (81% of the final context) was raw page text. A one-shot call with a
bounded, pre-filtered dossier does the same job in ~6K tokens.

Contract:
  - input is a single prompt file, hard-capped (default 12,000 estimated tokens);
  - output is hard-capped (default 900 tokens);
  - no tools, no history, no reasoning (think=false);
  - `keep_alive` is sent per request so the fleet model is not evicted by pi's
    gemma4:12b while a job is running;
  - a `done_reason=length` result is a FAIL, not a silently truncated digest.

Usage:
  oneshot.py --prompt-file F --out F [--max-in-tokens N] [--max-out-tokens N]
             [--model M] [--temperature T] [--timeout S]

Exit: 0 ok, 10 transport/HTTP, 11 empty output, 12 output truncated.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

OPS_DIR = Path(__file__).resolve().parent.parent
WS_DIR = OPS_DIR.parent


def env_file(path: Path) -> dict:
    out = {}
    try:
        for line in path.read_text().splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            out[k.strip()] = v.strip().strip('"').strip("'")
    except OSError:
        pass
    return out


MODEL_ENV = env_file(OPS_DIR / "config" / "model.env")
DEFAULT_MODEL = MODEL_ENV.get("PRIMARY_MODEL_ID", "ternary-bonsai-2-27b:q2_0")
OLLAMA_URL = os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434").rstrip("/")
KEEP_ALIVE = os.environ.get("FLEET_KEEP_ALIVE", "30m")


def estimate_tokens(text: str) -> int:
    """Rough but stable: 3.6 chars/token on mixed German/English prose."""
    return int(len(text) / 3.6) + 1


def cap_prompt(text: str, max_tokens: int) -> tuple[str, bool]:
    """Keep head+tail on line boundaries. Never silently drop the tail: a delta
    dossier puts the newest material at the end."""
    if estimate_tokens(text) <= max_tokens:
        return text, False
    budget_chars = int(max_tokens * 3.6)
    marker = "\n\n[... middle elided to fit the input cap ...]\n\n"
    head_chars = int((budget_chars - len(marker)) * 0.45)
    tail_chars = budget_chars - len(marker) - head_chars
    head = text[:head_chars]
    tail = text[-tail_chars:]
    # trim to line boundaries so a table/heading is not cut mid-row
    nl = head.rfind("\n")
    if nl > head_chars * 0.5:
        head = head[:nl]
    nl = tail.find("\n")
    if 0 <= nl < len(tail) * 0.5:
        tail = tail[nl + 1:]
    return head + marker + tail, True


def strip_reasoning(text: str) -> str:
    # Some models still emit a thinking block despite think=false.
    text = re.sub(r"(?is)^\s*<(think|thinking|reasoning)>.*?</\1>\s*", "", text)
    text = re.sub(r"(?is)<(think|thinking|reasoning)>.*?</\1>", "", text)
    if text.lstrip().lower().startswith(("thinking process:", "let me analyze", "we need to")):
        # A planning preamble with no answer is worse than a failure.
        return ""
    return text.strip()


def call(model: str, prompt: str, num_ctx: int, max_out: int, temperature: float, timeout: int) -> dict:
    body = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "stream": False,
        "think": False,
        "keep_alive": KEEP_ALIVE,
        "options": {
            "temperature": temperature,
            "top_p": 0.9,
            "num_ctx": num_ctx,
            "num_predict": max_out,
        },
    }
    req = urllib.request.Request(
        f"{OLLAMA_URL}/api/chat",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode())


def stderr_slot(msg: str) -> None:
    print(msg, file=sys.stderr)


SLOT_DIR = Path(os.environ.get("FLEET_SLOT_DIR", OPS_DIR / "state" / "fleet-slot.lock"))
SLOT_WAIT = int(os.environ.get("FLEET_SLOT_WAIT", "900"))
SLOT_MAX_AGE = int(os.environ.get("FLEET_SLOT_MAX_AGE", "3600"))


def _alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except (OSError, ValueError):
        return False


def slot_acquire(wait: int) -> bool:
    """At most one fleet model call at a time.

    gemma4:12b (pi) holds its own 65K slot and must stay resident. The fleet
    gets exactly one 65K context; a second concurrent job would either evict
    gemma4 or force OLLAMA_NUM_PARALLEL=2 and double the KV footprint. mkdir is
    atomic on every filesystem we use; the owner file carries pid+start time so
    a killed job cannot wedge the fleet forever.
    """
    deadline = time.time() + wait
    while True:
        try:
            SLOT_DIR.mkdir(parents=True)
            (SLOT_DIR / "owner").write_text(f"{os.getpid()} {int(time.time())}\n")
            return True
        except FileExistsError:
            pid = ts = None
            try:
                raw = (SLOT_DIR / "owner").read_text().split()
                pid, ts = int(raw[0]), int(raw[1])
            except (OSError, ValueError, IndexError):
                pass
            age = (time.time() - ts) if ts else SLOT_MAX_AGE + 1
            if pid is None or not _alive(pid) or age > SLOT_MAX_AGE:
                stderr_slot(f"WARN fleet slot stale (pid={pid} age={int(age)}s) — reclaiming")
                shutil.rmtree(SLOT_DIR, ignore_errors=True)
                continue
            if time.time() >= deadline:
                return False
            time.sleep(3)


def slot_release() -> None:
    try:
        raw = (SLOT_DIR / "owner").read_text().split()
        if int(raw[0]) != os.getpid():
            return  # never release another process's slot
    except (OSError, ValueError, IndexError):
        pass
    shutil.rmtree(SLOT_DIR, ignore_errors=True)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--prompt-file", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--max-in-tokens", type=int, default=int(os.environ.get("ONESHOT_MAX_IN", "12000")))
    ap.add_argument("--max-out-tokens", type=int, default=int(os.environ.get("ONESHOT_MAX_OUT", "900")))
    ap.add_argument("--model", default=os.environ.get("ONESHOT_MODEL", DEFAULT_MODEL))
    ap.add_argument("--temperature", type=float, default=0.2)
    ap.add_argument("--timeout", type=int, default=int(os.environ.get("ONESHOT_TIMEOUT", "420")))
    # Residency: one fleet model call at a time (see slot_acquire). --no-slot is
    # for a deliberate manual run that is known not to overlap anything.
    ap.add_argument("--no-slot", action="store_true")
    ap.add_argument("--slot-wait", type=int, default=SLOT_WAIT)
    args = ap.parse_args()

    prompt = Path(args.prompt_file).read_text()
    prompt, capped = cap_prompt(prompt, args.max_in_tokens)
    tokens = estimate_tokens(prompt)
    # Round the KV window to the call, not the model's gross 64K: a 6K prompt
    # needs a 8K context, and a smaller context is a smaller KV allocation next
    # to pi's resident gemma4:12b.
    num_ctx = max(8192, min(65536, int((tokens * 1.15) // 1024 + 1) * 1024))

    t0 = time.time()
    use_slot = not args.no_slot
    if use_slot and not slot_acquire(args.slot_wait):
        print(f"FAIL oneshot fleet slot busy for >{args.slot_wait}s — another fleet model call is running",
              file=sys.stderr)
        return 13
    try:
        try:
            doc = call(args.model, prompt, num_ctx, args.max_out_tokens, args.temperature, args.timeout)
        except urllib.error.HTTPError as e:
            detail = e.read().decode("utf-8", "replace")[:300]
            print(f"FAIL oneshot HTTP {e.code}: {detail}", file=sys.stderr)
            return 10
        except Exception as e:  # noqa: BLE001 - transport surface is broad
            print(f"FAIL oneshot transport: {e}", file=sys.stderr)
            return 10

        text = strip_reasoning((doc.get("message") or {}).get("content") or "")
        done = doc.get("done_reason")
        if not text:
            print("FAIL oneshot produced no answer (empty or planning-only output)", file=sys.stderr)
            return 11

        Path(args.out).write_text(text.rstrip() + "\n")
        pe = doc.get("prompt_eval_count")
        ev = doc.get("eval_count")
        secs = time.time() - t0
        print(
            f"PASS oneshot model={args.model} in={tokens}{' (capped)' if capped else ''} "
            f"ctx={num_ctx} out={ev} prompt_eval={pe} {secs:.1f}s"
        )
        if done == "length":
            print(
                f"FAIL oneshot hit the {args.max_out_tokens}-token output cap "
                f"(done_reason=length) — partial kept at {args.out}",
                file=sys.stderr,
            )
            return 12
        return 0
    finally:
        if use_slot:
            slot_release()


if __name__ == "__main__":
    sys.exit(main())
