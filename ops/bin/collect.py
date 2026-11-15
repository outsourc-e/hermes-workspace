#!/usr/bin/env python3
"""collect.py — deterministic collectors for the scheduled fleet.

The model is no longer allowed to fetch the web or read the knowledge base. This
script does that work in Python and emits a **bounded delta dossier**: only the
material that is new since the previous run (~1-3K tokens instead of 100K+).

Modes:

  news     One Google News RSS query per target (last N days), deduped against a
           local store by link, filtered to headlines that actually contain the
           target name. First run seeds the store and reports new=0.
  pages    Fetch each target URL, extract readable text, diff against the stored
           snapshot; emit only added/changed paragraphs, capped per target.
           First fetch stores a baseline and reports changed=0.
  dossier  Both, merged into one file with one machine-readable DELTA line.
  status   What the store knows.

Store: ops/state/snapshots.db (SQLite). Exit: 0 ok (including "nothing new"),
3 no usable targets, 10 collector failure.

Usage:
  collect.py dossier --agent NAME [--names FILE] [--urls FILE] --out FILE
  collect.py news    --agent NAME --targets FILE --out FILE
  collect.py pages   --agent NAME --targets FILE --out FILE
  collect.py status
"""
from __future__ import annotations

import argparse
import datetime as dt
import difflib
import hashlib
import json
import os
import re
import sqlite3
import sys
import time
import xml.etree.ElementTree as ET
from html.parser import HTMLParser
from pathlib import Path

import requests

OPS_DIR = Path(__file__).resolve().parent.parent
STORE = Path(os.environ.get("SNAPSHOT_DB", OPS_DIR / "state" / "snapshots.db"))
GNEWS = "https://news.google.com/rss/search"
UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/120.0 Safari/537.36")
MAX_TARGETS = int(os.environ.get("COLLECT_MAX_TARGETS", "25"))


# ── store ────────────────────────────────────────────────────────────────────
def db() -> sqlite3.Connection:
    STORE.parent.mkdir(parents=True, exist_ok=True)
    c = sqlite3.connect(STORE)
    c.execute("PRAGMA journal_mode=WAL")
    c.execute(
        """CREATE TABLE IF NOT EXISTS seen(
             agent TEXT NOT NULL, target TEXT NOT NULL, key TEXT NOT NULL,
             title TEXT, url TEXT, seen_at INTEGER NOT NULL,
             committed INTEGER NOT NULL DEFAULT 1,
             PRIMARY KEY(agent, target, key))"""
    )
    # Migration for stores created before pending/commit existed: everything
    # already in `seen` was delivered, so the default keeps history quiet.
    cols = {r[1] for r in c.execute("PRAGMA table_info(seen)")}
    if "committed" not in cols:
        c.execute("ALTER TABLE seen ADD COLUMN committed INTEGER NOT NULL DEFAULT 1")
    c.execute(
        """CREATE TABLE IF NOT EXISTS pages(
             agent TEXT NOT NULL, target TEXT NOT NULL, url TEXT,
             hash TEXT, text TEXT, fetched_at INTEGER NOT NULL,
             PRIMARY KEY(agent, target))"""
    )
    # A fetch is a *proposal*: the runner commits it only after a digest was
    # produced. Before this, a failed writer still advanced the snapshot and
    # the next run reported "unchanged" — the change was lost silently.
    c.execute(
        """CREATE TABLE IF NOT EXISTS pages_pending(
             agent TEXT NOT NULL, target TEXT NOT NULL, url TEXT,
             hash TEXT, text TEXT, fetched_at INTEGER NOT NULL,
             PRIMARY KEY(agent, target))"""
    )
    return c


def digest(s: str) -> str:
    return hashlib.sha256(s.encode("utf-8", "replace")).hexdigest()[:16]


def parse_targets(path: Path, with_url: bool) -> list[tuple[str, str]]:
    out: list[tuple[str, str]] = []
    if not path or not path.exists():
        return out
    for raw in path.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if with_url:
            parts = [p.strip() for p in line.split("|")]
            if len(parts) < 2 or not parts[1].startswith("http"):
                continue
            out.append((parts[0], parts[1]))
        else:
            out.append((line.split("|")[0].strip(), ""))
    return out[:MAX_TARGETS]


# ── news ─────────────────────────────────────────────────────────────────────
def gnews(query: str, limit: int) -> list[dict]:
    r = requests.get(
        GNEWS,
        params={"q": query, "hl": "en-US", "gl": "US", "ceid": "US:en"},
        headers={"User-Agent": UA},
        timeout=20,
    )
    r.raise_for_status()
    items = []
    for it in ET.fromstring(r.content).findall(".//item")[: limit * 3]:
        title = (it.findtext("title") or "").strip()
        link = (it.findtext("link") or "").strip()
        date = (it.findtext("pubDate") or "").strip()
        source = (it.findtext("source") or "").strip() or "?"
        if not title or not link:
            continue
        try:
            when = dt.datetime.strptime(date[:16], "%a, %d %b %Y").date().isoformat()
        except Exception:
            when = date[:16] or "?"
        items.append({"title": title, "url": link, "date": when, "source": source})
    return items


def relevant(target: str, title: str) -> bool:
    """Google News matches loosely: a query for "Harmonic Security" also returns
    Harmonic Inc. stock quotes. Require every significant token of the target
    name in the headline. This is the significance filter that used to cost the
    model its first three turns."""
    words = [w.lower() for w in re.findall(r"[A-Za-z0-9]{3,}", target)]
    if not words:
        return False
    t = title.lower()
    return all(w in t for w in words)


def news_lines(agent: str, names: list[tuple[str, str]], days: int, per: int,
               c: sqlite3.Connection, relevance: bool = True) -> tuple[list[str], dict]:
    lines: list[str] = []
    counts = {"targets": len(names), "new": 0, "failed": 0}
    for name, _ in names:
        try:
            items = gnews(f'"{name}" when:{days}d', per * 3)
        except Exception as e:  # noqa: BLE001
            counts["failed"] += 1
            lines.append(f"- {name}: (news source unavailable: {type(e).__name__})")
            continue
        fresh = []
        for it in items:
            if relevance and not relevant(name, it["title"]):
                continue
            key = digest(it["url"])
            row = c.execute(
                "SELECT committed FROM seen WHERE agent=? AND target=? AND key=?",
                (agent, name, key),
            ).fetchone()
            if row and row[0]:
                continue          # already delivered in a completed digest
            if row is None:
                c.execute(
                    "INSERT OR IGNORE INTO seen(agent,target,key,title,url,seen_at,committed) "
                    "VALUES(?,?,?,?,?,?,0)",
                    (agent, name, key, it["title"][:200], it["url"], int(time.time())),
                )
            # Pending rows (row and not row[0]) are re-offered: the previous
            # run collected them but never produced a digest.
            fresh.append(it)
            if len(fresh) >= per:
                break
        counts["new"] += len(fresh)
        if fresh:
            lines.append(f"### {name}")
            refs = counts.setdefault("refs", {})
            for it in fresh:
                title = re.sub(r"\s+-\s+[^-]+$", "", it["title"])[:160]
                idx = len(refs) + 1
                refs[idx] = {"url": it["url"], "title": it["title"],
                             "source": it["source"]}
                # No URL in the line. Google News links are ~400-char redirect
                # blobs; eight of them overran a 900-token output cap and made
                # customer-watcher fail twice (2026-11-15). The model cites [n]
                # and the runner expands it from <out>.refs.json after the call.
                lines.append(f"- [{idx}] {it['date']} | {it['source'][:40]} | {title}")
        time.sleep(0.3)
    return lines, counts


# ── pages ────────────────────────────────────────────────────────────────────
# Stdlib only, on purpose. The fleet runs under launchd with a minimal PATH,
# where `python3` resolves to the hermes venv — which has `requests` but NOT
# bs4. A lazy `from bs4 import ...` inside the fetch try-block turned every
# page into "(fetch failed: ModuleNotFoundError)" and silently reported
# failed=3 / new=0, i.e. a collector outage looked like "nothing changed".
# html.parser is slower and blunter, and it always exists.
_JUNK = re.compile(
    r"(?i)(accept all|cookie|subscribe to our newsletter|privacy policy|"
    r"terms of service|all rights reserved|sign in|log in|follow us|"
    r"^\W*(skip to|menu|search)\W*$)"
)


class _Extract(HTMLParser):
    """Collect visible text, preferring <main>/<article> when present."""

    SKIP = {"script", "style", "noscript", "svg", "nav", "header", "footer",
            "aside", "form", "iframe", "template"}
    BLOCK = {"p", "div", "br", "li", "tr", "td", "th", "section", "article",
             "main", "table", "ul", "ol", "pre", "blockquote", "h1", "h2",
             "h3", "h4", "h5", "h6", "dd", "dt", "figcaption"}

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.skip = 0
        self.main_depth = 0
        self.main_parts: list[str] = []
        self.all_parts: list[str] = []
        self.title = ""
        self._in_title = False

    def handle_starttag(self, tag, attrs):
        if tag in self.SKIP:
            self.skip += 1
            return
        if tag in ("main", "article"):
            self.main_depth += 1
        if tag == "title":
            self._in_title = True
        if tag in self.BLOCK:
            self.all_parts.append("\n")
            if self.main_depth:
                self.main_parts.append("\n")

    def handle_startendtag(self, tag, attrs):
        if tag in self.BLOCK:
            self.all_parts.append("\n")
            if self.main_depth:
                self.main_parts.append("\n")

    def handle_endtag(self, tag):
        if tag in self.SKIP:
            if self.skip:
                self.skip -= 1
            return
        if tag in ("main", "article") and self.main_depth:
            self.main_depth -= 1
        if tag == "title":
            self._in_title = False
        if tag in self.BLOCK:
            self.all_parts.append("\n")
            if self.main_depth:
                self.main_parts.append("\n")

    def handle_data(self, data):
        if self._in_title:
            self.title += data
            return
        if self.skip:
            return
        self.all_parts.append(data)
        if self.main_depth:
            self.main_parts.append(data)


def _clean(parts: list[str]) -> str:
    text = re.sub(r"[ \t]+", " ", "".join(parts))
    lines = [ln.strip() for ln in text.splitlines() if len(ln.strip()) > 2]
    return "\n".join(ln for ln in lines if not _JUNK.search(ln))


def extract_text(html: str) -> tuple[str, str]:
    p = _Extract()
    try:
        p.feed(html)
        p.close()
    except Exception:  # noqa: BLE001 - malformed HTML must not fail a target
        pass
    main_text = _clean(p.main_parts)
    # Fall back to the whole document when the page has no real main/article
    # body (many marketing sites have an empty wrapper around the content).
    text = main_text if len(main_text) > 200 else _clean(p.all_parts)
    return p.title.strip()[:160], text


def paragraphs(text: str) -> list[str]:
    return [p.strip() for p in text.splitlines() if len(p.strip()) > 30]


def pages_lines(agent: str, targets: list[tuple[str, str]], per_chars: int,
                c: sqlite3.Connection) -> tuple[list[str], dict]:
    lines: list[str] = []
    counts = {"targets": len(targets), "changed": 0, "baseline": 0,
              "unchanged": 0, "failed": 0}
    for name, url in targets:
        try:
            r = requests.get(url, headers={"User-Agent": UA}, timeout=20)
            r.raise_for_status()
            _title, text = extract_text(r.text)
        except Exception as e:  # noqa: BLE001
            counts["failed"] += 1
            lines.append(f"- {name}: (fetch failed: {type(e).__name__})")
            continue
        h = digest(text)
        row = c.execute("SELECT hash, text FROM pages WHERE agent=? AND target=?",
                        (agent, name)).fetchone()
        if row and row[0] == h:
            counts["unchanged"] += 1
            continue
        if row is None:
            # A baseline carries no intelligence: it is the "comparison starts
            # next run" marker. Commit it now, or a run that never produced a
            # digest would re-baseline the same page forever.
            counts["baseline"] += 1
            lines.append(f"- {name}: baseline captured ({len(text)} chars) — comparison starts next run")
            c.execute(
                "INSERT INTO pages(agent,target,url,hash,text,fetched_at) VALUES(?,?,?,?,?,?) "
                "ON CONFLICT(agent,target) DO UPDATE SET url=excluded.url, hash=excluded.hash, "
                "text=excluded.text, fetched_at=excluded.fetched_at",
                (agent, name, url, h, text, int(time.time())),
            )
            time.sleep(0.25)
            continue
        else:
            counts["changed"] += 1
            old, new = paragraphs(row[1] or ""), paragraphs(text)
            sm = difflib.SequenceMatcher(a=old, b=new, autojunk=False)
            added: list[str] = []
            removed: list[str] = []
            for op, i1, i2, j1, j2 in sm.get_opcodes():
                if op in ("insert", "replace"):
                    added.extend(new[j1:j2])
                if op in ("delete", "replace"):
                    removed.extend(old[i1:i2])
            # Report both directions: a dropped feature or a removed price is
            # intelligence too, and a shrink-only change used to produce an
            # empty block ("changed, but no paragraph survived filtering").
            parts: list[str] = []
            if added:
                parts.append("\n".join(f"  + {p[:400]}" for p in added[:15]))
            if removed:
                parts.append("\n".join(f"  - {p[:400]}" for p in removed[:15]))
            block = "\n".join(parts)[:per_chars]
            # A redesign replaces nearly every paragraph. Reporting all of it
            # is expensive (prompt + output cap) and carries little signal, so
            # say "redesigned" and keep a few examples. Threshold: a page with
            # at least 8 paragraphs losing/adding more than 60 % of them.
            churn = len(added) + len(removed)
            if len(old) >= 8 and churn > max(10, int(len(old) * 1.2)):
                sample = "\n".join(f"  + {p[:200]}" for p in added[:3])
                lines.append(f"### {name} — {url}")
                lines.append(
                    f"  - page redesigned: {len(added)} added / {len(removed)} removed "
                    f"paragraphs (was {len(old)}) — diff suppressed, treat as a new baseline"
                )
                if sample:
                    lines.append(sample)
            else:
                lines.append(f"### {name} — {url}")
                lines.append(block or "  - (html changed, but no paragraph over 30 chars differed)")
        c.execute(
            "INSERT INTO pages_pending(agent,target,url,hash,text,fetched_at) VALUES(?,?,?,?,?,?) "
            "ON CONFLICT(agent,target) DO UPDATE SET url=excluded.url, hash=excluded.hash, "
            "text=excluded.text, fetched_at=excluded.fetched_at",
            (agent, name, url, h, text, int(time.time())),
        )
        time.sleep(0.25)
    return lines, counts


# ── rendering ────────────────────────────────────────────────────────────────
def render(agent: str, news: tuple[list[str], dict] | None,
           pages: tuple[list[str], dict] | None, out: Path) -> int:
    today = dt.date.today().isoformat()
    body: list[str] = [f"# Delta — {agent} — {today}", ""]
    parts = []
    if news:
        parts.append(f"new={news[1]['new']}")
    if pages:
        parts.append(f"changed={pages[1]['changed']}")
    totals = {
        "targets": (news[1]["targets"] if news else 0) + (pages[1]["targets"] if pages else 0),
        "failed": (news[1]["failed"] if news else 0) + (pages[1]["failed"] if pages else 0),
        "baseline": pages[1]["baseline"] if pages else 0,
        "unchanged": pages[1]["unchanged"] if pages else 0,
    }
    header = f"DELTA targets={totals['targets']} " + " ".join(parts) + \
             f" baseline={totals['baseline']} unchanged={totals['unchanged']} failed={totals['failed']}"
    new_total = (news[1]["new"] if news else 0) + (pages[1]["changed"] if pages else 0)
    body.append(header)
    body.append("")
    if news and news[0]:
        body.append("## News")
        if news[1].get("refs"):
            body.append("News items are numbered. Cite one as [n]; never copy a news URL.")
        body.extend(news[0])
        body.append("")
    if pages and pages[0]:
        body.append("## Site changes")
        body.extend(pages[0])
        body.append("")
    if new_total == 0:
        body.append("No new material this cycle — nothing to summarise." if totals["baseline"] == 0
                    else "Baseline stored — comparison starts next run.")
    # A total outage must not look like "nothing changed". 2026-11-14: a missing
    # bs4 inside the venv made every page fetch fail, and the runner announced
    # "PASS … no new material, 0 model calls" for a run that collected nothing.
    total_outage = totals["targets"] > 0 and totals["failed"] == totals["targets"]
    if total_outage:
        body.append("")
        body.append(f"COLLECTOR OUTAGE: every one of the {totals['targets']} targets failed.")
    out.write_text("\n".join(body).rstrip() + "\n")
    # Sidecar for [n] expansion. Always written (or removed), so a stale map
    # from an earlier run cannot rewrite this run's citations.
    refs = (news[1].get("refs") if news else None) or {}
    refs_path = Path(str(out) + ".refs.json")
    if refs:
        refs_path.write_text(json.dumps({str(k): v for k, v in refs.items()},
                                        ensure_ascii=False))
    else:
        refs_path.unlink(missing_ok=True)
    print(header)
    return 10 if total_outage else 0


def status() -> int:
    c = db()
    rows = c.execute("SELECT agent, COUNT(*) items, MAX(seen_at) last FROM seen GROUP BY agent ORDER BY agent").fetchall()
    pages = c.execute("SELECT agent, COUNT(*) n, MAX(fetched_at) last FROM pages GROUP BY agent ORDER BY agent").fetchall()
    print(f"store: {STORE}")
    print("news:")
    for a, n, last in rows:
        print(f"  {a:22} {n:5} items  last {dt.datetime.fromtimestamp(last or 0):%Y-%m-%d %H:%M}")
    print("pages:")
    for a, n, last in pages:
        print(f"  {a:22} {n:5} pages  last {dt.datetime.fromtimestamp(last or 0):%Y-%m-%d %H:%M}")
    c.close()
    return 0


def commit(agent: str) -> int:
    """Promote this run's pending items to delivered.

    Called by the runner only after the digest passed validation. A failed or
    killed writer therefore leaves the delta intact for the next run.
    """
    c = db()
    news_n = c.execute(
        "UPDATE seen SET committed=1 WHERE agent=? AND committed=0", (agent,)
    ).rowcount
    rows = c.execute(
        "SELECT target,url,hash,text,fetched_at FROM pages_pending WHERE agent=?",
        (agent,),
    ).fetchall()
    for target, url, h, text, fetched in rows:
        c.execute(
            "INSERT INTO pages(agent,target,url,hash,text,fetched_at) VALUES(?,?,?,?,?,?) "
            "ON CONFLICT(agent,target) DO UPDATE SET url=excluded.url, hash=excluded.hash, "
            "text=excluded.text, fetched_at=excluded.fetched_at",
            (agent, target, url, h, text, fetched),
        )
    c.execute("DELETE FROM pages_pending WHERE agent=?", (agent,))
    c.commit()
    c.close()
    print(f"COMMIT agent={agent} news={news_n} pages={len(rows)}")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="mode", required=True)
    for mode in ("dossier", "news", "pages"):
        p = sub.add_parser(mode)
        p.add_argument("--agent", required=True)
        p.add_argument("--out", required=True)
        if mode == "dossier":
            p.add_argument("--names")
            p.add_argument("--urls")
        else:
            p.add_argument("--targets", required=True)
        p.add_argument("--days", type=int, default=7)
        p.add_argument("--per-target", type=int, default=4)
        # A topic ("shadow AI") is not a company name: requiring every token in
        # the headline would drop real hits. Dedupe alone is enough there.
        p.add_argument("--no-relevance", action="store_true")
        p.add_argument("--per-target-chars", type=int, default=1200)
    p = sub.add_parser("commit")
    p.add_argument("--agent", required=True)
    sub.add_parser("status")
    args = ap.parse_args()

    if args.mode == "status":
        return status()
    if args.mode == "commit":
        return commit(args.agent)

    out = Path(args.out)
    c = db()
    try:
        if args.mode == "news":
            names = parse_targets(Path(args.targets), with_url=False)
            if not names:
                print(f"FAIL no usable targets in {args.targets}", file=sys.stderr)
                return 3
            rc = render(args.agent, news_lines(args.agent, names, args.days, args.per_target,
                                               c, not args.no_relevance), None, out)
        elif args.mode == "pages":
            urls = parse_targets(Path(args.targets), with_url=True)
            if not urls:
                print(f"FAIL no usable URL targets in {args.targets}", file=sys.stderr)
                return 3
            rc = render(args.agent, None, pages_lines(args.agent, urls, args.per_target_chars, c), out)
        else:
            names = parse_targets(Path(args.names), with_url=False) if args.names else []
            urls = parse_targets(Path(args.urls), with_url=True) if args.urls else []
            if not names and not urls:
                print("FAIL dossier needs --names and/or --urls with content", file=sys.stderr)
                return 3
            n = (news_lines(args.agent, names, args.days, args.per_target,
                            c, not args.no_relevance) if names else None)
            p = pages_lines(args.agent, urls, args.per_target_chars, c) if urls else None
            rc = render(args.agent, n, p, out)
        c.commit()
        return rc
    except Exception as e:  # noqa: BLE001
        out.write_text(f"DELTA targets=0 new=0 changed=0 failed=1\ncollector error: {type(e).__name__}: {e}\n")
        print(f"FAIL collect.py {args.mode}: {type(e).__name__}: {e}", file=sys.stderr)
        return 10
    finally:
        c.close()


if __name__ == "__main__":
    sys.exit(main())
