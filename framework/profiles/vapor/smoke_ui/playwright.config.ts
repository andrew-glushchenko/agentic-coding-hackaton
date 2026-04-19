import { defineConfig, devices } from "@playwright/test";

/**
 * UI smoke config shipped by the Vapor profile.
 * Kept intentionally small: one browser, strict timeouts, list reporter so
 * qa.py can parse ✘-prefixed failure lines.
 */
export default defineConfig({
  testDir: "./tests",
  fullyParallel: false,
  retries: 0,
  workers: 1,
  reporter: "list",
  timeout: 30_000,
  expect: { timeout: 5_000 },
  use: {
    baseURL: process.env.SMOKE_UI_BASE_URL ?? "http://localhost:8080",
    trace: "retain-on-failure",
    actionTimeout: 10_000,
    navigationTimeout: 15_000,
  },
  projects: [
    { name: "chromium", use: { ...devices["Desktop Chrome"] } },
  ],
});
