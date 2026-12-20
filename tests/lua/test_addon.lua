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
end)

wow.check("the deals window opens on every view", function()
  ns.ToggleDealsWindow()
  for _, view in ipairs({ "consumables", "deals", "weekend", "floors", "trades" }) do ns.ShowView(view) end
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
