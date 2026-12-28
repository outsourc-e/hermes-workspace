import { expect, test } from '@playwright/test'

// Real functional E2E: open the app, type in the composer, send, and wait for
// an assistant response from a real LLM call.
// Runs only when explicitly staged: AI_PROTECT_E2E=1 pnpm test:e2e
const PROMPT = 'Reply with exactly: OK'

test('chat: send a message and render an assistant response', async ({
  page,
}) => {
  test.skip(!process.env.AI_PROTECT_E2E, 'e2e is opt-in via AI_PROTECT_E2E=1')
  test.setTimeout(300_000)

  // Fresh browser context would otherwise show onboarding and the tour.
  // Start on a clean new chat so message counts are deterministic.
  await page.addInitScript(() => {
    localStorage.setItem('hermes-onboarding-complete', 'true')
    localStorage.setItem('hermes-onboarding-completed', 'true')
    localStorage.setItem('hermes-last-session', 'new')
  })

  await page.goto('/', { waitUntil: 'domcontentloaded', timeout: 120_000 })

  const composer = page.getByPlaceholder(/Ask anything|Message\.\.\./)
  await expect(composer).toBeVisible({ timeout: 120_000 })

  const assistantBubbles = page.locator(
    '[data-chat-message-bubble="assistant"]',
  )
  const assistantCountBefore = await assistantBubbles.count()

  await composer.fill(PROMPT)
  const sendButton = page.locator('button[aria-label="Send message"]')
  await expect(sendButton).toBeVisible()
  await sendButton.click()

  await expect(
    page
      .locator('[data-chat-message-bubble="user"]')
      .filter({ hasText: PROMPT })
      .last(),
  ).toBeVisible({ timeout: 30_000 })

  // Wait for a new assistant bubble with non-empty text (real LLM call).
  await expect
    .poll(
      async () => {
        const count = await assistantBubbles.count()
        if (count <= assistantCountBefore) return false
        const text = (await assistantBubbles.last().innerText()).trim()
        return text.length > 0
      },
      { timeout: 120_000, intervals: [500, 1000, 2000] },
    )
    .toBe(true)

  const assistantText = (await assistantBubbles.last().innerText()).trim()
  expect(assistantText.length).toBeGreaterThan(0)
})
