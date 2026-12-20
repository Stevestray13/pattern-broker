// The phone app in a real browser, phone-sized, with sample data: every tab and chip opens without a script
// error. Run from the repository root: node tests/app/smoke.js  (needs the playwright package and Chromium)
const { chromium } = require("playwright");
const fs = require("fs");

const now = Math.floor(Date.now() / 1000);
const data = {
  generated: now, build: "test", region: "eu",
  names: { 2589: "Linen Cloth", 13445: "Elixir of Greater Defense", 15751: "Pattern: Blue Suede Bracers" },
  info: { 2589: [7, 5, "NON_EQUIP", 1, 10, 0], 13445: [0, 1, "NON_EQUIP", 1, 43, 33] },
  labels: { class: { 0: "Consumable", 7: "Trade Goods" }, sub: { "0.1": "Potion", "7.5": "Cloth" }, slot: {} },
  houses: {
    Horde: { id: 114, snapshot: now - 600, items: {
      2589: [500, 520, 600, 510, 505, 34, null, null, [5, 5, 6], 2, 1000, null, 505, 500, 500, now - 3600],
      13445: [1100, 1150, 40, 1200, 1200, 300, null, null, [11, 12], 12, 13200, null, 1180, 1150, 1100, now - 600] } },
    Blackwater: { id: 117, snapshot: now - 600, items: {
      2589: [900, 950, 12, 940, 950, 180, null, null, [9, 9, 10], 12, 11520, null, 930, 945, 960, now - 2400] } },
  },
  deals: { Horde: [[2589, 500, 900, 6, 2400, 58, "Sell at Blackwater (quick)", ["Why"], "Blackwater", 288, 268416]] },
  consumables: [],
  outliers: {
    Blackwater: [["empty", 13445, 1100, 1200, null, 157, 0, "Horde", 1100, now - 7200, 1200],
                 ["low", 2589, 300, 900, 333, 180, 40, "Horde", 500, null, null]],
    Horde: [["high", 2589, 1500, 600, 2500, 34, 12, "Blackwater", 900, null, 1199]],
  },
  mine: [
    [1, 15751, "Horde", 1, 1, "sold", 420000, now + 9e4, now - 3000, 1, null, null, null],
    [3, 13445, "Blackwater", 5, 4, "listed", 1105, now + 80000, null, 1, 25, 30, null],
  ],
  costs: { 15751: 260000 }, watchlist: [],
};

(async () => {
  const page = fs.readFileSync("site/index.html", "utf8");
  const browser = await chromium.launch();
  const p = await browser.newPage({ viewport: { width: 390, height: 844 } });
  p.setDefaultTimeout(5000);                      // a stuck tap fails the check quickly
  const errors = [];
  p.on("pageerror", e => errors.push(e.message));
  await p.route("**/*", r => {
    const url = r.request().url();
    if (url.includes("data.json")) return r.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(data) });
    if (url.endsWith("/pattern-broker/")) return r.fulfill({ status: 200, contentType: "text/html", body: page });
    return r.fulfill({ status: 404, body: "" });
  });
  await p.goto("https://example.github.io/pattern-broker/");
  await p.waitForTimeout(500);
  const tabs = await p.$$eval("#nav button", bs => bs.map(b => b.dataset.tab));
  for (const tab of tabs) {
    await p.click(`[data-tab="${tab}"]`);
    await p.waitForTimeout(150);
    const chips = await p.$$("#main .chips .pill");   // group chips (Market, Me) and the views' own chips
    for (let i = 0; i < chips.length; i++) {
      const all = await p.$$("#main .chips .pill");
      if (all[i]) { await all[i].click(); await p.waitForTimeout(80); }
    }
    const card = await p.$("#main .card[data-id]");
    if (card) {                                   // open the item details, then tap outside to close them
      await card.click(); await p.waitForTimeout(80);
      await p.mouse.click(195, 30); await p.waitForTimeout(80);
    }
    console.log(`ok    tab ${tab}: ${(await p.innerText("#main")).length} characters shown`);
  }
  await browser.close();
  if (errors.length) { console.log("FAIL  script errors:\n  " + errors.join("\n  ")); process.exit(1); }
  console.log(`${tabs.length} tabs, no script errors`);
})().catch(e => { console.log("FAIL  " + e.message); process.exit(1); });
