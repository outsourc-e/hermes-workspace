import { defineConfig, devices } from "@playwright/test";

/**
 * Playwright for AI Protect.
 * - Uses Playwright's bundled Chromium by default (portable across machines).
 * - Opt in to an installed browser with E2E_CHANNEL=chrome or
 *   PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH=/path/to/browser (e.g. for Gemini Nano flags).
 * - The spec is gated behind AI_PROTECT_E2E; the webServer only boots when that is set.
 */
const e2eChannel = process.env.E2E_CHANNEL;
const e2eExecutablePath = process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH;

export default defineConfig({
  testDir: "tests/e2e",
  testMatch: "**/*.e2e.ts",
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 2 : 0,
  workers: process.env.CI ? 1 : undefined,
  reporter: [["list"], ["html", { open: "never" }]],
  use: {
    baseURL: "http://127.0.0.1:3001",
    trace: "on-first-retry",
    screenshot: "only-on-failure",
    ...(e2eChannel ? { channel: e2eChannel } : {}),
    launchOptions: {
      ...(e2eExecutablePath ? { executablePath: e2eExecutablePath } : {}),
      args: [
        "--enable-features=OptimizationGuideOnDeviceModel,PromptAPIForGeminiNano,PromptAPIForGeminiNanoMultilingual",
        "--disable-features=Translate",
        "--no-first-run",
        "--no-default-browser-check",
        // Uncomment to auto-load extension in e2e:
        // "--load-extension=apps/extension",
        // "--disable-extensions-except=apps/extension",
      ],
    },
  },
  projects: [
    {
      name: "chromium",
      use: { ...devices["Desktop Chrome"] },
    },
  ],
  // Keep in sync with the spec's AI_PROTECT_E2E gate so a no-op run never starts Vite.
  webServer: process.env.AI_PROTECT_E2E
    ? {
        command: "pnpm dev",
        url: "http://127.0.0.1:3001", // vite.config.ts default; server binds loopback only
        reuseExistingServer: true,
        timeout: 120_000,
      }
    : undefined,
});
