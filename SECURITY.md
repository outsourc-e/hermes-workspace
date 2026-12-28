# Security Policy

## Reporting a Vulnerability

If you discover a security vulnerability in Hermes Workspace, please report it responsibly.

**Do NOT open a public GitHub issue for security vulnerabilities.**

Instead, report via [GitHub Security Advisories](https://github.com/outsourc-e/hermes-workspace/security/advisories) or DM [@ericousodev on X](https://x.com/ericousodev).

We will acknowledge your report within 48 hours and aim to provide a fix within 7 days for critical issues.

## Scope

- Hermes Workspace web application code
- API routes and Claude communication
- Authentication and session management
- Client-side data handling and rendering
- Exec approval and human-in-the-loop controls
- Browser proxy and screenshot endpoints

## Out of Scope

- Hermes Agent itself (report to the Hermes Agent project)
- Third-party dependencies (report to the respective maintainer)
- Social engineering attacks

## Security Measures

**Authentication**

- API routes enforce `isAuthenticated()` or `requireLocalOrAuth()` per handler,
  not via global middleware; some routes are public. Check the route handler
  for the effective check.
- When `HERMES_PASSWORD` is set, `isAuthenticated()` requires a valid session
  cookie. When it is unset, open data routes are allowed (the server binds
  loopback by default), while `requireLocalOrAuth()` accepts local peers only.
- Local peers are loopback (`127.0.0.1`, `::1`, `::ffff:127.0.0.1`,
  `localhost`), Tailscale `100.x.x.x`, and `10.x` / `192.168.x.x` LAN peers.
  Forwarded headers are honored only when `TRUST_PROXY=1`; unknown peers fail
  closed.
- Password verification uses `timingSafeEqual`; session tokens are random
  256-bit values with a 30-day TTL, stored in
  `~/.hermes/workspace-sessions.json` (0600). Cookies are `HttpOnly`,
  `SameSite=Strict`, `Path=/`, and `Secure` in production (`COOKIE_SECURE`
  overrides).

**Network**

- The dev server (`pnpm dev`) binds `127.0.0.1`; `node server-entry.js` and the
  Electron production server default to loopback. A non-loopback `HOST` is
  refused unless `HERMES_PASSWORD` (or legacy `CLAUDE_PASSWORD`) is set, or
  `HERMES_ALLOW_INSECURE_REMOTE=1` is explicitly set.
- The workspace server does not emit CORS headers; browser access is
  same-origin.
- In-memory sliding-window rate limits (keyed by client IP where available)
  apply to selected routes: login (5/min), `POST /api/files` (30/min), terminal
  input (6000/min), terminal stream (240/min), transcription (20/min), update
  actions (3/min), MCP hub search (60/min), and reservations (5/10 min). Limits
  are best-effort and reset on restart.

**Data & File Access**

- Path traversal prevention on all file and memory routes (`ensureWorkspacePath()`)
- `.md`-only restriction on memory write routes
- No API keys or secrets ever exposed to client-side code
- Claude tokens are server-side only
- Diagnostic output scrubbed of sensitive data

**Agent Safety**

- Conductor "Supervised mode" is a prompt-level instruction only; the
  workspace does not enforce an execution approval gate or modal.
- Skill install/search routes require authentication; this workspace does not
  scan or block skill code itself.

**Configuration**

- Environment files are gitignored
- Config endpoints redact credentials in responses
- Example configs use placeholder keys only
- `install.sh` pins the Nous installer release and verifies its SHA-256 before
  execution

## Security Audit Passes

### SEC-3 (2026-02-25)

- Completed full API audit for auth coverage; no new private route auth gaps found (`/api/config-get`, `/api/debug-analyze`, `/api/context-usage`, `/api/paths` verified authenticated).
- Added CSRF content-type enforcement (`requireJsonContentType`) to remaining POST handlers, including auth and terminal management endpoints.

## Supported Versions

| Version     | Supported              |
| ----------- | ---------------------- |
| v3.x (main) | ✅ Active              |
| v2.x        | ⚠️ Security fixes only |
| < v2.0      | ❌ Unsupported         |
