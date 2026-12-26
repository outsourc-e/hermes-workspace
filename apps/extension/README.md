# AI Protect Chrome Extension (MV3)

Build with `pnpm extension:build` (root) or `pnpm build` here; esbuild bundles
`src/` and rewrites `manifest.json` into `dist/` (gitignored).
Load unpacked in Chrome from `apps/extension/dist` at `chrome://extensions`
(Developer mode → Load unpacked).
`pnpm typecheck` at the repo root covers this package via the root tsconfig.
