#!/usr/bin/env python3
"""mock-collect.py — hermetic stand-in for ops/bin/collect.py in the batteries.

The real collector fetches Google News and live pages; the batteries must not
touch the network. test-scout-radar.sh / test-product-intel.sh copy this file
to <tmp>/ops/bin/collect.py, so the runner under test exercises its real code
path (arg parsing, DELTA parsing, no-change exit, rc mapping) with canned data.

Behaviour is driven by the same env flags the old mock-hermes used:
  MOCK_BAD=1        -> emit a DELTA with no items (still valid)
  MOCK_COLLECT=none -> "nothing new"
  MOCK_COLLECT_RC=n -> exit n (outage / target errors)
Default: one item per target, so the prompt contains every configured name.
"""
import os
import sys

args = sys.argv[1:]


def get(flag, default=None):
    return args[args.index(flag) + 1] if flag in args else default


# The runner promotes pending items only after a validated digest. There is
# nothing pending in the double, so acknowledge and move on.
if args and args[0] == "commit":
    print(f"COMMIT agent={get('--agent', '?')} news=0 pages=0")
    sys.exit(0)

mode = os.environ.get("MOCK_COLLECT", "new")
rc = os.environ.get("MOCK_COLLECT_RC")
out = get("--out")
if not out:
    print("mock-collect: no --out", file=sys.stderr)
    sys.exit(64)

# Mirror collect.py's rc=3 contract: a targets file with no usable lines.
for flag in ("--targets", "--names", "--urls"):
    path = get(flag)
    if path and os.path.exists(path):
        usable = [l for l in open(path) if l.strip() and not l.strip().startswith("#")]
        if not usable:
            print(f"FAIL no usable targets in {path}", file=sys.stderr)
            sys.exit(3)

if rc:
    sys.exit(int(rc))
if os.environ.get("MOCK_FAIL") == "1":
    sys.exit(10)

names = []
for flag in ("--names", "--targets"):
    path = get(flag)
    if path and os.path.exists(path):
        for line in open(path):
            line = line.strip()
            if line and not line.startswith("#"):
                names.append(line.split("|")[0].strip())

# `dossier`/`news` report new=, `pages` reports changed= — the runners key on
# the counter that belongs to their collector mode.
counter = "changed" if (args and args[0] == "pages") else "new"
zero = f"DELTA targets={len(names)} new=0 changed=0 baseline=0 unchanged=0 failed=0"
header = zero
body = ["# Delta — mock — test", "", header, ""]
if mode != "none" and names:
    header = ("DELTA targets=%d %s=%d baseline=0 unchanged=0 failed=0"
              % (len(names), counter, len(names)))
    if os.environ.get("MOCK_REFS") == "1":
        import json
        body = ["# Delta — mock — test", "", header, ""]
        refs = {}
        for i, name in enumerate(names, 1):
            body += [f"### {name}", f"- [{i}] 2026-11-14 | Example Wire | {name} announced something notable", ""]
            refs[str(i)] = {"url": f"https://news.test/{i}",
                            "title": f"{name} announced something notable",
                            "source": "Example Wire"}
        open(out, "w").write("\n".join(body).rstrip() + "\n")
        open(out + ".refs.json", "w").write(json.dumps(refs))
        print(header)
        sys.exit(0)
    body = ["# Delta — mock — test", "", header, ""]
    for i, name in enumerate(names, 1):
        body += [
            f"### {name}",
            f"- 2026-11-14 | Example Wire | {name} announced something notable | "
            f"https://example.test/{i}",
            "",
        ]
else:
    body.append("No new material this cycle — nothing to summarise.")

open(out, "w").write("\n".join(body).rstrip() + "\n")
print(header)
sys.exit(0)
