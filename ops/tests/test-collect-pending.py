#!/usr/bin/env python3
"""test-collect-pending.py — pending/commit semantics for ops/bin/collect.py.

The delta is a promise: a failed digest must not consume it. These checks are
pure logic against a temp SQLite store with the network stubbed out.

Usage: python3 ops/tests/test-collect-pending.py   (exit 0 = all pass)
"""
import os
import sys
import tempfile
from pathlib import Path

WS = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(WS / "ops" / "bin"))

tmp = tempfile.mkdtemp(prefix="collect-pending.")
os.environ["SNAPSHOT_DB"] = os.path.join(tmp, "snap.db")
import collect  # noqa: E402

PASS = FAIL = 0


def check(name, cond, detail=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print(f"PASS {name}")
    else:
        FAIL += 1
        print(f"FAIL {name} {detail}")


class Resp:
    def __init__(self, text):
        self.text = text

    def raise_for_status(self):
        pass


def page(v):
    body = "".join(f"<p>Paragraph {i} of version {v} with enough text to count.</p>"
                   for i in range(6))
    return Resp(f"<html><body><main>{body}</main></body></html>")


# ── pages: change stays pending until commit ────────────────────────────────
current = {"v": 1}
collect.requests.get = lambda *a, **k: page(current["v"])
c = collect.db()

lines, counts = collect.pages_lines("t", [("Acme", "https://acme.test")], 1200, c)
c.commit()
check("P01 first fetch is a baseline", counts["baseline"] == 1 and counts["changed"] == 0, counts)

current["v"] = 2
lines, counts = collect.pages_lines("t", [("Acme", "https://acme.test")], 1200, c)
c.commit()
check("P02 a real change is reported", counts["changed"] == 1, counts)

lines, counts = collect.pages_lines("t", [("Acme", "https://acme.test")], 1200, c)
c.commit()
check("P03 un-committed change is re-offered", counts["changed"] == 1, counts)

rc = collect.commit("t")
lines, counts = collect.pages_lines("t", [("Acme", "https://acme.test")], 1200, c)
c.commit()
check("P04 after commit the same fetch is unchanged", counts["unchanged"] == 1, counts)

# ── news: same contract ─────────────────────────────────────────────────────
item = {"date": "2026-11-15", "source": "Wire", "title": "Acme ships a thing", "url": "https://news.test/1"}
collect.gnews = lambda *a, **k: [item]

names = [("Acme", "")]
lines, counts = collect.news_lines("t", names, 7, 4, c)
c.commit()
check("P05 first news item is new", counts["new"] == 1, counts)
check("P06 news line uses [n] and no URL", lines and lines[1].startswith("- [1] ") and "https://" not in lines[1], lines)

lines, counts = collect.news_lines("t", names, 7, 4, c)
c.commit()
check("P07 un-committed news is re-offered", counts["new"] == 1, counts)

collect.commit("t")
lines, counts = collect.news_lines("t", names, 7, 4, c)
c.commit()
check("P08 after commit the same item is skipped", counts["new"] == 0, counts)

# ── refs sidecar ────────────────────────────────────────────────────────────
# A fresh item, because the one above is now committed (P08) and would not be
# offered again.
item2 = {"date": "2026-11-15", "source": "Wire",
         "title": "Acme ships another thing", "url": "https://news.test/2"}
collect.gnews = lambda *a, **k: [item2]
out = Path(tmp) / "delta.md"
collect.render("t", collect.news_lines("t", names, 7, 4, c), None, out)
refs = Path(str(out) + ".refs.json")
check("P09 refs sidecar exists for news", refs.exists())
import json  # noqa: E402
refs_map = json.load(open(refs)) if refs.exists() else {}
check("P10 refs map numbers to the stored URL and title",
      refs_map.get("1", {}).get("url") == "https://news.test/2"
      and refs_map.get("1", {}).get("title") == "Acme ships another thing", refs_map)

out2 = Path(tmp) / "delta2.md"
collect.render("t", None, collect.pages_lines("t", [("Acme", "https://acme.test")], 1200, c), out2)
check("P11 no news means no stale refs sidecar", not Path(str(out2) + ".refs.json").exists())

# ── redesign churn guard ────────────────────────────────────────────────────
def page_many(v, n=20):
    body = "".join(f"<p>Section {i} of release {v} with enough text to count.</p>"
                   for i in range(n))
    return Resp(f"<html><body><main>{body}</main></body></html>")


collect.requests.get = lambda *a, **k: page_many(1)
lines, counts = collect.pages_lines("t2", [("Big", "https://big.test")], 1200, c)
c.commit()
collect.requests.get = lambda *a, **k: page_many(2)
lines, counts = collect.pages_lines("t2", [("Big", "https://big.test")], 1200, c)
c.commit()
check("P12 a redesign is summarised, not dumped",
      counts["changed"] == 1 and any("page redesigned" in l for l in lines)
      and not any(l.startswith("  + Section") and "release 2" in l and l.count("Section") > 4 for l in lines),
      lines[:3])

print(f"\n== collect-pending: {PASS} passed, {FAIL} failed ==")
sys.exit(1 if FAIL else 0)
