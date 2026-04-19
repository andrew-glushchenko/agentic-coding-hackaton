import { test, expect, request as playwrightRequest } from "@playwright/test";

// App-specific UI smoke for the chat client. Covers AC-45 (scroll
// pinning on new messages) and AC-46 (multi-line composer with
// Shift+Enter). Selectors are data-testid only per
// framework/profiles/vapor/conventions.md §UI element tagging.
//
// Fixture strategy: register + create-room + seed messages via the
// HTTP API, then drive the browser through the signed-in UI. Seeding
// via API keeps test runtime well under the 30s per-test timeout
// declared in playwright.config.ts, while still exercising the SPA's
// load + render + WS append paths end-to-end.

const unique = () =>
  Date.now().toString(36) + Math.random().toString(36).slice(2, 6);

async function provisionUserAndRoom(baseURL: string | undefined, roomName: string) {
  const ctx = await playwrightRequest.newContext({ baseURL });
  const u = `u${unique()}`;
  const email = `${u}@smoke.local`;
  const password = "Passw0rd!";
  const reg = await ctx.post("/api/auth/register", {
    data: { email, username: u, password },
  });
  expect(reg.ok()).toBeTruthy();
  const signIn = await ctx.post("/api/auth/sign-in", {
    data: { email, password },
  });
  expect(signIn.ok()).toBeTruthy();
  const { accessToken } = (await signIn.json()) as { accessToken: string };
  const room = await ctx.post("/api/rooms", {
    data: { name: roomName, visibility: "public" },
    headers: { Authorization: `Bearer ${accessToken}` },
  });
  expect(room.ok()).toBeTruthy();
  const { roomId } = (await room.json()) as { roomId: string };
  return { ctx, email, password, accessToken, roomId };
}

async function postMessage(
  ctx: Awaited<ReturnType<typeof playwrightRequest.newContext>>,
  accessToken: string,
  roomId: string,
  body: string,
) {
  const res = await ctx.post(`/api/rooms/${roomId}/messages`, {
    data: { body },
    headers: { Authorization: `Bearer ${accessToken}` },
  });
  expect(res.ok()).toBeTruthy();
}

async function signInViaUI(page, email: string, password: string) {
  await page.goto("/");
  await page.getByTestId("sign-in-email").fill(email);
  await page.getByTestId("sign-in-password").fill(password);
  await page.getByTestId("sign-in-submit").click();
  await expect(page.getByTestId("app-shell")).toBeVisible();
}

test("AC-45: new messages scroll into view when pinned to bottom; viewport unchanged when scrolled above", async ({
  page,
  baseURL,
}) => {
  const { ctx, email, password, accessToken, roomId } =
    await provisionUserAndRoom(baseURL, `pin-${unique()}`);
  try {
    // Seed enough messages that the list overflows the viewport.
    const seedCount = 40;
    for (let i = 0; i < seedCount; i++) {
      await postMessage(ctx, accessToken, roomId, `seed-${i}`);
    }

    await signInViaUI(page, email, password);
    await page.getByTestId("rooms-list-item").first().click();

    // Wait for the transcript to populate from GET /rooms/:id/messages.
    await expect
      .poll(async () => await page.getByTestId("message-item").count(), {
        timeout: 10_000,
      })
      .toBeGreaterThanOrEqual(seedCount);

    const list = page.locator("#message-list");

    // The transcript must actually overflow for pinning to be meaningful.
    const overflow = await list.evaluate((el: HTMLElement) => ({
      overflow: el.scrollHeight > el.clientHeight,
      scrollHeight: el.scrollHeight,
      clientHeight: el.clientHeight,
      scrollTop: el.scrollTop,
    }));
    expect(overflow.overflow).toBeTruthy();

    // Initial load pins to bottom (within the SPA's 48px threshold).
    expect(
      overflow.scrollHeight - overflow.scrollTop - overflow.clientHeight,
    ).toBeLessThanOrEqual(48);

    // Pinned: new message arrival keeps viewport at bottom.
    const pinnedBefore = await page.getByTestId("message-item").count();
    await postMessage(ctx, accessToken, roomId, "arrives-while-pinned");
    await expect
      .poll(async () => await page.getByTestId("message-item").count(), {
        timeout: 10_000,
      })
      .toBe(pinnedBefore + 1);
    const afterPinned = await list.evaluate((el: HTMLElement) => ({
      scrollHeight: el.scrollHeight,
      scrollTop: el.scrollTop,
      clientHeight: el.clientHeight,
    }));
    expect(
      afterPinned.scrollHeight - afterPinned.scrollTop - afterPinned.clientHeight,
    ).toBeLessThanOrEqual(48);

    // Scroll well above the pin threshold.
    await list.evaluate((el: HTMLElement) => {
      el.scrollTop = 0;
    });
    const scrolledBefore = await list.evaluate(
      (el: HTMLElement) => el.scrollTop,
    );

    // Scrolled up: new message arrival must not move the viewport.
    const scrolledMsgCount = await page.getByTestId("message-item").count();
    await postMessage(ctx, accessToken, roomId, "arrives-while-scrolled-up");
    await expect
      .poll(async () => await page.getByTestId("message-item").count(), {
        timeout: 10_000,
      })
      .toBe(scrolledMsgCount + 1);
    const afterScrolledUp = await list.evaluate(
      (el: HTMLElement) => el.scrollTop,
    );
    expect(afterScrolledUp).toBe(scrolledBefore);
  } finally {
    await ctx.dispose();
  }
});

test("AC-46: composer accepts multi-line input via Shift+Enter and does not submit on a newline alone", async ({
  page,
  baseURL,
}) => {
  const { ctx, email, password } = await provisionUserAndRoom(
    baseURL,
    `multi-${unique()}`,
  );
  try {
    await signInViaUI(page, email, password);
    await page.getByTestId("rooms-list-item").first().click();

    const input = page.getByTestId("composer-input");
    await expect(input).toBeVisible();

    const baselineCount = await page.getByTestId("message-item").count();

    await input.click();
    await page.keyboard.type("line one");
    await page.keyboard.press("Shift+Enter");
    await page.keyboard.type("line two");

    // Shift+Enter must NOT have submitted.
    expect(await page.getByTestId("message-item").count()).toBe(baselineCount);
    // The composer holds a real multi-line value.
    await expect(input).toHaveValue("line one\nline two");

    // Plain Enter submits; the multi-line body must round-trip.
    await page.keyboard.press("Enter");
    await expect
      .poll(async () => await page.getByTestId("message-item").count(), {
        timeout: 10_000,
      })
      .toBe(baselineCount + 1);
    await expect(input).toHaveValue("");
    await expect(page.getByTestId("message-body").last()).toHaveText(
      /line one\s+line two/,
    );
  } finally {
    await ctx.dispose();
  }
});
