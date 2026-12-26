# Security Policy

## Reporting a Vulnerability

If you discover a security vulnerability in Hermes Workspace, please report it responsibly.

**Do not open a public GitHub issue for security vulnerabilities.** Public issues are for non-sensitive bugs only.

Preferred disclosure channels:

1. [GitHub Private Vulnerability Reporting / Security Advisories](https://github.com/outsourc-e/hermes-workspace/security/advisories/new)
2. Email: [security@buildingthefuture.io](mailto:security@buildingthefuture.io)

If GitHub reports that private vulnerability reporting is disabled, use the email address above and include enough detail for maintainers to reproduce the issue safely.

Maintainer action required: GitHub private vulnerability reporting is controlled in repository settings under **Settings → Code security and analysis → Private vulnerability reporting**. That setting must be enabled by a repository administrator; this policy file provides the public fallback channel but does not change the repository setting.

Please include:

- affected version, commit, or deployment mode
- reproduction steps or a proof-of-concept, if safe to share
- expected impact and affected data/systems
- any suggested remediation or mitigation

We will acknowledge your report within 48 hours and aim to provide a fix within 7 days for critical issues.

## Scope

- Hermes Workspace web application code
- API routes and Hermes communication
- Authentication and session management
- Client-side data handling and rendering
- Conductor supervised-mode prompt directives (advisory only)
- Preview-file and gateway proxy endpoints

## Out of Scope

- Hermes Agent itself (report to the Hermes Agent project)
- Third-party dependencies (report to the respective maintainer)
- Social engineering attacks

## Security Model

Hermes Workspace is a high-privilege local control plane (terminals, files,
agent control). It is loopback-first by default and fails closed when it cannot
identify the peer.

### Authentication — one switch: `HERMES_PASSWORD`

- API routes under `src/routes/api/` guard their handlers with
  `isAuthenticated()` or `requireLocalOrAuth()`, with a single exception:
  `POST /api/auth` (the login endpoint itself).
- When `HERMES_PASSWORD` is set, `isAuthenticated()` requires a valid
  `hermes-auth` session cookie. Password checks hash both inputs with SHA-256
  and compare with `timingSafeEqual`, add a 1 s delay on failure, and are rate
  limited to 5 attempts/minute per peer.
- When `HERMES_PASSWORD` is unset, `isAuthenticated()` returns `true` (open data
  routes for local-only use). Executing/starting routes (`/api/terminal-input`,
  `/api/terminal-stream`, `/api/terminal-resize`, `/api/terminal-close`,
  `/api/session-send`, `/api/start-hermes`, `/api/start-all`, `/api/memory`,
  `/api/ping`) and the `/api/files` delete action use `requireLocalOrAuth()`,
  which then allows only local peers.
- "Local peer" (`isLocalRequest()`) means loopback (`127.0.0.1`, `::1`,
  `::ffff:127.0.0.1`, `localhost`), Tailscale `100.x.x.x`, or `10.x` /
  `192.168.x.x`. `x-forwarded-for` / `x-real-ip` are honored only when
  `TRUST_PROXY=1`; otherwise a client could spoof local classification.
- Peer resolution fails closed: `getRequestIp()` and `getClientIp()` return
  `null` when the socket peer is unknown (the Node entry attaches
  `remoteAddress`). Callers reject unknown peers — 401 on guarded routes, 429
  on rate-limited routes — and never fall into one shared global bucket.
- Session tokens: 32 random bytes, 30-day TTL, stored in
  `~/.hermes/workspace-sessions.json` (file mode 0600, directory 0700).
  Cookies are `HttpOnly`, `SameSite=Strict`, `Path=/`, and `Secure` in
  production (`COOKIE_SECURE=0|1` overrides).

### Network

- Loopback first: `pnpm dev` binds `127.0.0.1:3001`; `node server-entry.js`
  defaults to `HOST=127.0.0.1` port `3000`; Docker Compose publishes
  `127.0.0.1:3000` and `127.0.0.1:8642`.
- Inside Docker Compose the agent binds `0.0.0.0` by default
  (`API_SERVER_HOST`) so the workspace container can reach it over the compose
  network; `127.0.0.1` there would be the agent container's own loopback and
  is unreachable from siblings (verified 2026-12-26). The host boundary stays
  the loopback-pinned publish plus `API_SERVER_KEY`.
- Fail-closed startup guard (`server-entry.js`): refuses to listen on a
  non-loopback `HOST` unless `HERMES_PASSWORD` is set (explicit bypass:
  `HERMES_ALLOW_INSECURE_REMOTE=1`, not recommended).
- No CORS headers are emitted (`Access-Control-Allow-Origin` is absent); the
  API is same-origin only.
- Per-peer in-memory sliding-window rate limits (keyed by peer IP): login
  5/min, `/api/files` POST 30/min, `/api/terminal-stream` 10/min,
  `/api/terminal-input` 600/min per IP+session.
- State-changing requests without a JSON `Content-Type` are rejected with 415
  (`requireJsonContentType`) on the routes that call it (auth, terminal,
  memory writes, files JSON actions, session sends, and others).

### Data & File Access

- `/api/files` resolves every path with `ensureWorkspacePath()` — `path.resolve`
  plus a `path.relative` containment check (not a string-prefix check).
- Uploads strip client-controlled path components from multipart filenames
  (`path.basename`) and reject empty/`.`/`..` names with 400; delete refuses
  empty/`.`/`..` targets with 400 and never falls back to `rm -rf` when `trash`
  fails (returns 500).
- Memory writes are `.md`-only, reject absolute/traversal paths, and verify
  containment under the memory root (400 on violation).
- `/api/preview-file` serves only allowlisted prefixes, caps at 5 MB, and adds
  `Content-Security-Policy: sandbox`, `X-Content-Type-Options: nosniff`,
  `Referrer-Policy: no-referrer`, and `Cache-Control: no-store`.
- OAuth token routes require auth, write `auth.json` with mode 0600, and do
  not echo the access token back to the client.
- Secret values stay server-side: `HERMES_API_TOKEN` is read only in server
  modules and is not returned by `/api/hermes-config`, whose provider status
  masks key values with `maskKey()`.

### Agent Safety

- **Supervised mode is a prompt-level directive only.** When enabled for a
  Conductor mission, the spawn prompt appends "Supervised mode is enabled.
  Require approval before each task." There is no approval gate, approval
  store, or approval modal in the application.
- Skill install/search routes require auth and proxy to the gateway; this
  codebase does not scan or gate skills itself.

### Configuration

- Environment files (`.env`, `.env.*`) are gitignored; only `.env.example` is
  tracked.
- Example configs use placeholder values only.

## Security Audit Passes

### 2026-12-25 — fail-closed auth, upload traversal, network exposure sweep

- Auth: `getRequestIp` / `isLocalRequest` / `getClientIp` fail closed on an
  unknown peer; `verifyPassword` compares SHA-256 digests with
  `timingSafeEqual`; terminal/session/start routes uniformly use
  `requireLocalOrAuth`; OAuth device-code and poll-token are guarded;
  `auth.json` is written 0600; token echo removed.
- Files: upload filename basename + invalid-name 400; delete rejects
  root/relative targets; `trash` failure returns 500 instead of `rm -rf`.
- Network: vite dev server and the uvicorn fallback bind `127.0.0.1`; Docker
  Compose publishes host ports on loopback; `install.sh` pins `hermes-agent`
  v1.1.1 with installer SHA-256 verification; `docker/agent/Dockerfile` pins
  the same ref.
- Preview: `/api/preview-file` adds `Content-Security-Policy: sandbox` and
  `X-Content-Type-Options: nosniff`.
- Removed: `/api/events` SSE route, dead approvals store, and 2 s approval
  polling.

### 2026-12-26 — Docker agent binding fix (verified empirically)

- `docker-compose.yml` now defaults `API_SERVER_HOST` to `0.0.0.0` inside the
  agent container. Under the old `127.0.0.1` default the agent reported
  healthy (its own-loopback healthcheck passed) while the workspace
  container got `connection refused` over the compose network — a
  quickstart-breaking bug. Post-fix sibling `curl http://hermes-agent:8642/health`
  returns 200.

## Supported Versions

| Version     | Supported              |
| ----------- | ---------------------- |
| v3.x (main) | ✅ Active              |
| v2.x        | ⚠️ Security fixes only |
| < v2.0      | ❌ Unsupported         |
