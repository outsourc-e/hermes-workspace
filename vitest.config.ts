import { defineConfig } from "vitest/config";
import viteTsConfigPaths from "vite-tsconfig-paths";

export default defineConfig({
  plugins: [
    // Path aliases come from tsconfig `paths` (single source of truth).
    viteTsConfigPaths({ projects: ["./tsconfig.json"] }),
  ],
  test: {
    globals: true,
    environment: "jsdom",
    include: ["tests/**/*.{test,spec}.ts", "packages/**/*.{test,spec}.ts", "src/**/*.{test,spec}.{ts,tsx}"],
    exclude: ["**/node_modules/**", "twenty/**", "run/**"],
    browser: {
      enabled: false, // enable via --browser for live Nano on M2 Max: pnpm exec vitest run tests/live --browser.enabled --browser.name=chromium --browser.provider=playwright
      name: "chromium",
      provider: "playwright",
    },
    coverage: {
      provider: "v8",
      reportsDirectory: "./coverage",
      include: ["packages/ai-protect-*/src/**"],
      thresholds: {
        statements: 80,
        branches: 70,
        functions: 60,
        lines: 80,
      },
    },
    testTimeout: 10000,
  },
});
