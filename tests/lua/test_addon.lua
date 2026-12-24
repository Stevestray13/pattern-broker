-- The addon outside the game: run with `lua5.1 tests/lua/test_addon.lua` from the repository root.
local wow = dofile("tests/lua/wow.lua")
local NOW = wow.now

local function prices(age)
  return {
    generated = NOW - age,
    houses = {
      Horde = { id = 114, snapshot = NOW - age, items = {
        [2589] = { 600, 650, 1200, 640, 655, 34.4, nil, nil, 8, 3, nil, 2, 1200, 590, 610, 600, NOW - 3600 } } },
      Blackwater = { id = 117, snapshot = NOW - age, items = {
        [2589] = { 900, 950, 80, 940, 950, 180, nil, nil, 8, 3, nil, 12, 11520, 930, 945, 960, NOW - 2400 } } },
    },
    deals = { Horde = { { 2589, "Linen Cloth", 500, 900, 6, 2400, 58, "Sell at Blackwater (quick)", {}, "Blackwater", 288, 268416 } } },
    outliers = { Blackwater = { { "high", 2589, 1500, 600, 2500, 34, 12, "Horde", 600, nil, 1199 } } },
  }
end

local ns
wow.check("every file loads in the .toc's order, and login runs", function()
  ns = wow.load(prices(40 * 60))
  assert(ns.db and ns.db.trades, "saved data set up")
  assert(SlashCmdList.PATTERNBROKER, "/pb registered")
end)

wow.check("tooltip shows both houses, sales and the flip", function()
  local text = {}
  for _, l in ipairs(ns.TooltipLines(2589)) do text[#text + 1] = l[1] .. " | " .. l[2] end
  text = table.concat(text, "\n")
  assert(text:find("Horde lowest"), text)
  assert(text:find("Blackwater lowest"), text)
  assert(text:find("Sold per day"), text)
  assert(text:find("Flip: buy at Horde, sell at Blackwater"), text)
  assert(text:find("Outlier: high at Blackwater"), text)
end)

wow.check("the tooltip is short by default, everything with Shift", function()
  local all = ns.TooltipLines(2589)
  local short, hidden = ns.ShortTooltipLines(all, false)
  local labels = {}
  for _, l in ipairs(short) do labels[#labels + 1] = l[1] end
  local text = table.concat(labels, " | ")
  assert(hidden > 0 and #short + hidden == #all, "some lines hidden")
  assert(text:find("Horde lowest") and text:find("Blackwater lowest") and text:find("Sold per day"), text)
  assert(text:find("Flip: buy at") and text:find("Outlier"), text)
  assert(not text:find("Sold last hour") and not text:find("Avg sale price"), text)
  local full = ns.ShortTooltipLines(all, true)
  assert(#full == #all, "Shift shows everything")
end)

wow.check("the deals window opens on every view", function()
  ns.ToggleDealsWindow()
  for _, view in ipairs({ "consumables", "deals", "outliers", "trades", "auctions" }) do ns.ShowView(view) end
end)

wow.check("a full scan (also Auctionator's) is saved with its price levels", function()
  local listings = { { "Linen Cloth", 20, 20 * 550, 2589 }, { "Linen Cloth", 20, 20 * 560, 2589 } }
  C_AuctionHouse.GetNumReplicateItems = function() return #listings end
  C_AuctionHouse.GetReplicateItemInfo = function(i)
    local r = listings[i + 1]
    return r[1], nil, r[2], nil, nil, nil, nil, nil, nil, r[3], nil, nil, nil, nil, nil, nil, r[4]
  end
  wow.fire("AUCTION_HOUSE_SHOW")
  C_AuctionHouse.ReplicateItems()                 -- as Auctionator's Full Scan button does
  wow.fire("REPLICATE_ITEM_LIST_UPDATE")
  local scan = ns.db.lastScans and ns.db.lastScans.Horde
  assert(scan and scan.items[2589][1] == 550 and scan.items[2589][3] == 40, "lastScans")
  local book = ns.db.scanBooks.Horde.items[2589]
  assert(book[1] == 550 and book[2] == 20 and book[3] == 560 and book[4] == 20, "price levels")
end)

wow.check("your auctions are noted, sold and cancelled ones marked", function()
  local owned = {
    { auctionID = 101, itemKey = { itemID = 15751 }, quantity = 1, buyoutAmount = 420000, timeLeftSeconds = 47 * 3600, status = 0 },
    { auctionID = 103, itemKey = { itemID = 15751 }, quantity = 1, buyoutAmount = 430000, timeLeftSeconds = 7000, status = 0 },
  }
  C_AuctionHouse.GetNumOwnedAuctions = function() return #owned end
  C_AuctionHouse.GetOwnedAuctionInfo = function(i) return owned[i] end
  wow.fire("OWNED_AUCTIONS_UPDATED")
  assert(ns.db.myAuctions[101] and not ns.db.myAuctions[101].state)
  owned[1].status = 1
  wow.fire("AUCTION_CANCELED", 103)
  owned[2] = nil
  wow.fire("OWNED_AUCTIONS_UPDATED")
  assert(ns.db.myAuctions[101].state == "sold" and ns.db.myAuctions[103].state == "cancelled")
end)

wow.check("an empty owned-auctions list doesn't mark them gone", function()
  ns.db.myAuctions[200] = { item = 1, qty = 1, kind = "Horde", posted = NOW }
  C_AuctionHouse.GetNumOwnedAuctions = function() return 0 end
  wow.fire("OWNED_AUCTIONS_UPDATED")
  assert(not ns.db.myAuctions[200].state)
end)

wow.check("trade totals add up", function()
  ns.db.trades = {
    { id = 1, item = 15751, qty = 2, cost = 600000, sold = 1, got = 399000, lost = 0, posts = {}, t = NOW },
    { id = 2, item = 2589, qty = 20, cost = 2000, sold = 20, got = 2280, lost = 300, posts = {}, t = NOW },
  }
  local _, all = ns.TradeTotals()
  assert(all.profit == 98980 and all.spent == 602000 and all.received == 401280 and all.held == 1, tostring(all.profit))
end)

wow.check("sales history: by item and by day, from trades and the mailbox", function()
  local DAY = 86400
  local d1, d2, d3 = NOW - 3 * DAY, NOW - 2 * DAY, NOW - DAY
  ns.db.trades = {
    { id = 1, item = 15751, name = "Pattern: Blue Suede Bracers", qty = 2, cost = 500000, sold = 1, got = 399000,
      lost = 0, posts = {}, t = d1, lastSale = d2 },
    { id = 2, item = 13445, name = "Elixir of Greater Defense", qty = 20, cost = 12000, sold = 10, got = 142500,
      lost = 0, posts = {}, t = d2, lastSale = d3 },
  }
  ns.db.sales = {
    { kind = "sold", t = d2, item = "Pattern: Blue Suede Bracers", id = 15751, qty = 1, amount = 420000, cut = 21000 },
    { kind = "sold", t = d3, item = "Elixir of Greater Defense", id = 13445, qty = 10, amount = 150000, cut = 7500 },
    { kind = "sold", t = d3, item = "Linen Cloth", id = 2589, qty = 20, amount = 20000, cut = 1000 },     -- farmed
    { kind = "expired", t = d3, item = "Elixir of Greater Defense", id = 13445, qty = 1 },
  }
  local items = {}
  for _, r in ipairs(ns.TradeItems()) do items[r.item] = r end
  local b = items[15751]
  assert(b.bought == 2 and b.avgBuy == 250000 and b.sold == 1 and b.received == 399000, "bracers")
  assert(b.profit == 149000 and b.held == 1 and math.abs(b.days - 1) < 0.01, "bracers profit " .. b.profit)
  local e = items[13445]
  assert(e.avgBuy == 600 and e.avgSell == 14250 and e.profit == 136500 and e.expired == 1, "elixir " .. e.profit)
  local l = items[2589]
  assert(l.bought == 0 and l.received == 19000 and l.profit == 19000 and l.roi == nil, "farmed linen")
  local days = ns.TradeDays()
  assert(#days == 3 and days[1].t == d3, "3 days, newest first")
  assert(days[1].received == 161500 and days[1].profit == 155500 and days[1].expired == 1, "day 3 " .. days[1].profit)
  assert(days[2].spent == 12000 and days[2].profit == 149000, "day 2")
  assert(days[3].spent == 500000 and days[3].profit == 0, "day 1: a purchase, no sale")
  assert(days[1].running == 304500, "running total " .. days[1].running)
  local s = ns.TradeSummary()
  assert(s.profit == 304500 and s.best.item == 15751 and s.expired == 1 and s.held == 11, "summary")
  assert(s.byHouse.Horde == 161500 + 399000, "all sold at Horde")
end)

wow.check("By day lists days by date, oldest first, not by their names", function()
  local DAY = 86400
  ns.db.trades = {}
  ns.db.sales = {}
  -- Mon 14, Thu 17, Fri 18, Sat 19 Dec: by name they'd go Fri, Mon, Sat, Thu
  for _, d in ipairs({ 18, 14, 19, 17 }) do
    local t = os.time({ year = 2026, month = 12, day = d, hour = 12 })
    ns.db.sales[#ns.db.sales + 1] = { kind = "sold", t = t, item = "Linen Cloth", id = 2589, qty = 1, amount = 1000, cut = 50 }
  end
  ns.ShowView("history")
  local order = {}
  for _, r in ipairs(ns.DealRows()) do order[#order + 1] = r.key end
  assert(table.concat(order, " ") == "2026-12-14 2026-12-17 2026-12-18 2026-12-19", table.concat(order, " "))
end)

wow.check("Weekend and Floors are gone", function()
  ns.ShowView("weekend")
  assert(ns.DealRows()[1] == nil or ns.DealRows()[1].key, "no weekend view")
  wow.prints = {}
  SlashCmdList.PATTERNBROKER("help")
  local text = table.concat(wow.prints, "\n")
  assert(not text:find("/pb weekend") and not text:find("/pb floors"), text)
end)

wow.check("/pb days and /pb items print the history", function()
  wow.prints = {}
  SlashCmdList.PATTERNBROKER("days")
  SlashCmdList.PATTERNBROKER("items")
  local text = table.concat(wow.prints, "\n")
  assert(text:find("Your last 7 days") and text:find("7 days: spent") and text:find("Best and worst"), text)
end)

wow.check("the trade views open and fill their rows: by trade, by item, by day", function()
  local calls = { items = 0, days = 0 }
  local items, days = ns.TradeItems, ns.TradeDays
  ns.TradeItems = function() calls.items = calls.items + 1; return items() end
  ns.TradeDays = function() calls.days = calls.days + 1; return days() end
  for _, view in ipairs({ "trades", "items", "history" }) do ns.ShowView(view) end
  ns.TradeItems, ns.TradeDays = items, days
  assert(calls.items > 0 and calls.days > 0, "items " .. calls.items .. ", days " .. calls.days)
end)

wow.check("reload prompt: not at 71 minutes, once at 95, never twice for the same prices", function()
  ns = wow.load(prices(71 * 60))
  wow.popups = {}
  ns.OfferReload()
  assert(#wow.popups == 0, "71 min is the newest there is")
  local saved = PatternBrokerDB
  ns = wow.load(prices(95 * 60)); PatternBrokerDB = saved; ns.InitDB()
  ns.OfferReload()
  assert(#wow.popups == 1, "asked once")
  ns = wow.load(prices(95 * 60)); PatternBrokerDB = saved; ns.InitDB()
  ns.OfferReload(); ns.OfferReload()
  assert(#wow.popups == 1, "same prices after a reload: not asked again")
end)

---------------------------------------------------------------------------
-- 0.10.2: the newest price everywhere, your own sales, big scans
---------------------------------------------------------------------------
-- Superior Healing Potion as it was on 23 Dec: 4s 69c in the hourly data, 4s 40c in a newer Blackwater scan
local function potion()
  local p = prices(30 * 60)
  p.houses.Horde.items[3928] = { 256, 268, 1622, 277, 264, 1714, nil, nil, 176, 14, nil, 4, 1096, 269, 266, 274, NOW }
  p.houses.Blackwater.items[3928] = { 469, 470, 344, 711, 517, 574, nil, nil, 176, 14, nil, 19, 8907, 515, 604, 469, NOW }
  p.consumables = { Horde = { { 3928, "Blackwater", 256, 275, 469, 133, 501, 476.6, 172, 22888, 158, nil, 78 } }, Blackwater = {} }
  p.deals.Horde[2] = { 3928, "Superior Healing Potion", 256, 469, 172, 22888, 99, "Sell at Blackwater", {}, "Blackwater", 477, 223000 }
  p.outliers.Blackwater[2] = { "low", 3928, 200, 604, 331, 574, 10, "Horde", 256 }
  return p
end
local function fresh(p)
  PatternBrokerDB = nil
  ns = wow.load(p)
  ns.db.trades, ns.db.sales = {}, {}
end
local function scanned(kind, items, t)
  ns.db.scanBooks = ns.db.scanBooks or {}
  ns.db.scanBooks[kind] = { t = t or NOW - 60, items = items }
  for id, l in pairs(items) do
    local units = 0
    for i = 2, #l, 2 do units = units + l[i] end
    ns.Record(id, l[1], l[1], units, "f", ns.HouseKey(kind))
  end
end
local function rowOf(view, id)
  ns.ShowView(view)
  for _, r in ipairs(ns.DealRows()) do if r.id == id then return r end end
end
local function tip(id)
  local text = {}
  for _, l in ipairs(ns.TooltipLines(id)) do text[#text + 1] = l[1] .. " | " .. l[2] end
  return table.concat(text, "\n")
end

wow.check("a newer scan's price shows in every list and the tooltip", function()
  fresh(potion())
  assert(rowOf("consumables", 3928).sell == 469, "hourly price before a scan")
  scanned("Blackwater", { [3928] = { 440, 11, 444, 18, 469, 63, 470, 328 }, [2589] = { 900, 80 } })
  local c = rowOf("consumables", 3928)
  assert(c.sell == 440, "consumables " .. tostring(c.sell))
  assert(c.list == 439, "listed 1c under")
  assert(rowOf("deals", 3928).usual == 440, "deals")
  assert(not tip(3928):find("4s 69c each"), tip(3928))
  assert(tip(3928):find("list there at 4s 39c"), tip(3928))
  assert(rowOf("outliers", 3928) == nil or ns.FreshOutlier(PatternBroker_Official.outliers.Blackwater[2], "Blackwater") == nil, "no longer an outlier")
end)

wow.check("an older scan doesn't replace newer hourly prices", function()
  fresh(potion())
  scanned("Blackwater", { [3928] = { 440, 11 } }, NOW - 3 * 3600)
  ns.db.houses = {}
  assert(rowOf("consumables", 3928).sell == 469)
end)

wow.check("a search after the scan is newer still", function()
  fresh(potion())
  scanned("Blackwater", { [3928] = { 440, 11, 444, 18, 470, 328 } })
  wow.now = NOW + 120
  ns.Record(3928, 444, 444, 346, "s", ns.HouseKey("Blackwater"))
  local l = ns.LatestLevels(3928, "Blackwater")
  assert(rowOf("consumables", 3928).sell == 444 and l[1] == 444 and l[2] == 18, "444 with its 18 units")
  wow.now = NOW
end)

wow.check("none listed in a newer scan is said, not an old price", function()
  fresh(potion())
  scanned("Blackwater", { [2589] = { 900, 80 } })
  assert(ns.LatestPrice(3928, "Blackwater").none and rowOf("consumables", 3928).sell == nil)
  assert(tip(3928):find("Blackwater: none listed"), tip(3928))
end)

wow.check("one dear version of random-suffix gear doesn't replace the item's lowest price", function()
  fresh(potion())
  scanned("Horde", { [15000] = { 500, 1, 900, 1 } })
  C_AuctionHouse.GetNumItemSearchResults = function() return 1 end
  C_AuctionHouse.GetItemSearchResultInfo = function() return { buyoutAmount = 900, quantity = 1 } end
  wow.now = NOW + 60
  wow.fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 15000, itemSuffix = 7 })
  assert(ns.LatestPrice(15000, "Horde").low == 500)
  wow.fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 15000, itemSuffix = 0 })
  assert(ns.LatestPrice(15000, "Horde").low == 900, "a full listing does")
  wow.now = NOW
end)

local DAY = 86400
local function sell(days, qty) table.insert(ns.db.sales, { kind = "sold", t = NOW - days * DAY, id = 3928, item = "Superior Healing Potion", qty = qty, amount = qty * 500, cut = qty * 75 }) end
local function buy(days, qty, source, cost) table.insert(ns.db.trades, { id = #ns.db.trades + 1, item = 3928, name = "Superior Healing Potion", t = NOW - days * DAY, at = "Horde", qty = qty, cost = cost or qty * 260, source = source or "seen", sold = 0, got = 0, lost = 0, posts = {} }) end

wow.check("how many to buy follows your own sales, less what you still have", function()
  fresh(potion())
  assert(rowOf("consumables", 3928).qty == 172, "no history: the auction house's figures " .. rowOf("consumables", 3928).qty)
  buy(5, 100); sell(4.5, 20); sell(4, 20); sell(3, 40)          -- 80 of 100 in 5 days: 16 a day, 20 left
  local own = ns.OwnSales(3928, "Blackwater")
  assert(own.held == 20 and math.abs(own.perDay - 16) < 0.01 and own.room == 12, own.perDay .. " " .. own.room)
  assert(rowOf("consumables", 3928).qty == 12 and rowOf("deals", 3928) and rowOf("deals", 3928).gone, "12 at most (deal under 20s)")
  buy(0.01, 200)
  local r = rowOf("consumables", 3928)
  assert(r.enough and r.qty == 0 and r.route == "Have 220", tostring(r.route))
end)

wow.check("a batch that sells out in hours counts as fast, not capped at its size", function()
  fresh(potion())
  buy(6, 90); sell(5.8, 30); sell(5.6, 30); sell(5.5, 30)
  local own = ns.OwnSales(3928, "Blackwater")
  assert(own.held == 0 and math.abs(own.perDay - 180) < 0.01 and own.room == 360, own.perDay)
end)

wow.check("a purchase filled by two sellers is counted once", function()
  fresh(potion())
  buy(2, 100, "seen", 26417); buy(2, 80, "mail", 21133); buy(2, 20, "mail", 5284)       -- logged by older versions
  assert(ns.OwnSales(3928, "Blackwater").held == 100, "held " .. ns.OwnSales(3928, "Blackwater").held)
  fresh(potion())
  buy(0, 100, "seen", 26417)
  ns.OnMailLogged({ kind = "bought", t = NOW + 2, id = 3928, item = "Superior Healing Potion", qty = 80, amount = 21133 })
  ns.OnMailLogged({ kind = "bought", t = NOW + 2, id = 3928, item = "Superior Healing Potion", qty = 20, amount = 5284 })
  assert(#ns.db.trades == 1 and ns.db.trades[1].mailed, "new mails add no trades")
  ns.OnMailLogged({ kind = "bought", t = NOW + 2, id = 3928, item = "Superior Healing Potion", qty = 20, amount = 5284 })
  assert(#ns.db.trades == 2, "a further purchase still does")
end)

wow.check("My trades sorts by when you bought", function()
  fresh(potion())
  buy(1, 1); buy(5, 2); buy(0.1, 3)
  ns.ShowView("trades")
  local order = {}
  for _, r in ipairs(ns.DealRows()) do order[#order + 1] = r.bought end
  assert(table.concat(order, " ") == "3 1 2", table.concat(order, " "))
end)

wow.check("a price spike doesn't inflate the profit", function()
  fresh(potion())
  scanned("Blackwater", { [3928] = { 5000, 344 } })
  local r = rowOf("consumables", 3928)
  assert(r.sell == 5000 and r.list == 469 and r.spike, "shown, but worked out on the usual price")
end)

wow.check("a flip has to be worth the listings it takes, not just a big percentage", function()
  local p = potion()
  local bw = p.houses.Blackwater.items
  -- Heavy Shot: 1c to 4c, 11,000 of them. Rockshard Pellets: 40c to 89c.
  p.houses.Horde.items[2519] = { 1, 1, 90000, 1, 1, 30000, nil, nil, 176, 14 }
  p.houses.Horde.items[11630] = { 40, 41, 9000, 42, 42, 9000, nil, nil, 176, 14 }
  bw[2519] = { 4, 4, 60000, 4, 4, 33911, nil, nil, 176, 14, nil, 9, 9, 4, 4, 4, NOW }
  bw[11630] = { 89, 89, 9000, 89, 89, 10065, nil, nil, 176, 14, nil, 9, 9, 89, 89, 89, NOW }
  p.consumables.Horde[2] = { 2519, "Blackwater", 1, 1, 4, 2, 1550, 12951, 11028, 26467, 0, nil, 70 }
  p.consumables.Horde[3] = { 11630, "Blackwater", 40, 40, 89, 36, 890, 7011, 1000, 35650, 0, nil, 70 }
  fresh(p)
  C_Item.GetItemInfoInstant = function(id) return id, nil, nil, nil, nil, (id == 2519 or id == 11630) and 6 or 0, 1 end
  assert(rowOf("consumables", 2519) == nil, "Heavy Shot left out")
  local r = rowOf("consumables", 11630)
  assert(r and r.worth.size == 500 and r.worth.listings == 2 and r.lot > 15000, "Rockshard stays")
  SlashCmdList.PATTERNBROKER("worth 0")
  assert(rowOf("consumables", 2519), "/pb worth 0 shows everything")
  SlashCmdList.PATTERNBROKER("worth 10")
  assert(rowOf("consumables", 2519) == nil and ns.db.settings.effort == 1000)
end)

wow.check("your own usual listing size is used once you have listed it 3 times", function()
  fresh(potion())
  buy(1, 100)
  for _, q in ipairs({ 40, 20, 40 }) do table.insert(ns.db.trades[1].posts, { qty = q, state = "listed" }) end
  assert(ns.ListingSize(3928, 477) == 40)
end)

wow.check("filters: one type of item, by the level needed to use it", function()
  local p = potion()
  local kinds = { [1] = { 0, 5, 45 }, [2] = { 0, 5, 35 }, [3] = { 0, 2, 45 }, [4] = { 9, 5, 0 }, [5] = { 4, 4, 54 }, [6] = { 6, 2, 40 }, [3928] = { 0, 1, 35 } }
  for id in pairs(kinds) do
    if id ~= 3928 then
      p.houses.Horde.items[id] = { 1000, 1000, 500, 1000, 1000, 500, nil, nil, 176, 14 }
      p.houses.Blackwater.items[id] = { 9000, 9000, 500, 9000, 9000, 500, nil, nil, 176, 14, nil, 9, 9, 9000, 9000, 9000, NOW }
      table.insert(p.deals.Horde, { id, "Item " .. id, 1000, 9000, 20, 133000, 90, "Sell at Blackwater", {}, "Blackwater", 200, 1800000 })
      if kinds[id][1] == 0 or kinds[id][1] == 6 then table.insert(p.consumables.Horde, { id, "Blackwater", 1000, 1000, 9000, 6650, 6650, 200, 20, 133000, 0, nil, 80 }) end
    end
  end
  fresh(p)
  local loaded = true
  C_Item.GetItemInfoInstant = function(id) local k = kinds[id] or { 7, 0 }; return id, nil, nil, nil, nil, k[1], k[2] end
  C_Item.GetItemInfo = function(id) if loaded and kinds[id] then return "Item " .. id, nil, 1, 1, kinds[id][3] end end
  local function shown(view)
    if view then ns.ShowView(view) end
    local ids = {}
    for _, r in ipairs(ns.DealRows()) do ids[#ids + 1] = r.id end
    table.sort(ids)
    return table.concat(ids, " ")
  end
  local function is(want, view) local got = shown(view); assert(got == want, "wanted " .. want .. ", got " .. got) end
  ns.ShowView("deals")
  ns.SetDealFilter("food"); is("1 2")
  ns.SetDealFilter("food", 45, 45); is("1"); is("1", "consumables")
  ns.SetDealFilter("food", 40); is("1")
  ns.SetDealFilter("elixirs"); is("3")
  ns.SetDealFilter("elixirs", 50); is("")
  ns.SetDealFilter("potions", 30, 40); is("3928")
  ns.SetDealFilter("food"); is("1")                                  -- each type keeps its own levels
  ns.SetDealFilter("ammo"); is("6", "deals"); is("6", "consumables")
  ns.SetDealFilter("ammo", 50); is("")
  ns.SetDealFilter("ammo", 40, 40); is("6")
  ns.SetDealFilter("recipes"); is("4")                               -- chosen in Consumables: goes to Deals
  is("1 2 3 6 3928", "consumables")                                    -- and back shows everything there
  ns.SetDealFilter("gear", 50, 60); is("5")
  loaded = false
  ns.SetDealFilter("gear"); is("")                                                             -- level not loaded yet: not shown as a match
  loaded = true
  is("5", "deals")
  ns.SetDealFilter("all"); assert(#ns.DealRows() >= 6)
end)

-- what the game lists as yours: { auction, item, units, price each, suffix }
local function up(...)
  local list = { ... }
  C_AuctionHouse.GetNumOwnedAuctions = function() return #list end
  C_AuctionHouse.GetOwnedAuctionInfo = function(i)
    local a = list[i]
    return { auctionID = a[1], itemKey = { itemID = a[2], itemSuffix = a[5] or 0 }, quantity = a[3], buyoutAmount = a[4], timeLeftSeconds = 7200, status = 0 }
  end
  wow.fire("OWNED_AUCTIONS_UPDATED")
end
local function spots()
  ns.ShowView("auctions")
  local out = {}
  for _, r in ipairs(ns.DealRows()) do out[#out + 1] = r.where .. ":" .. (r.ahead or "?") end
  return table.concat(out, " ")
end
local function isSpots(want) local got = spots(); assert(got == want, "wanted " .. want .. ", got " .. got) end
local function words(row)
  local t = {}
  for _, l in ipairs(ns.AuctionText(row.auction)) do t[#t + 1] = l[1] end
  return table.concat(t, " ")
end

wow.check("My auctions: green when lowest, yellow with some ahead, red with more than sell in a day", function()
  fresh(potion())                                                    -- potions: Horde sells few or many a day
  local day = ns.Official(3928, "Horde").soldPerDay
  local lots = math.floor(day) + 50
  scanned("Horde", { [3928] = { 200, 20, 210, 40, 220, lots, 230, 5 } })
  up({ 1, 3928, 20, 200 })
  isSpots("lowest:0")                                                -- the 20 at 200 are yours
  up({ 1, 3928, 20, 210 })
  isSpots("some:20")
  assert(words(ns.DealRows()[1]):find("list at " .. ns.Money(199), 1, true), words(ns.DealRows()[1]))
  up({ 1, 3928, 20, 230 })
  isSpots("many:" .. 60 + lots)
end)

wow.check("My auctions: your own cheaper ones aren't ahead of you, and the same price is one row", function()
  fresh(potion())
  scanned("Horde", { [3928] = { 200, 20, 210, 40, 220, 5 } })
  up({ 1, 3928, 20, 200 }, { 2, 3928, 10, 210 }, { 3, 3928, 10, 210 })
  isSpots("lowest:0 lowest:0")
  local two
  for _, r in ipairs(ns.DealRows()) do if r.yours == 210 then two = r end end
  assert(two.left == 20 and two.auction.count == 2 and two.auction.same == 20, "20 of the 40 at 210 are others'")
  up({ 1, 3928, 20, 200 }, { 2, 3928, 10, 220 })
  isSpots("some:40 lowest:0")
end)

wow.check("My auctions: hourly prices alone say cheaper ones exist, not how many", function()
  fresh(potion())
  local low = ns.Official(3928, "Horde").low
  up({ 1, 3928, 20, low + 10 })
  isSpots("some:?")
  up({ 1, 3928, 20, low })
  isSpots("lowest:0")
  up({ 1, 3928, 20, low }, { 2, 3928, 20, low + 10 })                -- the lowest is your own
  isSpots("unknown:? lowest:0")
  up({ 5, 999999, 1, 500 })                                          -- never seen for sale
  isSpots("unknown:?")
end)

wow.check("My auctions: a search brings it up to date, even when the hourly prices are newer than your scan", function()
  fresh(potion())
  up({ 1, 3928, 20, 300 })
  C_AuctionHouse.GetNumCommoditySearchResults = function() return 3 end
  C_AuctionHouse.GetCommoditySearchResultInfo = function(_, i) return { unitPrice = 280 + i * 10, quantity = 7 } end   -- 290, 300, 310
  wow.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 3928)
  isSpots("some:7")
  up({ 1, 3928, 20, 290 })
  isSpots("lowest:0")
  wow.fire("AUCTION_CANCELED", 1)
  isSpots("")
  up({ 2, 2589, 20, 1 })
  assert(not ns.db.myBooks.Horde["3928:0"], "prices of what you no longer have up are dropped")
end)

wow.check("My auctions: another version of random-suffix gear doesn't count as cheaper", function()
  fresh(potion())
  scanned("Horde", { [15000] = { 500, 1, 900, 1 } })
  up({ 1, 15000, 1, 900, 7 })
  isSpots("unknown:?")
  C_AuctionHouse.GetNumItemSearchResults = function() return 1 end
  C_AuctionHouse.GetItemSearchResultInfo = function() return { buyoutAmount = 900, quantity = 1 } end
  wow.fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = 15000, itemSuffix = 7 })
  isSpots("lowest:0")
end)

-- timers that wait, for scans that arrive in parts
local queue
local function clock()
  queue = {}
  C_Timer.After = function(s, fn) queue[#queue + 1] = { s, fn } end
end
local function tick() local q = queue; queue = {}; for _, t in ipairs(q) do if t[1] >= 30 then queue[#queue + 1] = t else t[2]() end end end

wow.check("a huge scan finishes though the server keeps sending updates, a little at a time", function()
  fresh(potion())
  clock()
  local n, reads, most = 60000, 0, 0
  C_AuctionHouse.GetNumReplicateItems = function() return n end
  C_AuctionHouse.GetReplicateItemInfo = function(i)
    reads = reads + 1
    if i == 77 and reads < 60000 then return end                       -- not loaded the first time
    return "Item", nil, 2, nil, nil, nil, nil, nil, nil, 2000 + i, nil, nil, nil, nil, nil, nil, 1000 + i % 7000
  end
  wow.fire("AUCTION_HOUSE_SHOW")
  ns.StartFullScan()
  local steps = 0
  while not (ns.db.scanBooks and ns.db.scanBooks.Horde) and steps < 1000 do
    wow.fire("REPLICATE_ITEM_LIST_UPDATE")                             -- never 2 quiet seconds
    local before = reads
    tick(); steps = steps + 1
    most = math.max(most, reads - before)
  end
  assert(ns.db.scanBooks and ns.db.scanBooks.Horde, "finished")
  assert(most <= 500, "read at once: " .. most)
  local count = 0
  for _ in pairs(ns.db.scanBooks.Horde.items) do count = count + 1 end
  assert(count == 7000 and ns.db.lastScans.Horde.items[1077][3] >= 16, "every item, with the late listing")
end)

wow.check("closing the auction house mid-scan keeps the old prices and says so", function()
  local old = ns.db.scanBooks.Horde
  ns.StartFullScan(); wow.fire("REPLICATE_ITEM_LIST_UPDATE"); tick(); tick()
  wow.prints = {}
  wow.fire("AUCTION_HOUSE_CLOSED")
  for _ = 1, 300 do tick() end
  assert(ns.db.scanBooks.Horde == old and table.concat(wow.prints):find("NOT been updated"))
end)

wow.check("a scan the server ignores is said to have failed", function()
  wow.fire("AUCTION_HOUSE_SHOW")
  queue = {}
  ns.StartFullScan()
  wow.prints = {}
  for _, t in ipairs(queue) do if t[1] >= 30 then t[2]() end end
  assert(table.concat(wow.prints):find("No answer to the full scan"))
end)

wow.check("Check prices now searches once for each thing you have up here, and copes with no answer", function()
  fresh(potion())
  clock()
  wow.fire("AUCTION_HOUSE_SHOW")
  up({ 1, 3928, 20, 300 }, { 2, 3928, 20, 310 }, { 3, 2589, 20, 500 })
  ns.db.myAuctions[9] = { item = 777, qty = 1, price = 5, kind = "Blackwater", posted = NOW, expires = NOW + 7200 }   -- not here
  local asked, ready = {}, false
  C_AuctionHouse.IsThrottledMessageSystemReady = function() return ready end
  C_AuctionHouse.SendSearchQuery = function(key) asked[#asked + 1] = key.itemID end
  C_AuctionHouse.GetNumCommoditySearchResults = function() return 1 end
  C_AuctionHouse.GetCommoditySearchResultInfo = function() return { unitPrice = 290, quantity = 7 } end
  wow.prints = {}
  ns.CheckMyAuctions()
  assert(#asked == 0, "waits until the server is ready")
  ready = true; tick()
  assert(#asked == 1 and ns.CheckProgress() == 1)
  wow.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 424242)               -- somebody else's search
  assert(#asked == 1)
  wow.fire("COMMODITY_SEARCH_RESULTS_UPDATED", asked[1])
  for _ = 1, 4 do tick() end                                         -- the second never answers
  assert(#asked == 2 and asked[1] ~= asked[2], "each once: " .. table.concat(asked, " "))
  assert(not ns.CheckProgress() and table.concat(wow.prints):find("1 didn't answer"), table.concat(wow.prints))
end)

wow.finish()
