#!/usr/bin/env python3
"""mock-oneshot.py — hermetic stand-in for ops/bin/oneshot.py.

Copied to <tmp>/ops/bin/oneshot.py (scout battery) or selected via ONESHOT_BIN
(product-intel / chief-of-staff / fleet-health batteries) so the runner's real
retry loop, rc mapping and output validation are exercised without a model call.

The body is chosen from the prompt, so one double serves every agent contract:
  "MODE: DEEP"      -> 5-section product-intel report
  "MODE: LIGHT"     -> product-intel delta note
  "Fleet Health"    -> fleet-health note
  "Morning Brief"   -> chief-of-staff brief
  otherwise         -> competitor/partner/customer digest

Env flags (same names the old mock-hermes double used, so test lines stay put):
  MOCK_BAD=1              -> body with no required headings (rc 0)
  MOCK_FAIL=1             -> rc 10 (transport-class failure)
  MOCK_SLOW=1             -> sleeps MOCK_SLEEP seconds (default 60)
  MOCK_ONESHOT_RC=n       -> exit n without writing anything
  MOCK_ONESHOT_MODE=empty -> rc 11 (empty output)
"""
import datetime
import os
import sys
import time

args = sys.argv[1:]


def get(flag, default=None):
    return args[args.index(flag) + 1] if flag in args else default


out = get("--out")
prompt_file = get("--prompt-file")
if not out:
    print("mock-oneshot: no --out", file=sys.stderr)
    sys.exit(64)

mode = os.environ.get("MOCK_ONESHOT_MODE", "")
rc = os.environ.get("MOCK_ONESHOT_RC")

if os.environ.get("MOCK_SLOW") == "1":
    time.sleep(int(os.environ.get("MOCK_SLEEP", "60")))
if rc:
    sys.exit(int(rc))
if os.environ.get("MOCK_FAIL") == "1":
    sys.exit(10)
if mode == "empty":
    sys.exit(11)

today = datetime.date.today().isoformat()
prompt = ""
if prompt_file and os.path.exists(prompt_file):
    prompt = open(prompt_file, errors="replace").read()

if os.environ.get("MOCK_BAD") == "1":
    body = "I could not find anything useful in the supplied material.\n"
elif "MODE: DEEP" in prompt:
    body = f"""# Product Intel Report — {today}

## 1. Executive summary
- Mock delta: one target changed — https://example.test/1

## 2. Changes observed
### Protecto
- Mock change, one line — https://example.test/1

## 3. Needs decision
- None required by the mock — no source needed

## 4. What did we miss
- Everything else is unchanged in the mock

## 5. Sources
- https://example.test/1

## 6. Candidate targets
- MockCandidate — https://example.com/mockcandidate — competitor
"""
elif "MODE: LIGHT" in prompt:
    body = f"""## Product Intel Delta — {today}

### Changes
- Protecto: mock change — https://example.test/1

### Decisions
- none
"""
elif "Fleet Health" in prompt:
    body = f"""# Fleet Health — {today}

mock L2 synthesis for testing

## Health matrix
| Service | Status |
|---|---|
| gateway | PASS |
| dashboard | PASS |
| twenty | SKIP |
| buzz | SKIP |
| ollama | PASS |
| tailnet | PASS |
| primary | PASS |

## Night jobs
- competitor-scout: PASS

## Attention
- None — all green.

## Model residency
- gemma4:12b resident, 65536 ctx
- ternary-bonsai-2-27b:q2_0 loaded on demand
"""
elif "Morning Brief" in prompt:
    body = f"""# Morning Brief — {today}

## 1. AI Product Update & Outlook
- mock

## 2. Customers · Partners · Competition
- mock (no data)

## 3. Suggestions — New Customers & Partners
### New customers
- **Mock GmbH** — why now: fixture, angle: test
### New partners
- **Mock Partner** — why now: fixture, angle: test

## 4. Active Development Projects (GitHub)
- hermes-workspace: quiet

## 5. Agent Fleet Report
- competitor-scout: ✅ reported

## 6. Tech & Business Review
Mock tech paragraph. Mock business paragraph.
CoS learning note: fixtures keep tests honest.

## 7. Feature Proposals for Approval
### Proposal P1
Title: Mock proposal one
Repo: unassigned
Rationale: fixture
Issue body:
Mock issue body.
- [ ] acceptance

### Proposal P2
Title: Mock proposal two
Repo: unassigned
Rationale: fixture
Issue body:
Mock issue body.
- [ ] acceptance

### Proposal P3
Title: Mock proposal three
Repo: unassigned
Rationale: fixture
Issue body:
Mock issue body.
- [ ] acceptance
"""
elif os.environ.get("MOCK_CITE") == "1":
    # Grouped citation, the shape the real model produced on 2026-11-15.
    body = f"""## Competitor Digest — {today}

### Changes
- Acme Corp: announced something notable [1]
- Acme Corp: grouped citation [1, 2]

### Why it matters
- test fixture evidence [2]

### Watch next
- test fixture follow-up
"""
else:
    body = f"""## Competitor Digest — {today}

### Changes
- Acme Corp: announced something notable — https://example.test/1

### Why it matters
- test fixture evidence — https://example.test/1

### Watch next
- test fixture follow-up
"""

open(out, "w").write(body)
print("PASS oneshot mock")
sys.exit(0)
