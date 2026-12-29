// Run only against the isolated PostgreSQL cluster created by bin/test-browser.
async page => {
  page.setDefaultTimeout(6000);
  const id = name => page.locator("#" + name);
  const click = name => id(name).click();
  const fill = (name, text) => id(name).fill(text);
  const waitText = (name, text) => id(name).filter({ hasText: text }).waitFor();
  const cards = page.locator("article.bottle-card");
  const methods = [];
  page.on("request", request => {
    if (request.url().endsWith("/sqlql")) methods.push(request.method());
  });
  await page.reload({ waitUntil: "domcontentloaded" });
  await waitText("live-badge-text", "LIVE");
  if (!methods.includes("QUERY") || methods.includes("POST")) throw Error("Expected native QUERY");
  await cards.nth(9).waitFor();
  await fill("search-input", "十旭日");
  await cards.nth(5).waitFor({ state: "detached" });
  await cards.nth(4).waitFor();
  await fill("search-input", "");
  await cards.nth(9).waitFor();
  await cards.first().press("Enter");
  await click("photo-back");
  await page.waitForFunction(() => document.querySelector("#detail-main-photo").src.includes("-back"));
  await page.locator("#detail-title .term", { hasText: "ひやおろし" }).click();
  await waitText("term-body", "秋に出荷");
  await page.locator("#detail-badges .term", { hasText: "2025BY" }).click();
  await waitText("term-period", "2025年7月1日〜2026年6月30日");
  if (!(await id("term-source").getAttribute("href")).startsWith("https://")) throw Error("Term without a source link");
  await page.keyboard.press("Escape");
  await id("term-popover").waitFor({ state: "hidden" });
  if (!await id("detail-dialog").evaluate(dialog => dialog.open)) throw Error("Escape closed the dialog with the popover");
  await page.keyboard.press("Escape");
  await id("detail-dialog").waitFor({ state: "hidden" });
  await cards.filter({ hasText: "玉櫻" }).click();
  await page.locator("#detail-badges .term", { hasText: "30BY" }).click();
  await waitText("term-period", "平成30酒造年度");
  await page.keyboard.press("Escape");
  await page.keyboard.press("Escape");
  await id("detail-dialog").waitFor({ state: "hidden" });
  await click("btn-auth");
  await fill("auth-token-input", "test-admin-secret-token");
  await page.click("#auth-form button[type=submit]");
  await click("btn-add-bottle");
  await fill("bf-name", "移植テスト");
  await fill("bf-brewery", "実験酒造");
  await fill("bf-private-notes", "PRIVATE-123");
  await page.click("#bottle-form button[type=submit]");
  await cards.filter({ hasText: "移植テスト" }).click();
  await waitText("detail-private-notes", "PRIVATE-123");
  await click("btn-action-edit");
  await fill("bf-price", "2400");
  await page.click("#bottle-form button[type=submit]");
  await waitText("detail-price", "2400");
  for (const action of ["open", "taste", "finish"]) {
    await click("btn-action-" + action);
    await fill("qa-comment", "テスト" + action);
    await click("action-submit");
    await waitText("detail-logs", "テスト" + action);
  }
  const observer = await page.context().newPage();
  try {
    await observer.goto(page.url(), { waitUntil: "domcontentloaded" });
    await observer.getByText("LIVE · SSE").waitFor({timeout: 6000});
    const row = observer.locator("article").filter({ hasText: "移植テスト" });
    await row.waitFor({ timeout: 6000 });
    await click("btn-action-delete");
    await id("qa-delete").waitFor();
    if (!await row.isVisible()) throw Error("Deleted before confirmation");
    await click("action-submit");
    await row.waitFor({ state: "detached", timeout: 6000 });
  } finally {
    await observer.close();
  }
  await click("btn-sql-console");
  await page.locator(".preset-btn").last().click();
  await waitText("sql-output", "private_notes");
  await click("btn-auth");
  await waitText("stat-role", "閲覧");
  await cards.nth(9).waitFor();
  if (await id("sql-output").textContent() || await id("bf-private-notes").inputValue()) throw Error("Private data after logout");
  methods.length = 0;
  await page.route("**/sqlql", route => route.request().method() === "QUERY"
    ? route.fulfill({ status: 501, body: "Unsupported method" }) : route.continue());
  await page.reload({ waitUntil: "domcontentloaded" });
  await waitText("live-badge-text", "LIVE");
  await cards.nth(9).waitFor();
  if (!methods.includes("POST")) throw Error("Expected compatibility POST");
  await click("switch-ui");
  await page.locator("#bottle-grid.bottle-grid article").nth(9).waitFor();
  return "sake-browser-ok";
}
