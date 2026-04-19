import { test, expect, request as playwrightRequest } from "@playwright/test";

// Stack-level auth flow coverage. Covers behaviors inherent to the Vapor
// profile's committed auth stack (JWT + register/sign-in/sign-out), not
// any particular app's features. App-specific flows belong in sibling
// spec files authored by the Implementer, not here.
//
// Selectors use the `data-testid` contract in
// framework/profiles/vapor/conventions.md §UI element tagging. No class
// names, framework-specific DOM, or internal-state inspection.
//
// Auth-absent skip guard: when the app under test ships no auth surface
// (i.e. `/api/auth/register` returns 404), the whole suite skips. This
// lets the profile's smoke harness stay green for specs that legitimately
// have no users, sessions, or sign-in flow.

let authAbsent = false;

test.beforeAll(async ({ baseURL }) => {
  const ctx = await playwrightRequest.newContext({ baseURL });
  try {
    const probe = await ctx.post("/api/auth/register", {
      data: { email: "", username: "", password: "" },
      failOnStatusCode: false,
    });
    authAbsent = probe.status() === 404;
  } catch {
    authAbsent = true;
  } finally {
    await ctx.dispose();
  }
});

test.beforeEach(() => {
  test.skip(authAbsent, "auth surface not present in this app");
});

const unique = () =>
  Date.now().toString(36) + Math.random().toString(36).slice(2, 6);

test("register → lands on authenticated app shell", async ({ page }) => {
  await page.goto("/");

  await page.getByTestId("auth-tab-register").click();

  const u = `u${unique()}`;
  await page.getByTestId("register-email").fill(`${u}@smoke.local`);
  await page.getByTestId("register-username").fill(u);
  await page.getByTestId("register-password").fill("Passw0rd!");
  const confirm = page.getByTestId("register-password-confirm");
  if (await confirm.count()) {
    await confirm.fill("Passw0rd!");
  }
  await page.getByTestId("register-submit").click();

  await expect(page.getByTestId("app-shell")).toBeVisible();
});

test("sign-in with valid credentials → app shell", async ({ page }) => {
  await page.goto("/");

  // Seed an account via register, then sign out, then sign back in.
  await page.getByTestId("auth-tab-register").click();
  const u = `u${unique()}`;
  await page.getByTestId("register-email").fill(`${u}@smoke.local`);
  await page.getByTestId("register-username").fill(u);
  await page.getByTestId("register-password").fill("Passw0rd!");
  const confirm = page.getByTestId("register-password-confirm");
  if (await confirm.count()) await confirm.fill("Passw0rd!");
  await page.getByTestId("register-submit").click();
  await expect(page.getByTestId("app-shell")).toBeVisible();

  await page.getByTestId("nav-sign-out").click();
  await expect(page.getByTestId("sign-in-submit")).toBeVisible();

  await page.getByTestId("sign-in-email").fill(`${u}@smoke.local`);
  await page.getByTestId("sign-in-password").fill("Passw0rd!");
  await page.getByTestId("sign-in-submit").click();
  await expect(page.getByTestId("app-shell")).toBeVisible();
});

test("sign-in with wrong password → error, no navigation", async ({ page }) => {
  await page.goto("/");

  await page.getByTestId("sign-in-email").fill("nosuch@smoke.local");
  await page.getByTestId("sign-in-password").fill("Wrongpass1!");
  await page.getByTestId("sign-in-submit").click();

  await expect(page.getByTestId("sign-in-error")).toBeVisible();
  await expect(page.getByTestId("app-shell")).toHaveCount(0);
});
