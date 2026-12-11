#!/usr/bin/env bash
# model-ref-audit.sh — every model name this machine routes to must exist in
# `ollama list`, and every vision slot must point at a model that can see.
# Owner decision 2026-12-08: hard gate (cron-gate.sh + pre-night-check.sh).
#
# Why: after ternary-bonsai was deleted, the same dead name kept surfacing in
# new places over several days — global config, 15 profile configs, the :8555
# proxy, launchd setenv, dynamic-context, a test fixture. Each finding was
# reactive. This turns it into one query.
#
# Scope is decided by the config, not by guessing the name: a reference counts
# as local only when its own block says so (provider custom/ollama, or a
# loopback base_url). `gpt-4o-mini` in an OpenAI block is skipped, never failed.
#
# Exit: 0 = all local references resolve, 1 = at least one does not (or Ollama
# is unreachable — agents cannot run without a model either way).
set -u
OPS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
H="${HOME:-/Users/andreasnahrgang}"

python3 - "$OPS_DIR" "$H" <<'PYEOF'
import glob, json, os, re, sys, urllib.request

ops, home = sys.argv[1], sys.argv[2]
LOCAL_PROVIDERS = {"custom", "ollama", "openai-api", "llamacpp", "lmstudio"}

def api(path, payload=None):
    url = "http://127.0.0.1:11434" + path
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(url, data=data, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.load(r)

def norm(n):
    n = (n or "").strip().strip('"\'')
    return n[:-7] if n.endswith(":latest") else n

def is_local(provider, base_url):
    p = (provider or "").strip().lower()
    if p in LOCAL_PROVIDERS:
        return True
    if p:
        return False
    u = (base_url or "").lower()
    return any(h in u for h in ("127.0.0.1", "localhost", "[::1]"))

try:
    models = api("/api/tags").get("models", [])
except Exception as e:
    print(f"MODEL-AUDIT FAIL: Ollama unreachable ({e.__class__.__name__}) — no model to route to")
    sys.exit(1)
have = {norm(m["name"]) for m in models}
caps_cache = {}

def caps(name):
    if name not in caps_cache:
        try:
            caps_cache[name] = set((api("/api/show", {"model": name}).get("capabilities") or []))
        except Exception:
            caps_cache[name] = set()
    return caps_cache[name]

refs = []      # (where, name, required_caps, declared_local)
skipped = 0
warnings = []

def add(where, name, slot="", provider=None, base_url=None, declared=None):
    global skipped
    n = norm(name)
    if not n or n in ("null", "None") or "/" in n:
        skipped += 1          # remote provider ids (vendor/model) are out of scope
        return
    if declared is None:
        if not provider and not base_url:
            # bare `model: <name>` with no provider context: local by convention
            # in this config tree (profiles/ops, builder, sage, scribe do this).
            warnings.append(f"{where}: no provider/base_url, assumed local")
            declared = True
        else:
            declared = is_local(provider, base_url)
    if not declared:
        skipped += 1
        return
    need = {"vision"} if "vision" in (slot or "").split(".") else set()
    refs.append((where, n, need))

def yaml_refs(path):
    try:
        import yaml
        doc = yaml.safe_load(open(path)) or {}
    except Exception:
        return
    def walk(node, parts):
        if not isinstance(node, dict):
            return
        for k, v in node.items():
            if k in ("model", "default") and isinstance(v, str):
                add(f"{path}:{'.'.join(parts + [k])}", v, slot=".".join(parts),
                    provider=node.get("provider"), base_url=node.get("base_url"))
            elif isinstance(v, dict):
                walk(v, parts + [k])
    walk(doc, [])

cfg = os.path.join(home, ".hermes", "config.yaml")
if os.path.exists(cfg):
    yaml_refs(cfg)
for p in glob.glob(os.path.join(home, ".hermes", "profiles", "*", "config.yaml")):
    yaml_refs(p)

envf = os.path.join(ops, "config", "model.env")
if os.path.exists(envf):
    for line in open(envf):
        m = re.match(r"\s*(PRIMARY_MODEL_ID|FALLBACK_MODEL_ID)\s*=\s*(.+)", line)
        if m:
            add(f"{envf}:{m.group(1)}", m.group(2), declared=True)

for p in glob.glob(os.path.join(home, "Library", "LaunchAgents", "*.plist")):
    txt = open(p, errors="replace").read()
    if "OPENAI_COMPAT_MODEL" in txt:
        m = re.search(r"OPENAI_COMPAT_MODEL</key>\s*<string>([^<]+)</string>", txt)
        if m:
            add(f"{os.path.basename(p)}:OPENAI_COMPAT_MODEL", m.group(1), declared=True)

for p in glob.glob(os.path.join(home, "Modelfiles", "*")):
    if not os.path.isfile(p):
        continue
    for line in open(p, errors="replace"):
        m = re.match(r"\s*FROM\s+(\S+)", line, re.I)
        if m and not m.group(1).startswith(("/", ".", "$")):
            add(f"Modelfiles/{os.path.basename(p)}:FROM", m.group(1), declared=True)

bad = []
for where, n, need in refs:
    if n not in have:
        bad.append(f"{where} -> {n!r} not in ollama list")
        continue
    missing = need - caps(n)
    if missing:
        bad.append(f"{where} -> {n!r} lacks capability {sorted(missing)} (has {sorted(caps(n))})")

if bad:
    for b in bad:
        print(f"MODEL-AUDIT FAIL: {b}")
    for w in warnings:
        print(f"  warn: {w}")
    print(f"  known: {', '.join(sorted(have))}")
    sys.exit(1)
for w in warnings:
    print(f"  warn: {w}")
print(f"MODEL-AUDIT OK ({len(refs)} local references, {skipped} remote/foreign skipped, {len(have)} models installed)")
PYEOF
