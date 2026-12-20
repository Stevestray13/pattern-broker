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
  for _, view in ipairs({ "consumables", "deals", "outliers", "trades" }) do ns.ShowView(view) end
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
  assert(ns.DealRows()[4].running == 4 * 950, "running total grows down the list")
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

wow.finish()
