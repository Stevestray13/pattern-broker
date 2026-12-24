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

// A newer full scan changes the hourly flip, consumable and outliers: hourly prices first, then three scans in turn.
const scanData = { ...data,
  houses: {
    Horde: data.houses.Horde,
    Blackwater: { ...data.houses.Blackwater, items: {
      2589: [900, 950, 60, 940, 950, 180, null, null, [9, 10], 12, 11520, null, 930, 945, 960, now - 2400],
      13445: [2000, 2050, 100, 2100, 2100, 300, null, null, [20, 21], 12, 24000, null, 2050, 2050, 2050, now - 600] } },
  },
  deals: { Horde: [[2589, 500, 900, 20, 5300, 58, "Sell at Blackwater", ["Hourly reason"], "Blackwater", 288, 268416]] },
  consumables: { Horde: [[13445, "Blackwater", 1100, 1100, 2000, 600, 545, 300, 10, 6000, 0, 0, 60]] },
  outliers: { Horde: [["high", 2589, 1500, 600, 2500, 34, 12, "Blackwater", 900, null, 1199]],
              Blackwater: [["low", 13445, 2000, 4000, 500, 300, 40, "Horde", 1100, null, null]] },
};
const scanOf = (t, horde, blackwater) => ({ houses: { Horde: { t, items: horde }, Blackwater: { t, items: blackwater } } });
const ELIXIR = [1200, 1250, 40];
const SCANS = [
  // [what, the scan, texts each view must show, texts it must not]
  ["hourly prices only", null, {
    cons: [["+59s 91c", "Buy 10 at Horde 11s 00c", "lowest at Blackwater 20s 00c", "list at 19s 99c"], ["11s 01c"]],
    all: [["+52s 83c", "Buy 20 at Horde 5s 00c", "lowest at Blackwater 9s 00c", "list at 8s 99c"], ["No profit"]],
    out: [["High", "Low", "50%"], []],
    now: [["+59s 91c", "+52s 83c", "High", "Low"], []] }],
  ["dearer at Horde, cheaper at Blackwater", scanOf(now - 120, { 2589: [540, 560, 600], 13445: ELIXIR },
    { 2589: [800, 820, 60], 13445: [1901, 1950, 100] }), {
    cons: [["+41s 50c", "Buy 10 at Horde 12s 00c", "lowest at Blackwater 19s 01c", "list at 19s 00c"], ["59s 91c", "20s 00c"]],
    all: [["+27s 83c", "Buy 20 at Horde 5s 40c", "lowest at Blackwater 8s 00c", "list at 7s 99c"], ["52s 83c", "9s 00c", "No profit"]],
    out: [["Low", "19s 01c", "48%", "Horde: 12s 00c"], ["Linen Cloth", "40 listed that cheap"]],
    now: [["+41s 50c", "+27s 83c", "Low"], ["High", "59s 91c", "52s 83c"]] }],
  ["no profit left, and none at Blackwater", scanOf(now - 60, { 2589: [540, 560, 600], 13445: ELIXIR },
    { 2589: [650, 700, 60] }), {
    cons: [["none at Blackwater", "list at about 20s 00c"], ["lowest at Blackwater"]],
    all: [["No profit", "Horde 5s 40c", "lowest at Blackwater 6s 50c", "Not worth the trip"], ["+", "Buy 20"]],
    out: [["Empty", "None listed at Blackwater"], ["Low", "Linen Cloth"]],
    now: [["Elixir of Greater Defense", "Empty"], ["Linen Cloth"]] }],
  ["none left at Horde", scanOf(now - 30, { 13445: ELIXIR }, { 2589: [900, 950, 60], 13445: [2000, 2050, 100] }), {
    cons: [["+49s 91c", "Horde 12s 00c", "lowest at Blackwater 20s 00c"], []],
    all: [["None left", "None listed at Horde now"], ["+", "Buy 20"]],
    out: [["Low", "50%"], ["Linen Cloth"]],
    now: [["+49s 91c"], ["Linen Cloth"]] }],
];
async function checkScans(browser, page, errors) {
  const p = await browser.newPage({ viewport: { width: 390, height: 844 } });
  p.setDefaultTimeout(5000);
  p.on("pageerror", e => errors.push(e.message));
  let live = null;
  await p.route("**/*", r => {
    const url = r.request().url(), json = x => r.fulfill({ status: 200, contentType: "application/json",
      headers: { "Access-Control-Allow-Origin": "*" }, body: JSON.stringify(x) });
    if (url.includes("live.json")) return live ? json(live) : r.fulfill({ status: 404, body: "" });
    if (url.includes("data.json")) return json(scanData);
    if (url.endsWith("/pattern-broker/")) return r.fulfill({ status: 200, contentType: "text/html", body: page });
    return r.fulfill({ status: 404, body: "" });
  });
  await p.goto("https://example.github.io/pattern-broker/");
  await p.waitForSelector("#main .card");
  let failed = 0;
  for (const [what, scan, views] of SCANS) {
    let wrongIn = 0;
    live = scan;
    await p.evaluate(() => loadLive());
    for (const [view, [shown, hidden]] of Object.entries(views)) {
      await p.click(`[data-tab="${view === "now" ? "now" : "deals"}"]`);
      if (view !== "now") await p.click(`#flipChips [data-k="${view}"]`);
      const cards = (await p.$$eval("#main .card", cs => cs.map(c => c.innerText).join("\n"))).replace(/\s+/g, " ");
      const wrong = shown.filter(x => !cards.includes(x)).map(x => `"${x}" is missing`)
        .concat(hidden.filter(x => cards.includes(x)).map(x => `"${x}" should be gone`));
      if (wrong.length) { failed++; wrongIn++; console.log(`FAIL  ${what}, ${view}: ${wrong.join(", ")}\n      ${cards}`); }
    }
    if (!wrongIn) console.log(`ok    scan: ${what}`);
  }
  await p.close();
  return failed;
}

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
  const failed = await checkScans(browser, page, errors);
  await browser.close();
  if (errors.length) { console.log("FAIL  script errors:\n  " + errors.join("\n  ")); process.exit(1); }
  if (failed) process.exit(1);
  console.log(`${tabs.length} tabs, no script errors, and newer scans change the flips, consumables and outliers`);
})().catch(e => { console.log("FAIL  " + e.message); process.exit(1); });
