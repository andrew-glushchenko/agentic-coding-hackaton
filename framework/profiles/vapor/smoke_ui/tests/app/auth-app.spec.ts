import { test, expect } from "@playwright/test";

// App-level auth smoke. The profile-shipped `_stack/auth.spec.ts`
// already proves the generic register / sign-in / error surface. This
// spec lives on top, exercising the app-specific authenticated shell:
// the nav surfaces the signed-in user, the rooms pane is ready to
// accept input, and sign-out returns to the unauthenticated view.
// Selectors are data-testid only.

const unique = () =>
  Date.now().toString(36) + Math.random().toString(36).slice(2, 6);

test("registered user lands on the app shell with username in nav and rooms pane ready", async ({
  page,
}) => {
  await page.goto("/");
  await page.getByTestId("auth-tab-register").click();

  const u = `u${unique()}`;
  await page.getByTestId("register-email").fill(`${u}@smoke.local`);
  await page.getByTestId("register-username").fill(u);
  await page.getByTestId("register-password").fill("Passw0rd!");
  const confirm = page.getByTestId("register-password-confirm");
  if (await confirm.count()) await confirm.fill("Passw0rd!");
  await page.getByTestId("register-submit").click();

  await expect(page.getByTestId("app-shell")).toBeVisible();
  await expect(page.getByTestId("nav-username")).toHaveText(u);
  await expect(page.getByTestId("create-room-name")).toBeVisible();
  await expect(page.getByTestId("rooms-list")).toBeVisible();
});

test("creating a public room surfaces it in the rooms list and opens its transcript", async ({
  page,
}) => {
  await page.goto("/");
  await page.getByTestId("auth-tab-register").click();

  const u = `u${unique()}`;
  await page.getByTestId("register-email").fill(`${u}@smoke.local`);
  await page.getByTestId("register-username").fill(u);
  await page.getByTestId("register-password").fill("Passw0rd!");
  const confirm = page.getByTestId("register-password-confirm");
  if (await confirm.count()) await confirm.fill("Passw0rd!");
  await page.getByTestId("register-submit").click();
  await expect(page.getByTestId("app-shell")).toBeVisible();

  const roomName = `Smoke-${unique()}`;
  await page.getByTestId("create-room-name").fill(roomName);
  await page.getByTestId("create-room-visibility").selectOption("public");
  await page.getByTestId("create-room-submit").click();

  await expect(
    page.getByTestId("rooms-list-item").filter({ hasText: roomName }),
  ).toBeVisible();
  await expect(page.getByTestId("room-title")).toHaveText(roomName);
  await expect(page.getByTestId("composer-input")).toBeVisible();
});

test("sign-out returns to the unauthenticated view and clears the app shell", async ({
  page,
}) => {
  await page.goto("/");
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
  await expect(page.getByTestId("app-shell")).toHaveCount(0);
});
