const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

test("logout clears private fields and discards late console responses", async () => {
  const elements = {};
  const element = id => elements[id] ??= {
    value: "", textContent: "", classList: { add() {}, remove() {}, toggle() {} },
    addEventListener(event, handler) { this[event] = handler; },
  };
  let admin = true;
  let finish;
  const response = data => ({ ok: true, json: async () => data });
  vm.runInNewContext(fs.readFileSync(require.resolve("../public/app.js"), "utf8"), {
    document: { getElementById: element, querySelectorAll: () => [] },
    sessionStorage: { getItem: () => "test", removeItem: () => { admin = false; } },
    window: { addEventListener() {} }, performance, AbortController,
    clearTimeout, setTimeout() {},
    fetch: async (url, options) => {
      if (url === "/auth/status") return response({ role: admin ? "admin" : "anonymous" });
      const { why } = JSON.parse(options.body);
      if (why === "live cellar inventory sync") return new Promise(() => {});
      if (why === "interactive sqlql console") return new Promise(resolve => { finish = resolve; });
      return response([]);
    },
  });
  await new Promise(setImmediate);
  element("sql-input").value = "SELECT private_notes FROM sake_bottles";
  const pending = element("btn-run-sql").click();
  const fields = ["sql-output", "detail-price", "detail-private-notes"];
  for (const id of fields) element(id).textContent = "private";
  await element("btn-auth").click();
  for (const id of fields) assert.equal(element(id).textContent, "");
  assert.equal(element("sql-input").value, "");
  finish(response([{ private_notes: "late" }]));
  await pending;
  assert.equal(element("sql-output").textContent, "");
});
