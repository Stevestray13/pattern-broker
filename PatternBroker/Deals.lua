-- Pattern Broker: the Deals window (consumables, deals, outliers and your trades), shown in two places:
--   * a Deals tab at the bottom of the auction house window, added through LibAHTab (the shared
--     tab library Auctionator uses) so it sits in the same row as Auctionator's tabs;
--   * a movable window you can open anywhere with /pb deals or the minimap button.
-- One panel is moved between the two. Nothing here buys anything: Search only opens the item so
-- you can buy it yourself, and away from the auction house you can save the deals as an
-- Auctionator shopping list for later.
local ADDON, ns = ...

local TAB_ID = "PatternBrokerDeals"
local TAB_TEXT = "Deals"
local TAB_TITLE = "Pattern Broker - Deals"
local ROW_HEIGHT = 22
local NUM_ROWS = 15
local SEARCH_WIDTH = 70
local CALLER_ID = "Pattern Broker"
local LIST_NAME = "Pattern Broker deals"
local KINDS = { "Horde", "Alliance", "Blackwater" }
local VIEWS = {
  deals = {
    { key = "name",   label = "Item",       width = 170, align = "LEFT" },
    { key = "low",    label = "Price now",  width = 80,  align = "RIGHT" },
    { key = "usual",  label = "Price there",  width = 80,  align = "RIGHT" },
    { key = "units",  label = "Buy up to",  width = 60,  align = "RIGHT" },
    { key = "profit", label = "Profit",     width = 90,  align = "RIGHT" },
    { key = "conf",   label = "Conf.",      width = 45,  align = "RIGHT" },
    { key = "why",    label = "Why",        width = 130, align = "LEFT" },
  },
  consumables = {
    { key = "name",      label = "Item",      width = 140, align = "LEFT" },
    { key = "route",     label = "Sell at",   width = 72,  align = "LEFT" },
    { key = "buy",       label = "Buy",       width = 65,  align = "RIGHT" },
    { key = "sell",      label = "Price there", width = 70, align = "RIGHT" },
    { key = "margin",    label = "Gap",       width = 45,  align = "RIGHT" },
    { key = "perDay",    label = "Sold/day",  width = 53,  align = "RIGHT" },
    { key = "qty",       label = "Units",     width = 45,  align = "RIGHT" },
    { key = "lot",       label = "Per listing", width = 70, align = "RIGHT" },
    { key = "dayProfit", label = "Profit",    width = 70,  align = "RIGHT" },
    { key = "cconf",     label = "Conf",      width = 25,  align = "RIGHT" },
  },
  trades = {
    { key = "name",     label = "Item",      width = 130, align = "LEFT" },
    { key = "t",        label = "When",      width = 85,  align = "LEFT" },
    { key = "bought",   label = "Bought",    width = 45,  align = "RIGHT" },
    { key = "paid",     label = "Paid each", width = 70,  align = "RIGHT" },
    { key = "soldN",    label = "Sold",      width = 40,  align = "RIGHT" },
    { key = "soldEach", label = "Got each",  width = 70,  align = "RIGHT" },
    { key = "made",     label = "Profit",    width = 80,  align = "RIGHT" },
    { key = "state",    label = "Status",    width = 75,  align = "LEFT" },
    { key = "reason",   label = "Deal",      width = 60,  align = "LEFT" },
  },
  -- your own auctions that are up, and where each stands (Listings.lua: ns.MyAuctions)
  auctions = {
    { key = "name",    label = "Item",      width = 140, align = "LEFT" },
    { key = "house",   label = "House",     width = 70,  align = "LEFT" },
    { key = "left",    label = "Units",     width = 60,  align = "RIGHT" },
    { key = "yours",   label = "Yours",     width = 70,  align = "RIGHT" },
    { key = "lowest",  label = "Lowest",    width = 70,  align = "RIGHT" },
    { key = "ahead",   label = "Ahead",     width = 50,  align = "RIGHT" },
    { key = "daily",   label = "Sold/day",  width = 55,  align = "RIGHT" },
    { key = "ends",    label = "Ends in",   width = 55,  align = "RIGHT" },
    { key = "spot",    label = "Position",  width = 85,  align = "LEFT" },
  },
  -- unusual moments: an empty house, a price far above or below what it usually sells for (the cloud finds them)
  outliers = {
    { key = "name",     label = "Item",      width = 160, align = "LEFT" },
    { key = "what",     label = "What",      width = 95,  align = "LEFT" },
    { key = "now",      label = "Now",       width = 75,  align = "RIGHT" },
    { key = "avg",      label = "Usually",   width = 75,  align = "RIGHT" },
    { key = "ratio",    label = "x",         width = 40,  align = "RIGHT" },
    { key = "perDay",   label = "Sold/day",  width = 60,  align = "RIGHT" },
    { key = "listAt",   label = "List at",   width = 75,  align = "RIGHT" },
    { key = "otherLow", label = "Other house", width = 75, align = "RIGHT" },
  },
  -- your sales history: one row per item, and one per day (Trades.lua works them out from trades and mail)
  items = {
    { key = "name",     label = "Item",      width = 150, align = "LEFT" },
    { key = "bought",   label = "Bought",    width = 45,  align = "RIGHT" },
    { key = "avgBuy",   label = "Avg buy",   width = 70,  align = "RIGHT" },
    { key = "soldN",    label = "Sold",      width = 45,  align = "RIGHT" },
    { key = "avgSell",  label = "Avg sell",  width = 70,  align = "RIGHT" },
    { key = "received", label = "Received",  width = 80,  align = "RIGHT" },
    { key = "made",     label = "Profit",    width = 80,  align = "RIGHT" },
    { key = "held",     label = "Held",      width = 45,  align = "RIGHT" },
    { key = "roi",      label = "Return",    width = 55,  align = "RIGHT" },
  },
  history = {
    { key = "name",     label = "Day",       width = 150, align = "LEFT" },
    { key = "spent",    label = "Spent",     width = 85,  align = "RIGHT" },
    { key = "received", label = "Received",  width = 85,  align = "RIGHT" },
    { key = "made",     label = "Profit",    width = 85,  align = "RIGHT" },
    { key = "salesN",   label = "Sales",     width = 50,  align = "RIGHT" },
    { key = "buys",     label = "Buys",      width = 45,  align = "RIGHT" },
    { key = "expired",  label = "Expired",   width = 55,  align = "RIGHT" },
  },
}
local VIEW_ORDER = { { "consumables", "Consumables" }, { "deals", "Deals" }, { "outliers", "Outliers" },
                     { "trades", "My trades" }, { "auctions", "My auctions" } }
-- the three ways to look at your trades, switched with small buttons at the top while one of them is open
local TRADE_VIEWS = { { "trades", "Each trade" }, { "items", "By item" }, { "history", "By day" } }
local IS_TRADE_VIEW = { trades = true, items = true, history = true }
local ANY_HOUSE = { trades = true, items = true, history = true, auctions = true }   -- not for one auction house
local ALL_VIEWS = {}                                 -- every view, for the rows' cells
for _, v in ipairs(VIEW_ORDER) do ALL_VIEWS[#ALL_VIEWS + 1] = v end
ALL_VIEWS[#ALL_VIEWS + 1] = { "items" }
ALL_VIEWS[#ALL_VIEWS + 1] = { "history" }
local VIEW_WIDTH = { consumables = 85, deals = 50, outliers = 62, trades = 70, auctions = 82 }
local DEFAULT_SORT = { deals = { "rank", false },
                       trades = { "t", true }, consumables = { "rank", false },
                       items = { "made", true }, history = { "name", false }, outliers = { "rank", false },
                       auctions = { "rank", false } }

-- where your auction stands: what the Position column says, and its colour
local SPOTS = {
  lowest  = { "Lowest",      0.3, 1, 0.3 },
  some    = { "Some ahead",  1, 0.82, 0 },
  many    = { "Many ahead",  1, 0.35, 0.3 },
  unknown = { "Can't tell",  0.6, 0.6, 0.6 },
}

local HEADER_HELP = {
  left     = "Units still for sale, and in brackets how many auctions they are in.",
  yours    = "Your price for one.",
  lowest   = "The lowest price for one there now, from the newest prices the addon has.",
  ahead    = "Units other people list cheaper than yours: these sell first. Your own never count.",
  daily    = "Units sold a day there, all prices.",
  ends     = "Time left on the first of them to end.",
  spot     = "Green: nobody is cheaper. Yellow: some are cheaper. Red: more are cheaper than sell in a day, so yours "
          .. "will probably come back unsold.",
  what     = "Empty: none listed here, though it usually sells 100+ a day. High: the lowest is 1.5x or more what it "
          .. "usually sells for. Low: the lowest is 60% or less of it.",
  now      = "The lowest listed now (for an empty house: when it was last seen).",
  avg      = "What it usually sells for here: the average price of the units that really sold in the last 7 days.",
  ratio    = "The lowest now against what it usually sells for.",
  listAt   = "Empty or high: a price to list yours at (just under the lowest, no more than twice the usual).",
  otherLow = "The lowest at the other auction house: where to buy it for an empty house.",
  avgBuy   = "What you paid for one, on average, over all your purchases of it.",
  avgSell  = "What you received for one after the auction house cut, on average, from your \"Auction successful\" mail.",
  received = "Gold received from sales after the auction house cut (from your mail).",
  made     = "Profit: received, less what the units that sold cost you. Things you never bought (farmed, crafted) count in full.",
  held     = "Units you bought that haven't sold yet.",
  roi      = "Return: profit as a share of what the sold units cost you.",
  spent    = "Gold spent buying at the auction house that day.",
  salesN   = "\"Auction successful\" mails that day.",
  buys     = "Purchases that day.",
  expired  = "Your auctions that came back unsold (expired or cancelled) that day.",
  low    = "The cheapest listing to buy. For a craft: what the materials for one cost.",
  usual  = "The lowest price at the auction house to sell it at, right now. Profit is worked out on listing yours 1c "
        .. "under it. Click a row to see how it was worked out.",
  units  = "How many to buy (or craft): never more than about 2 days of sales, by your own selling speed once you have "
        .. "sold it 3 times, less any you still have unsold.",
  lot    = "What you make each time you list some, at the number you usually list. Flips that earn less than your time for "
        .. "each listing (10s; /pb worth changes it) are left out.",
  t      = "When you bought it. Click to sort: newest first, again for oldest first.",
  profit = "If all of them sell at 1c under the price there, after the auction house cut (5%; 15% at Blackwater).",
  conf   = "Confidence, 0-100: days of history, how often it sells, how steady its price is, how long sales were "
        .. "watched, and how sure the reason is.",
  why    = "The main reason it is listed; +2 means two more reasons agree. Click a row for all the reasons. "
        .. "Green: very high volume (1,000+ sell a day at the price). Gold: high volume (100+ a day).",
  bought    = "Units you bought.",
  paid      = "What you paid for each.",
  soldN     = "Units sold so far, from your auction mail.",
  soldEach  = "What you got for each one sold, after the auction house cut.",
  made      = "Profit so far: money from what sold, minus what those units cost and any deposits lost "
           .. "on expired or cancelled listings. Units not yet sold don't count yet.",
  state     = "Holding: not listed yet. Listed: on the auction house. Sold: all gone.",
  reason    = "The deal it was bought for. \"Own pick\": it wasn't on the deals list.",
  route     = "The other auction house, where it sells for more. \"(none)\": none listed there now, so yours "
           .. "would set the price.",
  buy       = "The cheapest listing here, and up to what price to buy (still at least 5% profit after the cut).",
  sell      = "The lowest price at the other auction house right now. Profit is worked out on listing yours 1c under "
           .. "it. Orange: far above what it usually sells for, so profit uses the usual price instead.",
  margin    = "How much more you get there after the auction house cut (5%; 15% at Blackwater) than you pay here.",
  perDay    = "Units a day that sell there at that price or more.",
  qty       = "How many to buy: at most a day of its sales there, half of what's listed there, and room "
           .. "behind what's already listed there at your price.",
  dayProfit = "Profit on those units: the price gap times the volume. The list is ranked by this.",
  cconf     = "Confidence, 0-100, in the price and sales there.",
}

-- Volume, graded as the companion grades it: units a day sold at the deal's price where you sell.
-- High volume items rank higher (boost) and their reason is coloured.
function ns.VolumeOf(perDay)
  if perDay >= 1000 then return { label = "Very high volume", boost = 1.5, color = { 0.3, 1, 0.3 } } end
  if perDay >= 100 then return { label = "High volume", boost = 1.25, color = { 1, 0.82, 0 } } end
  return nil
end

local panel, ahHost, window
local rows = {}
local deals = {}              -- the rows of the current view
local kind
local view = "consumables"             -- the app focuses on consumable flips: they open first
local sortKey, sortDesc = "rank", false
local skipped = 0                      -- flips left out because they earn too little for the listings they take
local waitingForNames = false
local refreshQueued = false

---------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------
local function official()
  local data = PatternBroker_Official
  if type(data) == "table" then return data end
end

local function availableKinds()
  local out, data = {}, official()
  if data and type(data.houses) == "table" then
    for _, k in ipairs(KINDS) do
      if data.houses[k] then out[#out + 1] = k end
    end
  end
  return out
end

local function itemInfo(id, fallbackName)
  local name, quality, _
  if C_Item and C_Item.GetItemInfo then name, _, quality = C_Item.GetItemInfo(id) end
  if not name and GetItemInfo then name, _, quality = GetItemInfo(id) end
  local icon = (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id))
    or (GetItemIcon and GetItemIcon(id))
  return name or fallbackName, quality, icon
end

---------------------------------------------------------------------------
-- Filters for the Deals and Consumables lists: one type of item, and the level needed to use it
---------------------------------------------------------------------------
local FILTERS = {               -- key, button, has levels, the game's item types
  { key = "all",     label = "All" },
  { key = "food",    label = "Food",    levels = true, match = function(c, sub) return c == 0 and sub == 5 end },
  { key = "elixirs", label = "Elixirs", levels = true, match = function(c, sub) return c == 0 and (sub == 2 or sub == 3) end },
  { key = "potions", label = "Potions", levels = true, match = function(c, sub) return c == 0 and sub == 1 end },
  { key = "ammo",    label = "Ammo",    levels = true, match = function(c) return c == 6 end },      -- arrows, bullets
  { key = "recipes", label = "Recipes", dealsOnly = true, match = function(c) return c == 9 end },
  { key = "gear",    label = "Gear",    levels = true, dealsOnly = true, match = function(c) return c == 2 or c == 4 end },
}
local FILTER_VIEW = { deals = true, consumables = true }
local filteredOut = 0                  -- rows the filter hid

-- What is chosen, kept between sessions: { type = key, levels = { [key] = { min, max } } }
local function filterState()
  local st = ns.db.settings
  st.filter = st.filter or { type = "all" }
  st.filter.levels = st.filter.levels or {}
  local chosen = FILTERS[1]
  for _, f in ipairs(FILTERS) do if f.key == st.filter.type then chosen = f end end
  local range = st.filter.levels[chosen.key]
  if not range then range = {}; st.filter.levels[chosen.key] = range end
  return chosen, range, st.filter
end

-- Whether an item passes. Second result: true when the game hasn't loaded its level yet.
local function passesFilter(id)
  local f, range = filterState()
  if not f.match then return true end
  local saved = ns.db.itemInfo and ns.db.itemInfo[id]
  local class, sub
  if C_Item and C_Item.GetItemInfoInstant then class, sub = select(6, C_Item.GetItemInfoInstant(id)) end
  if not class and saved then class, sub = saved[1], saved[2] end
  if not f.match(class, sub) then return false end
  if not f.levels or not (range.min or range.max) then return true end
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local level = get and select(5, get(id)) or saved and saved[6]
  if not level then
    if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
    return false, true
  end
  return level >= (range.min or 0) and level <= (range.max or 999)
end

-- "Food for level 45", for the message when nothing is left
local function filterText()
  local f, r = filterState()
  local text = f.label
  if f.levels and r.min and r.min == r.max then text = text .. " for level " .. r.min
  elseif f.levels and r.min and r.max then text = string.format("%s for levels %d to %d", text, r.min, r.max)
  elseif f.levels and r.min then text = string.format("%s for level %d and up", text, r.min)
  elseif f.levels and r.max then text = string.format("%s for up to level %d", text, r.max) end
  return text
end

local function hours(t)
  local h = (t - ns.now()) / 3600
  return h >= 1 and string.format("%d h", math.floor(h + 0.5)) or string.format("%d min", math.max(0, math.floor(h * 60 + 0.5)))
end

-- My auctions view: what you have up at every house, the ones furthest behind first
local function loadAuctions()
  wipe(deals)
  local missing = false
  for i, g in ipairs(ns.MyAuctions()) do
    local name, quality, icon = itemInfo(g.item)
    if not name then missing = true end
    deals[#deals + 1] = {
      rank = i, id = g.item, name = name or ("item " .. g.item), named = name ~= nil, quality = quality, icon = icon,
      house = g.kind, left = g.units, yours = g.price, lowest = g.low, ahead = g.ahead, daily = g.perDay, ends = g.ends,
      spot = -g.order, where = g.spot, auction = g,
    }
  end
  return missing
end

-- My trades view: every trade, from any auction house, newest first
local function loadTrades()
  wipe(deals)
  for i, t in ipairs(ns.db.trades or {}) do
    local profit, left, status, each = ns.TradeState(t)
    local name, quality, icon = itemInfo(t.item, t.name)
    deals[#deals + 1] = {
      rank = i, id = t.item, name = name or ("item " .. t.item), named = name ~= nil, quality = quality, icon = icon,
      t = t.t, bought = t.qty, paid = math.floor(each + 0.5), soldN = t.sold,
      soldEach = t.sold > 0 and math.floor(t.got / t.sold + 0.5) or nil, made = profit, state = status,
      reason = t.why or "Own pick", trade = t, left = left,
    }
  end
  return false
end

-- Outliers at this house, strongest first (the cloud works them out each hour)
local WHAT = { empty = "Empty here", high = "Unusually high", low = "Unusually low" }
local function loadOutliers()
  wipe(deals)
  local data = official()
  local list = data and type(data.outliers) == "table" and data.outliers[kind] or {}
  local missing = false
  for i, row in ipairs(list) do
    local o = ns.FreshOutlier(row, kind)        -- nil: your newer scan shows it isn't unusual any more
    if o then
    -- o = { "empty"/"high"/"low", item, now, usual, ratio per mille, sold a day, units, other house, its lowest,
    --   last seen, list at }
    local name, quality, icon = itemInfo(o[2])
    if not name then missing = true end
    deals[#deals + 1] = {
      rank = i, id = o[2], name = name or ("item " .. o[2]), named = name ~= nil, quality = quality, icon = icon,
      kindOf = o[1], what = WHAT[o[1]] or o[1], now = o[3], avg = o[4], ratio = (o[5] or 0) / 1000, perDay = o[6] or 0,
      units = o[7] or 0, other = o[8], otherLow = o[9], seen = o[10], listAt = o[11],
    }
    end
  end
  return missing
end

-- Your sales history by item: what you bought and sold of each, and the gold it made you
local function loadItems()
  wipe(deals)
  for i, r in ipairs(ns.TradeItems()) do
    local name, quality, icon = r.item and itemInfo(r.item, r.name)
    deals[#deals + 1] = {
      rank = i, id = r.item, name = name or r.name or ("item " .. tostring(r.item)), named = name ~= nil or not r.item,
      quality = quality, icon = icon, bought = r.bought, avgBuy = r.avgBuy, soldN = r.sold, avgSell = r.avgSell,
      received = r.received, made = r.profit, held = r.held, roi = r.roi, itemRow = r,
    }
  end
  return false
end

-- Your sales history by day, newest first
local function loadHistory()
  wipe(deals)
  for i, d in ipairs(ns.TradeDays()) do
    deals[#deals + 1] = {
      rank = i, name = d.label, named = true, key = d.key, spent = d.spent, received = d.received, made = d.profit,
      salesN = d.sales, buys = d.buys, expired = d.expired, running = d.running, dayRow = d,
    }
  end
  return false
end

-- The deals are from the last hourly data the companion wrote, which can be an hour old or more. Where your
-- own scan or search of an item is newer, the deal is checked against it: the price to buy here, and for a
-- flip the price at the house to sell at. A deal that no longer makes money is marked "Gone" and sinks.
local cutAt = ns.Cut
local scanUsed                          -- the scan the deals list was last worked out from, if any
local GONE_UNDER = 2000                -- copper: 20s, the least profit a flip is listed for
-- A flip row of the hourly data (see write_lua), worked out again from your newer prices
function ns.FreshDeal(d, buyAt)
  return ns.FreshFlip({ id = d[1], buyAt = buyAt, sellAt = d[10], buy = d[3] or 0, buyTo = d[3] or 0, sell = d[4] or 0,
    units = d[5] or 0, profit = d[6] or 0, perDay = tonumber(d[11]) or 0, share = 0.85, minProfit = GONE_UNDER })
end

local function recheck(row, d)
  if not d[10] then                          -- not a flip: only the price to buy at can be checked
    local now = ns.LatestPrice(d[1], kind)
    if now and now.mine and now.low then
      row.low = now.low
      row.profit = math.max(0, math.floor((row.usual * (1 - cutAt(kind)) - now.low) * row.units + 0.5))
    end
    return
  end
  local f = ns.FreshDeal(d, kind)
  row.low, row.usual, row.list, row.units, row.profit = f.buy, f.sell, f.list, f.units, f.profit
  row.own, row.there, row.spike, row.noneHere = f.own, f.there, f.spike, f.here and f.here.none
  row.fresh = true
  if f.enough then
    row.gone, row.why = true, string.format("You have %d", f.own.held)
  elseif f.gone then
    row.gone = true
    row.why = row.noneHere and "Gone (none listed)" or "Gone (now " .. ns.Money(row.low) .. ")"
    table.insert(row.reasons, 1, "Checked against the newest prices: " .. (row.noneHere and "none are listed here now."
      or "it costs " .. ns.Money(row.low) .. " here and would sell for about " .. ns.Money(row.list) .. " at " .. d[10]
      .. ", so less than 20s is left after the cut."))
  end
end

-- Flips worked out from your own full scan of this auction house, straight away: every price level of the
-- cheapest listings here comes from the scan; the other house's side (what it sells for there, how many sell a
-- day at that price) from the hourly data, or your own scan there if that is newer. The same rules as the
-- cloud's deals: at least 20s profit, at most a day of sales there and half of what is listed there (and all
-- sold within 2 days, counting what's listed there already at that price), and cheap
-- slow items left out unless it's armour or a weapon bought well under its price.
local MIN_PROFIT, CHEAP, SLOW, GEAR_VALUE, GEAR_SHARE, MAX_DAYS = 2000, 20000, 10, 50000, 0.6, 2
local function scanFlips(here, books, official)
  local other = here == "Blackwater" and (UnitFactionGroup("player") or "Horde") or "Blackwater"
  local cut = cutAt(other)
  local known = {}                                   -- the hourly data's own flip rows, for their volume figures
  for _, d in ipairs(official or {}) do known[d[1]] = d end
  local out = {}
  for id, flat in pairs(books.items or {}) do
    local o = ns.Official(id, other)
    if o and not o.mixed and (o.soldPerDay or 0) >= 1 and o.low then
      local low = o.low
      flat = ns.LatestLevels(id, here) or {}         -- with any search of it since the scan
      local d = known[id]
      local hourly = d and d[10] == other and d[4] or nil
      local there = ns.LatestPrice(id, other)
      local scanned, empty = there and there.mine, there and there.none
      if scanned and not empty then low = there.low end
      -- what yours would sell for: 1c under the lowest there, or the hourly data's figure with none listed
      local resale, share, spike = nil, 1, false
      if empty then resale = hourly or math.min(low, o.avg14 or low, o.avg3 or low)
      else resale, share, spike = ns.ListPrice(id, other, low, hourly) end
      -- units a day sold there at that price or more: the hourly data's figure for this flip if it has one,
      -- otherwise half its sales when sales there average at least that price
      local perDay = d and d[10] == other and tonumber(d[11]) or nil
      if not perDay then
        local avg = o.sale24 or o.sale7d
        perDay = (avg and avg >= resale * 0.98) and o.soldPerDay * 0.5 or 0
      end
      -- consumables (and ammunition) selling under 150 a day there, all prices, aren't worth trading
      local itemClass = C_Item and C_Item.GetItemInfoInstant and select(6, C_Item.GetItemInfoInstant(id))
      if (itemClass == 0 or itemClass == 6) and (o.soldPerDay or 0) < 150 then perDay = 0 end
      perDay = perDay * share
      if perDay >= 1 then
        local net = resale * (1 - cut)
        -- listings already there at or under that price sell first, so yours must clear within MAX_DAYS
        -- counting them: from your scan there when it's newer, else the hourly flip's own (already sized) units,
        -- else everything listed there (the price is no higher than its lowest, so those all go first)
        local ahead
        local tb = scanned and ns.LatestLevels(id, other)
        if tb then
          ahead = 0
          for i = 1, #tb, 2 do if tb[i] <= resale then ahead = ahead + tb[i + 1] end end
        end
        local listed = there and there.units or o.units or 0
        local limit
        if empty then
          limit = math.floor(perDay / 2)              -- none there: half a day of sales, others relist before long
        else
          limit = math.floor(math.min(perDay, listed / 2, ahead and (perDay * MAX_DAYS - ahead) or math.huge))
          if not ahead then
            if hourly then limit = math.min(limit, tonumber(d[5]) or 0)
            else limit = math.min(limit, math.floor(perDay * MAX_DAYS - listed)) end
          end
        end
        -- your own sales: no more than you sell in 2 days, less what you still have
        local own = ns.OwnSales(id, other)
        local market = limit
        if own then limit = own.room and math.min(limit, own.room) or math.max(0, limit - own.held) end
        if d and market > 0 and limit <= 0 and flat[1] and flat[1] <= net * 0.85 then
          out[#out + 1] = { id = id, low = flat[1], usual = not empty and low or nil, list = math.floor(resale + 0.5), units = 0,
            profit = 0, conf = 0, gone = true, why = string.format("You have %d", own.held), sellAt = other, reasons = {},
            own = own, there = there, fresh = true }
        end
        local units, profit, first, top = 0, 0, nil, nil
        for i = 1, #flat, 2 do
          local price, qty = flat[i], flat[i + 1]
          if price > net * 0.85 or units >= limit then break end
          local n = math.min(qty, limit - units)
          units, profit, first, top = units + n, profit + (net - price) * n, first or price, price
        end
        profit = math.floor(profit + 0.5)
        local classID = C_Item and C_Item.GetItemInfoInstant and select(6, C_Item.GetItemInfoInstant(id))
        local gear = (classID == 2 or classID == 4) and resale >= GEAR_VALUE and first and first <= resale * GEAR_SHARE
        local keep = units > 0 and (gear or (profit >= MIN_PROFIT and not (perDay < SLOW and resale < CHEAP)))
        if keep then
          out[#out + 1] = {
            id = id, low = first, usual = not empty and low or nil, list = math.floor(resale + 0.5),
            own = own, there = there, spike = spike, fresh = true, units = units, profit = profit,
            conf = d and d[7] or 50, why = "Sell at " .. other, fromScan = true, sellAt = other,
            volume = ns.VolumeOf(perDay), perDay = perDay,
            reasons = {
              string.format("From your scan %s: buy %d here, %s%s.", ns.Ago(books.t), units, ns.Money(first),
                top ~= first and (" to " .. ns.Money(top)) or " each"),
              string.format("After the %d%% cut you keep %s each.", cut * 100, ns.Money(math.floor(net + 0.5))),
              string.format("About %s a day sell there at that price or more%s.", perDay >= 10 and
                string.format("%d", math.floor(perDay + 0.5)) or string.format("%.1f", perDay),
                d and "" or " (estimated from its average sale price)"),
              "Buy here, take them to " .. other .. " and list them there.",
            },
          }
        end
      end
    end
  end
  return out
end

-- Fills `deals` from the companion's file. Returns true if some item names aren't cached yet.
-- Consumables view: every consumable and ammunition flip from this house to the other, ranked by profit a day
-- (the price gap after the cut times the units a day that sell there), from the companion's list
local function loadConsumables()
  wipe(deals)
  skipped, filteredOut = 0, 0
  local data = official()
  local list = data and type(data.consumables) == "table" and data.consumables[kind] or {}
  local missing = false
  for i, c in ipairs(list) do
    -- c = { item, sell at, buy from, buy to, sell for, net each, margin per mille, sold a day there at the price,
    --   units, profit, listed there at or under the price, 1 if sold out there, confidence }
    local pass, loading = passesFilter(c[1])
    if loading then missing = true end
    if not pass then filteredOut = filteredOut + 1 else
    local name, quality, icon = itemInfo(c[1])
    if not name then missing = true end
    -- where your own scan or search is newer, at either house, the row is worked out again from it
    local f = ns.FreshFlip({ id = c[1], buyAt = kind, sellAt = c[2], buy = c[3], buyTo = c[4], sell = c[5], netEach = c[6],
      margin = (c[7] or 0) / 1000, units = c[9] or 0, profit = c[10] or 0, perDay = c[8] or 0, ahead = c[11] or 0,
      soldOut = c[12] == 1, share = 0.95, minProfit = 100 })
    local noneHere = f.here and f.here.none
    local w = not f.gone and ns.Worth(c[1], f.units, f.profit, f.perDay) or nil
    if w and not w.ok then skipped = skipped + 1 else
    deals[#deals + 1] = {
      worth = w, lot = w and w.per, score = w and w.worth * ns.ProvenFactor(f.own) or -1,
      rank = i, id = c[1], name = name or ("item " .. c[1]), named = name ~= nil, quality = quality, icon = icon,
      sellAt = c[2], route = f.enough and string.format("Have %d", f.own.held) or f.gone and (noneHere and "None here" or "No profit") or c[2] .. (f.soldOut and " (none)" or ""),
      buy = f.buy, buyTo = f.buyTo, sell = f.sell, list = f.list, spike = f.spike, own = f.own, enough = f.enough, netEach = f.netEach, margin = f.margin, perDay = c[8] or 0,
      qty = f.units, dayProfit = f.profit, ahead = f.ahead or 0, soldOut = f.soldOut, cconf = c[13] or 0,
      volume = ns.VolumeOf(c[8] or 0), gone = f.gone, noneHere = noneHere, here = f.here, there = f.there,
    }
    end
    end
  end
  -- best first: what it makes less your time for the listings, lifted for items you already sell reliably
  table.sort(deals, function(a, b) if a.score == b.score then return a.rank < b.rank end return a.score > b.score end)
  for i, d in ipairs(deals) do d.rank = i end
  return missing
end

local function loadDeals()
  if view == "consumables" then return loadConsumables() end
  if view == "trades" then return loadTrades() end
  if view == "auctions" then return loadAuctions() end
  if view == "items" then return loadItems() end
  if view == "outliers" then return loadOutliers() end
  if view == "history" then return loadHistory() end
  wipe(deals)
  local data = official()
  local list = data and type(data.deals) == "table" and data.deals[kind] or {}
  local missing = false
  skipped, filteredOut = 0, 0
  local function add(id, fallback, row)
    local pass, loading = passesFilter(id)
    if loading then missing = true end
    if not pass then filteredOut = filteredOut + 1; return end
    if row.sellAt and not row.gone then              -- flips only: is it worth the listings it takes?
      row.worth = ns.Worth(id, row.units, row.profit, row.perDay)
      if not row.worth.ok then skipped = skipped + 1; return end
    end
    local name, quality, icon = itemInfo(id, fallback)
    if not name then
      missing = true
      if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
    end
    row.id, row.name, row.named, row.quality, row.icon = id, name or ("item " .. id), name ~= nil, quality, icon
    deals[#deals + 1] = row
  end
  local snap = data and data.houses and data.houses[kind] and data.houses[kind].snapshot or 0
  -- a full scan of this house newer than the hourly data: the flips come from the scan instead
  local books = ns.db.scanBooks and ns.db.scanBooks[kind]
  scanUsed = books and (books.t or 0) > snap and books or nil
  if scanUsed then
    local found = {}
    for _, row in ipairs(scanFlips(kind, books, list)) do found[row.id] = true; add(row.id, nil, row) end
    for _, d in ipairs(list) do                      -- the hourly data's flips the scan no longer supports
      if not found[d[1]] and d[10] then
        local flat = ns.LatestLevels(d[1], kind)
        local there = ns.LatestPrice(d[1], d[10])
        add(d[1], d[2], { low = flat and flat[1] or 0, usual = there and there.low, there = there, sellAt = d[10], noneHere = not flat, units = 0, profit = 0, conf = 0, gone = true,
          why = flat and ("Gone (now " .. ns.Money(flat[1]) .. ")") or "Gone (none listed)",
          reasons = { "Your scan " .. ns.Ago(books.t) .. (flat and (" finds it at " .. ns.Money(flat[1])
            .. " here: less than 20s to make at " .. d[10] .. " for the number that sells.") or " finds none listed here any more.") } })
      end
    end
    list = {}
  end
  for _, d in ipairs(list) do
    -- d = { itemID, name, lowest, sell for, units to buy, expected profit, confidence, why, {reasons},
    --   flips only: house to sell at, units a day sold there at the price or more, their value a day }
    local row = { low = d[3] or 0, usual = d[4] or 0, units = d[5] or 0, profit = d[6] or 0, conf = d[7] or 0,
                  why = d[8] or "Dip", reasons = {}, volume = ns.VolumeOf(tonumber(d[11]) or 0), sellAt = d[10],
                  perDay = tonumber(d[11]) or 0 }
    for _, r in ipairs(type(d[9]) == "table" and d[9] or {}) do row.reasons[#row.reasons + 1] = r end   -- a copy
    recheck(row, d)
    add(d[1], d[2], row)
  end
  -- Crafts for this character's professions
  local mine = ns.MyProfessions and ns.MyProfessions() or {}
  local crafts = data and type(data.crafts) == "table" and data.crafts[kind] or {}
  for _, c in ipairs(crafts) do
    -- c = { item, name, recipe, profession id, cost per item, sell for, units, profit, confidence, why, {reasons} }
    local prof = c[4]
    if prof and mine[prof] then
      local state = ns.RecipeState(prof, c[1])
      local profName = ns.PROFESSION_NAMES[prof] or "your profession"
      local first, why, conf = nil, "Craft", c[9] or 0
      if state == "known" then
        first = "You know this recipe."
      elseif state == "unknown" then
        why, conf = "Craft (learn it)", math.floor(conf * 0.7 + 0.5)
        first = "You have " .. profName .. " but this recipe wasn't in your profession window: learn it first."
      else
        why = "Craft (check)"
        first = "Open your " .. profName .. " window once, so Pattern Broker can see which recipes you know."
      end
      local reasons = { first }
      for _, r in ipairs(type(c[11]) == "table" and c[11] or {}) do reasons[#reasons + 1] = r end
      add(c[1], c[2], { low = c[5] or 0, usual = c[6] or 0, units = c[7] or 0, profit = c[8] or 0, conf = conf,
                        why = why, reasons = reasons, craft = true })
    end
  end
  -- one ranking for everything: expected profit times confidence, lifted for items that sell in bulk
  local function score(d) return d.gone and -1 or (d.worth and d.worth.worth * ns.ProvenFactor(d.own) or d.profit) * d.conf * (d.volume and d.volume.boost or 1) end
  table.sort(deals, function(a, b) return score(a) > score(b) end)
  for i, d in ipairs(deals) do d.rank = i end
  return missing
end

local function sortDeals()
  table.sort(deals, function(a, b)
    local x, y = a[sortKey], b[sortKey]
    if sortKey == "name" and view == "history" then
      x, y = a.key, b.key                              -- days by date ("2026-12-19"), not by their names
    elseif sortKey == "name" then
      x, y = x:lower(), y:lower()
    elseif x == nil or y == nil then                   -- no figure: always last
      if x == y then return a.rank < b.rank end
      return y == nil
    end
    if x == y then return a.rank < b.rank end
    if sortDesc then return x > y end
    return x < y
  end)
end

---------------------------------------------------------------------------
-- Searching (never buys)
---------------------------------------------------------------------------
local function auctionatorAPI()
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if api and api.MultiSearchExact then return api end
end

local function atAuctionHouse()
  return AuctionHouseFrame ~= nil and AuctionHouseFrame:IsShown()
end

-- Names of all deals, and how many were left out because WoW hasn't loaded them yet.
local function dealNames()
  local names, skipped = {}, 0
  for _, d in ipairs(deals) do
    if not d.named then
      local name = itemInfo(d.id)
      if name then d.name, d.named = name, true end
    end
    if d.named then names[#names + 1] = d.name else skipped = skipped + 1 end
  end
  if skipped > 0 then
    ns.Print(string.format("%d item(s) left out: their names haven't loaded yet. Try again in a moment.", skipped))
  end
  return names
end

-- Saves every deal as an exact-match Auctionator shopping list (works away from the AH).
local function saveShoppingList()
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if not (api and api.CreateShoppingList and api.ConvertToSearchString) then return end
  local terms = {}
  local names = dealNames()
  for _, name in ipairs(names) do
    local ok, s = pcall(api.ConvertToSearchString, CALLER_ID, { searchString = name, isExact = true })
    terms[#terms + 1] = ok and s or name
  end
  if #terms == 0 then return end
  if pcall(api.CreateShoppingList, CALLER_ID, LIST_NAME, terms) then
    ns.Print(string.format("Saved %d deals as the Auctionator shopping list \"%s\".", #terms, LIST_NAME))
  else
    ns.Print("Couldn't save the Auctionator shopping list.")
  end
end

local function blizzardSearch(name)
  local ok = pcall(function()
    local buyTab = AuctionHouseFrame.BuyTab or _G.AuctionHouseFrameBuyTab
    if buyTab then buyTab:Click() end
    local bar = AuctionHouseFrame.SearchBar
    bar.SearchBox:SetText('"' .. name .. '"')
    bar:StartSearch()
  end)
  if not ok then ns.Print("Couldn't start the search. Type the item name in the Buy tab.") end
end

-- Opens the item in Auctionator's Shopping tab, or Blizzard's Buy tab without Auctionator.
-- Shift-click always uses Blizzard's Buy tab.
local function searchItems(names)
  if #names == 0 then return end
  local api = auctionatorAPI()
  if api and not IsShiftKeyDown() then
    if pcall(api.MultiSearchExact, CALLER_ID, names) then return end
  end
  blizzardSearch(names[1])
end

local function searchDeal(d)
  if not d then return end
  if not atAuctionHouse() then ns.Print("Open the auction house to search for this item."); return end
  if not d.named then
    local name = itemInfo(d.id)
    if not name then ns.Print("That item's name hasn't loaded yet. Try again in a moment."); return end
    d.name, d.named = name, true
  end
  searchItems({ d.name })
end

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------
local function confColor(c)
  if c >= 70 then return 0.3, 1, 0.3 end
  if c >= 40 then return 1, 0.82, 0 end
  return 0.6, 0.6, 0.6
end

local function perDayText(v)
  if v >= 10 then return string.format("%d", math.floor(v + 0.5)) end
  return string.format("%.1f", v)
end

-- The lowest price at the house to sell at: "none" when it is sold out there, orange for a price spike
local function setPriceThere(fs, price, spike)
  fs:SetText(price and ns.Money(price) or "none")
  if spike then fs:SetTextColor(1, 0.55, 0.2) else fs:SetTextColor(1, 1, 1) end
end

local function fillConsumableRow(row, d)
  local cells = row.cells.consumables
  cells.route:SetText(d.route)
  if d.gone then cells.route:SetTextColor(0.6, 0.6, 0.6)
  elseif d.soldOut then cells.route:SetTextColor(0.3, 1, 0.3) else cells.route:SetTextColor(1, 1, 1) end
  cells.buy:SetText(d.noneHere and "none" or ns.Money(d.buy))
  setPriceThere(cells.sell, d.sell, d.spike)
  cells.margin:SetText(d.gone and "-" or ns.Percent(d.margin))
  cells.perDay:SetText(perDayText(d.perDay))
  if d.volume then cells.perDay:SetTextColor(unpack(d.volume.color)) else cells.perDay:SetTextColor(1, 1, 1) end
  cells.qty:SetText(tostring(d.qty))
  cells.lot:SetText(d.lot and ns.Money(d.lot) or "-")
  cells.dayProfit:SetText(ns.Money(d.dayProfit))
  cells.cconf:SetText(tostring(d.cconf))
  cells.cconf:SetTextColor(confColor(d.cconf))
end

local function fillAuctionRow(row, d)
  local cells, g, look = row.cells.auctions, d.auction, SPOTS[d.where]
  cells.house:SetText(d.house)
  cells.left:SetText(g.count > 1 and string.format("%d (%d)", d.left, g.count) or tostring(d.left))
  cells.yours:SetText(d.yours and ns.Money(d.yours) or "no buyout")
  cells.lowest:SetText(d.lowest and ns.Money(d.lowest) or "-")
  cells.ahead:SetText(g.ahead and g.ahead .. (g.more and "+" or "") or "?")
  cells.daily:SetText(d.daily and perDayText(d.daily) or "?")
  cells.ends:SetText(d.ends and hours(d.ends) or "?")
  cells.spot:SetText(look[1])
  for _, key in ipairs({ "yours", "ahead", "spot" }) do cells[key]:SetTextColor(look[2], look[3], look[4]) end
  row.tint:SetColorTexture(look[2], look[3], look[4], d.where == "unknown" and 0.04 or 0.13)
end

local function fillTradeRow(row, d)
  local cells = row.cells.trades
  cells.t:SetText(date("%d %b %H:%M", d.t))
  cells.bought:SetText(tostring(d.bought))
  cells.paid:SetText(ns.Money(d.paid))
  cells.soldN:SetText(tostring(d.soldN))
  cells.soldEach:SetText(d.soldEach and ns.Money(d.soldEach) or "-")
  local m = d.made or 0
  cells.made:SetText((m < 0 and "-" or "") .. ns.Money(math.abs(m)))
  if d.soldN == 0 and m == 0 then cells.made:SetTextColor(0.6, 0.6, 0.6)
  elseif m >= 0 then cells.made:SetTextColor(0.3, 1, 0.3) else cells.made:SetTextColor(1, 0.45, 0.35) end
  cells.state:SetText(d.state)
  cells.reason:SetText(d.reason)
end

local function signedMoney(fs, m)
  m = m or 0
  fs:SetText((m < 0 and "-" or "") .. ns.Money(math.abs(m)))
  if m > 0 then fs:SetTextColor(0.3, 1, 0.3) elseif m < 0 then fs:SetTextColor(1, 0.45, 0.35) else fs:SetTextColor(0.6, 0.6, 0.6) end
end

local function fillOutlierRow(row, d)
  local cells = row.cells.outliers
  cells.what:SetText(d.what)
  if d.kindOf == "low" then cells.what:SetTextColor(0.3, 1, 0.3)
  elseif d.kindOf == "empty" then cells.what:SetTextColor(1, 0.82, 0) else cells.what:SetTextColor(1, 0.55, 0.45) end
  cells.now:SetText(d.kindOf == "empty" and "none" or ns.Money(d.now or 0))
  cells.avg:SetText(ns.Money(d.avg or 0))
  cells.ratio:SetText(d.kindOf == "empty" and "-" or string.format("%.1f", d.ratio))
  cells.perDay:SetText(perDayText(d.perDay))
  cells.listAt:SetText(d.listAt and ns.Money(d.listAt) or "-")
  cells.otherLow:SetText(d.otherLow and ns.Money(d.otherLow) or "-")
end

local function fillItemRow(row, d)
  local cells = row.cells.items
  cells.bought:SetText(d.bought > 0 and tostring(d.bought) or "-")
  cells.avgBuy:SetText(d.avgBuy and ns.Money(math.floor(d.avgBuy + 0.5)) or "-")
  cells.soldN:SetText(tostring(d.soldN))
  cells.avgSell:SetText(d.avgSell and ns.Money(math.floor(d.avgSell + 0.5)) or "-")
  cells.received:SetText(ns.Money(d.received))
  signedMoney(cells.made, d.made)
  cells.held:SetText(d.held > 0 and tostring(d.held) or "-")
  cells.roi:SetText(d.roi and string.format("%+d%%", math.floor(d.roi * 100 + 0.5)) or "-")
end

local function fillHistoryRow(row, d)
  local cells = row.cells.history
  cells.spent:SetText(d.spent > 0 and ns.Money(d.spent) or "-")
  cells.received:SetText(d.received > 0 and ns.Money(d.received) or "-")
  signedMoney(cells.made, d.made)
  cells.salesN:SetText(tostring(d.salesN))
  cells.buys:SetText(tostring(d.buys))
  cells.expired:SetText(d.expired > 0 and tostring(d.expired) or "-")
end

-- The summary line under the item and day views
local function historyTotals()
  local s = ns.TradeSummary()
  local week = ns.TradePeriod(ns.now() - 6 * ns.DAY)
  local parts = { string.format("Profit %s%s", s.profit < 0 and "-" or "+", ns.Money(math.abs(s.profit))) }
  if s.roi then parts[#parts + 1] = string.format("return %+d%%", math.floor(s.roi * 100 + 0.5)) end
  parts[#parts + 1] = string.format("last 7 days %s%s", week.profit < 0 and "-" or "+", ns.Money(math.abs(week.profit)))
  if s.days then parts[#parts + 1] = string.format("%.1f days to sell", s.days) end
  parts[#parts + 1] = string.format("%d sold, %d came back", s.soldUnits, s.expired)
  if s.held > 0 then
    parts[#parts + 1] = string.format("%d unsold: cost %s%s", s.held, ns.Money(math.floor(s.heldCost + 0.5)),
      s.heldValue > 0 and (", worth " .. ns.Money(s.heldValue)) or "")
  end
  return table.concat(parts, "  ·  ")
end

-- Short header for My trades; the money totals go on their own line at the bottom, where the
-- house buttons can't cover them
local function tradesStatus()
  local _, all = ns.TradeTotals()
  if all.taken == 0 then return "My trades - none yet" end
  return string.format("My trades - %d", all.taken)
end

-- profit counts units sold (after the cut, less lost deposits); unsold units are shown at what they cost
local function tradesTotals()
  local _, all = ns.TradeTotals()
  if all.taken == 0 then return "" end
  return string.format("Spent %s  ·  Received back %s  ·  Profit %s%s  ·  %d unsold (cost %s)",
    ns.Money(all.spent), ns.Money(all.received), all.profit < 0 and "-" or "+", ns.Money(math.abs(all.profit)),
    all.held, ns.Money(all.heldCost))
end

local function update()
  if not panel or not panel:IsVisible() then return end
  local n = #deals
  local atAH = atAuctionHouse()
  FauxScrollFrame_Update(panel.scroll, n, NUM_ROWS, ROW_HEIGHT)
  local offset = FauxScrollFrame_GetOffset(panel.scroll)
  for i = 1, NUM_ROWS do
    local row, d = rows[i], deals[i + offset]
    row.deal = d
    if d and not d.named then                          -- rows load their names when seen
      local name, quality, icon = itemInfo(d.id)
      if name then d.name, d.named, d.quality, d.icon = name, true, quality, icon or d.icon
      elseif C_Item and C_Item.RequestLoadItemDataByID then
        C_Item.RequestLoadItemDataByID(d.id); waitingForNames = true
      end
    end
    if d then
      row.icon:SetTexture(d.icon)
      local c = d.quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[d.quality]
      row.cells.name:SetText(d.name)
      if c then row.cells.name:SetTextColor(c.r, c.g, c.b) else row.cells.name:SetTextColor(1, 1, 1) end
      row.search:SetShown(atAH)
      row:Show()
    else
      row:Hide()
    end
    row.tint:SetShown(d ~= nil and view == "auctions")
    if d and view == "auctions" then fillAuctionRow(row, d) end
    if d and view == "trades" then fillTradeRow(row, d) end
    if d and view == "items" then fillItemRow(row, d) end
    if d and view == "outliers" then fillOutlierRow(row, d) end
    if d and view == "history" then fillHistoryRow(row, d) end
    if d and view == "consumables" then fillConsumableRow(row, d) end
    if d and view == "deals" then
      row.cells.low:SetText(d.noneHere and "none" or ns.Money(d.low))
      setPriceThere(row.cells.usual, d.usual, d.spike)
      row.cells.units:SetText(tostring(d.units))
      row.cells.profit:SetText(ns.Money(d.profit))
      row.cells.conf:SetText(tostring(d.conf))
      row.cells.conf:SetTextColor(confColor(d.conf))
      row.cells.why:SetText(d.why or "")
      if d.gone then row.cells.why:SetTextColor(0.6, 0.6, 0.6)
      elseif d.volume then row.cells.why:SetTextColor(unpack(d.volume.color)) else row.cells.why:SetTextColor(1, 1, 1) end
      row.cells.profit:SetTextColor(d.gone and 0.6 or 1, d.gone and 0.6 or 1, d.gone and 0.6 or 1)
    end
  end

  local data = official()
  local house = data and data.houses and data.houses[kind]
  local age = house and ns.Ago(house.snapshot)
  -- your own full scan, at this house or the one to sell at, when it is newer than the hourly prices
  local newest = age
  for _, k in ipairs(KINDS) do
    local scan = ns.FreshScan(k)
    if scan and (k == kind or newest == age) then newest = string.format("your %s scan %s", k, ns.Ago(scan.t)) end
  end
  -- deals more than 2 hours old: say so, in red (play mode writes new ones; /reload loads them)
  local stale = house and house.snapshot and ns.now() - house.snapshot > 2 * 3600 and view == "deals" and not scanUsed
  panel.status:SetTextColor(stale and 1 or 1, stale and 0.35 or 0.82, stale and 0.3 or 0)
  if view == "consumables" then
    panel.status:SetText(house and string.format("Buy at %s - %d flip%s - %s", kind, n, n == 1 and "" or "s",
      newest) or "No price data loaded")
    panel.empty:SetText(n > 0 and "" or "No consumable flips from this auction house right now.\n"
      .. "Try the other house with the buttons on the right, or start play mode and /reload.")
  elseif view == "outliers" then
    panel.status:SetText(house and string.format("%s - %d outlier%s - %s", kind, n, n == 1 and "" or "s", newest)
      or "No price data loaded")
    panel.empty:SetText(n > 0 and "" or "Nothing unusual at this auction house right now.\n"
      .. "Outliers: none listed where it usually sells 100+ a day, or a price far above or below the usual.")
  elseif view == "items" or view == "history" then
    local s = ns.TradeSummary()
    panel.status:SetText(view == "items" and string.format("%d item%s", n, n == 1 and "" or "s")
      or string.format("%d day%s", n, n == 1 and "" or "s"))
    panel.totals:SetText(n > 0 and historyTotals() or "")
    panel.empty:SetText(n > 0 and "" or "No sales or purchases yet.\nPurchases are tracked as you make them; sales come "
      .. "from your \"Auction successful\" mail,\nso open your mailbox to bring them in.")
  elseif view == "auctions" then
    local count, seen = { lowest = 0, some = 0, many = 0, unknown = 0 }, nil
    for _, d in ipairs(deals) do
      count[d.where] = count[d.where] + 1
      if d.auction.seen and (not seen or d.auction.seen < seen) then seen = d.auction.seen end
    end
    panel.status:SetText(n == 0 and "My auctions - none up" or string.format(
      "|cff4dff4d%d lowest|r, |cffffd100%d with some ahead|r, |cffff594d%d with many ahead|r%s%s", count.lowest, count.some, count.many,
      count.unknown > 0 and string.format(", %d can't tell", count.unknown) or "", seen and " - seen " .. ns.Ago(seen) or ""))
    panel.empty:SetText(n > 0 and "" or "You have no auctions up, or the addon hasn't seen them yet.\n"
      .. "Open the auction house once: it reads your list by itself.")
  elseif view == "trades" then
    panel.status:SetText(tradesStatus())
    panel.totals:SetText(tradesTotals())
    panel.empty:SetText(n > 0 and "" or "No trades yet.\nWhen you buy at the auction house, the purchase is tracked here "
      .. "until it sells.\nBought something the addon didn't see? Right-click it in the Deals list.")
  elseif not house then
    panel.status:SetText("No price data loaded")
    panel.empty:SetText("No price data yet.\nStart the companion (start_companion.bat), then type /reload.")
  elseif n == 0 then
    panel.status:SetText(string.format("%s auction house - prices from %s", kind, age))
    panel.empty:SetText("No buying chances right now.\nMost need 3 days of prices and 6 hours of sales watched by the "
      .. "companion;\nitems a merchant pays more for are listed straight away.")
  else
    local crafts = 0
    for _, d in ipairs(deals) do if d.craft then crafts = crafts + 1 end end
    panel.status:SetText(scanUsed and string.format("%s - %d chance%s - from your scan %s", kind, n,
        n == 1 and "" or "s", ns.Ago(scanUsed.t)) or stale and string.format("%s - deals are %s old: start play mode, then /reload", kind,
        (age:gsub(" ago$", ""))) or string.format("%s - %d chance%s%s - prices from %s", kind, n, n == 1 and "" or "s",
      crafts > 0 and string.format(" (%d craft%s)", crafts, crafts == 1 and "" or "s") or "", age))
    panel.empty:SetText("")
  end
  if n == 0 and filteredOut > 0 and FILTER_VIEW[view] then
    panel.empty:SetText(string.format("No deals for: %s.\n%d other%s hidden by the filter below the list. Click All to see them.",
      filterText(), filteredOut, filteredOut == 1 and "" or "s"))
  end
  if panel.updateFilters then panel.updateFilters() end
  if panel.hint then
    panel.hint:SetText(skipped > 0 and (view == "deals" or view == "consumables") and string.format(
      "%d left out: too little per listing (/pb worth).", skipped) or view == "auctions" and "Red: more ahead of yours than sell in a day. Click a row for more." or "Click a column to sort. /reload loads new prices.")
  end
  panel.empty:SetShown(n == 0)
  local hasAuctionator = auctionatorAPI() ~= nil
  panel.totals:SetShown(IS_TRADE_VIEW[view] == true)
  -- the trade views' switch, with the status after it
  for v, b in pairs(panel.tradeButtons or {}) do
    b:SetShown(IS_TRADE_VIEW[view] == true)
    b:SetEnabled(v ~= view)
  end
  panel.status:ClearAllPoints()
  if IS_TRADE_VIEW[view] and panel.tradeButtons then
    panel.status:SetPoint("LEFT", panel.tradeButtons.history, "RIGHT", 10, 0)
  else
    panel.status:SetPoint("LEFT", panel.lastViewButton, "RIGHT", 10, 0)
  end
  -- stop short of the auction house buttons on the right: a long status ends in "..." instead of overlapping
  panel.status:SetPoint("RIGHT", panel, "RIGHT", ANY_HOUSE[view] and -10 or -168, 0)
  panel.status:SetJustifyH("LEFT")
  if panel.status.SetWordWrap then panel.status:SetWordWrap(false) end
  local age = ns.PricesAge()
  if panel.reload then panel.reload:SetShown(view == "deals" and age ~= nil and age > ns.STALE_AFTER) end
  if panel.hint then panel.hint:SetShown(not IS_TRADE_VIEW[view]) end   -- the totals line needs the whole width
  local at, of = ns.CheckProgress()
  panel.check:SetShown(view == "auctions" and atAH and n > 0)
  panel.check:SetEnabled(at == nil)
  panel.check:SetText(at and string.format("Checking %d of %d", at, of) or "Check prices now")
  panel.searchAll:SetShown(view == "deals" and n > 0 and hasAuctionator and atAH)
  panel.saveList:SetShown(view == "deals" and n > 0 and hasAuctionator)
  panel.saveList:ClearAllPoints()
  if panel.searchAll:IsShown() then
    panel.saveList:SetPoint("LEFT", panel.searchAll, "RIGHT", 6, 0)
  else
    panel.saveList:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 10, 8)
  end

  for _, col in ipairs(VIEWS[view]) do
    local b = panel.headers[view][col.key]
    if col.key == sortKey then b.text:SetTextColor(1, 1, 1) else b.text:SetTextColor(1, 0.82, 0) end
  end
end

local function refresh()
  if not panel then return end
  local kinds = availableKinds()
  local valid = false
  for _, k in ipairs(kinds) do if k == kind then valid = true end end
  if not valid then
    kind = nil
    local here = ns.HouseKind()
    for _, k in ipairs(kinds) do if k == here then kind = k end end
    kind = kind or kinds[1]
  end
  local prev
  for i = #KINDS, 1, -1 do
    local k = KINDS[i]
    local b = panel.kindButtons[k]
    local present = false
    for _, have in ipairs(kinds) do if have == k then present = true end end
    b:SetShown(present and #kinds > 1 and not ANY_HOUSE[view])
    b:SetEnabled(k ~= kind)
    if present then
      b:ClearAllPoints()
      if prev then b:SetPoint("RIGHT", prev, "LEFT", -4, 0) else b:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -10, -7) end
      prev = b
    end
  end
  waitingForNames = loadDeals()
  sortDeals()
  update()
end

local function queueRefresh()
  if refreshQueued then return end
  refreshQueued = true
  C_Timer.After(0.5, function()
    refreshQueued = false
    if panel and panel:IsVisible() and waitingForNames then
      refresh()
    end
  end)
end

-- A search found new prices: redraw the open list, at most once a second (a big search answers in many parts)
local pricesQueued = false
function ns.PricesChanged()
  if pricesQueued or not panel or not panel:IsVisible() or not C_Timer then return end
  pricesQueued = true
  C_Timer.After(1, function()
    pricesQueued = false
    if panel:IsVisible() then refresh() end
  end)
end

local function scrollBy(delta)
  local bar = panel.scroll.ScrollBar or _G[panel.scroll:GetName() .. "ScrollBar"]
  if bar then bar:SetValue(bar:GetValue() - delta * ROW_HEIGHT * 3) end
end

local function createHeader(parent, columns)
  local header = CreateFrame("Frame", nil, parent)
  header:SetHeight(20)
  header:SetPoint("TOPLEFT", parent, "TOPLEFT", 8, -36)
  header:SetPoint("RIGHT", parent, "RIGHT", -30, 0)       -- room for the scroll bar
  local x = 0
  for _, col in ipairs(columns) do
    local b = CreateFrame("Button", nil, header)
    b:SetSize(col.width, 20)
    b:SetPoint("LEFT", header, "LEFT", x, 0)
    local fs = b:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    fs:SetPoint("LEFT", 6, 0)
    fs:SetPoint("RIGHT", -6, 0)
    fs:SetJustifyH(col.align)
    fs:SetText(col.label)
    b.text = fs
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.08)
    b:SetScript("OnClick", function()
      if sortKey == col.key then
        sortDesc = not sortDesc
      else
        sortKey = col.key
        sortDesc = col.key ~= "name"     -- numbers start biggest first, names A-Z
      end
      sortDeals()
      update()
    end)
    if HEADER_HELP[col.key] then
      b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(col.label)
        GameTooltip:AddLine(HEADER_HELP[col.key], 1, 1, 1, true)
        GameTooltip:Show()
      end)
      b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    header[col.key] = b
    x = x + col.width
  end
  local line = header:CreateTexture(nil, "ARTWORK")
  line:SetColorTexture(1, 1, 1, 0.15)
  line:SetHeight(1)
  line:SetPoint("BOTTOMLEFT")
  line:SetPoint("BOTTOMRIGHT")
  return header
end

-- One of your auctions, in words: { text, r, g, b } lines
function ns.AuctionText(g)
  local out = {}
  local function add(text, r, gr, b) out[#out + 1] = { text, r or 0.9, gr or 0.9, b or 0.9 } end
  local look = SPOTS[g.spot]
  add(string.format("%d at %s for %s each%s.", g.units, g.kind, g.price and ns.Money(g.price) or "no buyout",
    g.count > 1 and string.format(", in %d auctions", g.count) or ""), 1, 0.82, 0)
  if g.spot == "lowest" then
    add("Nobody is cheaper than yours.", look[2], look[3], look[4])
    if (g.same or 0) > 0 then add(string.format("Others have %d at the same price.", g.same)) end
  elseif g.spot == "unknown" then
    add(not g.price and "It has no buyout price to compare." or g.versions and "Cheaper ones are listed, but this gear comes in "
      .. "several versions (\"of the Monkey\") and they may be another one. Check prices now looks at yours only."
      or g.t and "You have a cheaper one up yourself, and how many others are in between isn't known. Do a full scan or "
      .. "use Check prices now." or "No prices for it yet.", look[2], look[3], look[4])
  else
    add(g.ahead and string.format("%s%d listed cheaper than yours, from %s. They sell first.", g.more and "At least " or "", g.ahead,
      ns.Money(g.rival)) or string.format("The lowest is %s. How many are cheaper than yours isn't in the hourly prices: do a full "
      .. "scan or use Check prices now.", ns.Money(g.rival)), look[2], look[3], look[4])
    if g.perDay and g.ahead and g.perDay > 0 then
      add(g.spot == "many" and string.format("Only about %s sell a day there, so yours will probably come back unsold.", perDayText(g.perDay))
        or string.format("About %s sell a day there, so yours can still sell.", perDayText(g.perDay)))
    end
    add(string.format("To be the lowest again: cancel it and list at %s. Cancelling loses the deposit.", ns.Money(math.max(1, g.rival - 1))))
  end
  if g.t then add("Prices from " .. ns.Ago(g.t) .. ".", 0.7, 0.7, 0.7) end
  return out
end

local whyTip, whyFor
-- The actual price at the other house and where it came from, and what your own sales say about how many to buy
local function addFlipLines(d)
  if d.worth then whyTip:AddLine(ns.WorthText(d.worth), 0.9, 0.9, 0.9, true) end
  if d.there and d.there.low then
    whyTip:AddLine(string.format("Lowest at %s: %s (%s%s).%s", d.sellAt, ns.Money(d.there.low), d.there.mine and "your scan, "
      or "", ns.Ago(d.there.t), d.spike and " That is far above what it usually sells for, so the profit is worked out on "
      .. "the usual price." or ""), 0.9, 0.9, 0.9, true)
  elseif d.sellAt then
    whyTip:AddLine("None listed at " .. d.sellAt .. " now, so yours would set the price.", 0.9, 0.9, 0.9, true)
  end
  local own = d.sellAt and ns.OwnSalesText(d.own, d.sellAt)
  if own then whyTip:AddLine(own, 0.6, 0.85, 1, true) end
end

-- The reasons behind one row, in a panel beside the list. Click the row again to close it.
local function showWhy(row)
  local d = row.deal
  if not d then return end
  if not whyTip then
    whyTip = CreateFrame("GameTooltip", "PatternBrokerWhyTooltip", UIParent, "GameTooltipTemplate")
  end
  if whyFor == d and whyTip:IsShown() then whyTip:Hide(); whyFor = nil; return end
  whyFor = d
  whyTip:SetOwner(panel, "ANCHOR_NONE")
  whyTip:ClearAllPoints()
  whyTip:SetPoint("TOPLEFT", panel, "TOPRIGHT", 6, 0)
  if whyTip.SetMinimumWidth then whyTip:SetMinimumWidth(340) end
  whyTip:SetText(d.name, 1, 1, 1)
  if view == "deals" then
    whyTip:AddLine(string.format("%s - buy %d, list at %s, profit about %s (confidence %d)", d.why or "Deal",
      d.units or 0, ns.Money(d.list or d.usual), ns.Money(d.profit), d.conf or 0), 1, 0.82, 0, true)
    addFlipLines(d)
    for _, r in ipairs(d.reasons or {}) do
      local warn = r:find("^Warning") or r:find("^Risk")
      whyTip:AddLine(" ")
      whyTip:AddLine(r, warn and 1 or 0.9, warn and 0.5 or 0.9, warn and 0.4 or 0.9, true)
    end
    local timing = ns.TimingText(d.id, d.sellAt or kind)
    if timing then
      whyTip:AddLine(" ")
      whyTip:AddLine(timing, 0.6, 0.85, 1, true)
    end
    local sales = ns.SalesStats(d.id, d.name)
    if sales then
      whyTip:AddLine(" ")
      local txt = string.format("Your own sales: %d sold", sales.units)
      if sales.avgUnit then txt = txt .. " at " .. ns.Money(sales.avgUnit) .. " each" end
      if sales.expired > 0 then
        txt = txt .. string.format(", %d expired (%d%% of your auctions sold)", sales.expired,
          math.floor(sales.sellRate * 100 + 0.5))
      end
      whyTip:AddLine(txt, 0.6, 0.85, 1, true)
    end
    local mine = ns.TradeStats and ns.TradeStats(d.id)
    if mine then
      whyTip:AddLine(string.format("Your trades in it: %d taken, %d finished, %d made money, %s%s so far.", mine.taken,
        mine.closed, mine.won, mine.profit < 0 and "-" or "+", ns.Money(math.abs(mine.profit))), 0.6, 0.85, 1, true)
    end
    whyTip:AddLine(" ")
    whyTip:AddLine("Bought it and the addon didn't notice? Right-click the row.", 0.5, 0.5, 0.5, true)
  elseif view == "consumables" then
    if d.enough then
      whyTip:AddLine("You already have enough of this to sell.", 1, 0.82, 0, true)
    elseif d.gone then
      whyTip:AddLine(d.noneHere and "None are listed here now, by your scan." or string.format("No profit at the newest "
        .. "prices: it costs %s here and would sell for about %s at %s.", ns.Money(d.buy), ns.Money(d.list), d.sellAt),
        1, 0.82, 0, true)
    else
    whyTip:AddLine(string.format("Buy %d here at %s%s, list at %s for %s: %s each after the cut (%s), %s in all",
      d.qty, ns.Money(d.buy), d.buyTo ~= d.buy and (" to " .. ns.Money(d.buyTo)) or "", d.sellAt, ns.Money(d.list),
      ns.Money(d.netEach), ns.Percent(d.margin), ns.Money(d.dayProfit)), 1, 0.82, 0, true)
    end
    addFlipLines(d)
    whyTip:AddLine(" ")
    whyTip:AddLine(string.format("About %s a day sell at %s at that price or more. %s",
      perDayText(d.perDay), d.sellAt, d.soldOut and "None are listed there right now, so yours would set the price: "
      .. "only half a day of sales is suggested, since others relist before long." or
      string.format("%d are listed there at or under that price already; they sell first.", d.ahead)),
      0.9, 0.9, 0.9, true)
    local timing = ns.TimingText(d.id, d.sellAt)
    if timing then
      whyTip:AddLine(" ")
      whyTip:AddLine(timing, 0.6, 0.85, 1, true)
    end
    whyTip:AddLine(" ")
    for _, l in ipairs(ns.TooltipLines(d.id)) do whyTip:AddDoubleLine(l[1], l[2], 0.7, 0.7, 0.7, 1, 1, 1) end
  elseif view == "outliers" then
    if d.kindOf == "empty" then
      whyTip:AddLine(string.format("None listed here at %s. It usually sells about %s a day at around %s, so whoever "
        .. "lists first sets the price.", kind, perDayText(d.perDay), ns.Money(d.avg)), 1, 0.82, 0, true)
      if d.other and d.otherLow then
        whyTip:AddLine(string.format("%s has it from %s: buy there, bring it here.", d.other, ns.Money(d.otherLow)), 0.9, 0.9, 0.9, true)
      end
      if d.seen then whyTip:AddLine("Last seen listed here " .. ns.Ago(d.seen) .. ".", 0.7, 0.7, 0.7, true) end
    elseif d.kindOf == "high" then
      whyTip:AddLine(string.format("The lowest here is %s, %.1fx what it usually sells for (%s). Selling yours now "
        .. "pays: list at about %s. Don't buy it here now.", ns.Money(d.now), d.ratio, ns.Money(d.avg),
        ns.Money(d.listAt or d.avg)), 1, 0.55, 0.45, true)
    else
      whyTip:AddLine(string.format("The lowest here is %s, only %d%% of what it usually sells for (%s): %d listed "
        .. "that cheap. A buy chance, if it holds.", ns.Money(d.now), math.floor(d.ratio * 100 + 0.5), ns.Money(d.avg),
        d.units), 0.3, 1, 0.3, true)
    end
    whyTip:AddLine(" ")
    for _, l in ipairs(ns.TooltipLines(d.id)) do whyTip:AddDoubleLine(l[1], l[2], 0.7, 0.7, 0.7, 1, 1, 1) end
  elseif view == "items" then
    local r = d.itemRow
    whyTip:AddLine(string.format("Bought %d for %s%s. Sold %d for %s after the cut%s.", r.bought, ns.Money(r.spent),
      r.avgBuy and (" (" .. ns.Money(math.floor(r.avgBuy + 0.5)) .. " each)") or "", r.sold, ns.Money(r.received),
      r.avgSell and (" (" .. ns.Money(math.floor(r.avgSell + 0.5)) .. " each)") or ""), 1, 0.82, 0, true)
    whyTip:AddLine(string.format("Profit %s%s%s.", r.profit < 0 and "-" or "+", ns.Money(math.abs(r.profit)),
      r.roi and string.format(", a %+d%% return on what the sold ones cost", math.floor(r.roi * 100 + 0.5)) or
      (r.bought == 0 and " (never bought: farmed or crafted, so all of it is profit)" or "")), 0.9, 0.9, 0.9, true)
    if r.days then whyTip:AddLine(string.format("On average %.1f days from buying to the last sale.", r.days), 0.9, 0.9, 0.9, true) end
    if r.expired > 0 then whyTip:AddLine(string.format("%d came back unsold.", r.expired), 1, 0.5, 0.4, true) end
    if r.held > 0 then
      whyTip:AddLine(string.format("%d still unsold, cost %s%s.", r.held, ns.Money(math.floor(r.heldCost + 0.5)),
        r.heldValue and (", worth about " .. ns.Money(r.heldValue) .. " at today's lowest price") or ""), 0.6, 0.85, 1, true)
    end
    if r.item then
      whyTip:AddLine(" ")
      for _, l in ipairs(ns.TooltipLines(r.item)) do whyTip:AddDoubleLine(l[1], l[2], 0.7, 0.7, 0.7, 1, 1, 1) end
    end
  elseif view == "history" then
    local day = d.dayRow
    whyTip:AddLine(string.format("Spent %s on %d purchase%s. Received %s from %d sale%s. Profit %s%s.", ns.Money(day.spent),
      day.buys, day.buys == 1 and "" or "s", ns.Money(day.received), day.sales, day.sales == 1 and "" or "s",
      day.profit < 0 and "-" or "+", ns.Money(math.abs(day.profit))), 1, 0.82, 0, true)
    whyTip:AddLine(" ")
    for _, e in ipairs(ns.db.sales or {}) do
      if (e.kind == "sold" or e.kind == "expired" or e.kind == "cancelled") and date("%Y-%m-%d", e.t) == day.key then
        if e.kind == "sold" then
          whyTip:AddDoubleLine(string.format("%s  %dx %s", date("%H:%M", e.t), e.qty or 1, e.item or "?"),
            ns.Money((e.amount or 0) - (e.cut or 0)), 0.9, 0.9, 0.9, 0.3, 1, 0.3)
        else
          whyTip:AddDoubleLine(string.format("%s  %dx %s", date("%H:%M", e.t), e.qty or 1, e.item or "?"),
            e.kind, 0.6, 0.6, 0.6, 1, 0.5, 0.4)
        end
      end
    end
    for _, t in ipairs(ns.db.trades or {}) do
      if date("%Y-%m-%d", t.t) == day.key then
        whyTip:AddDoubleLine(string.format("%s  bought %dx %s", date("%H:%M", t.t), t.qty, t.name or "?"),
          "-" .. ns.Money(t.cost or 0), 0.9, 0.9, 0.9, 1, 0.6, 0.4)
      end
    end
  elseif view == "auctions" then
    for _, l in ipairs(ns.AuctionText(d.auction)) do whyTip:AddLine(l[1], l[2], l[3], l[4], true) end
    local timing = ns.TimingText(d.id, d.house)
    if timing then
      whyTip:AddLine(" ")
      whyTip:AddLine(timing, 0.6, 0.85, 1, true)
    end
  elseif view == "trades" then
    local t = d.trade
    local when = date and date("%a %d %b %H:%M", t.t) or tostring(t.t)
    whyTip:AddLine(string.format("Bought %d at %s, %s each (%s), %s", t.qty, t.at or "?", ns.Money(d.paid),
      t.source == "manual" and "entered by you" or t.source == "mail" and "from your mail" or "seen at the auction house",
      when), 1, 0.82, 0, true)
    if t.why then
      whyTip:AddLine(string.format("Deal: %s - sell %s for %s, expected profit %s (confidence %d).", t.why,
        t.sellAt == t.at and "there" or ("at " .. (t.sellAt or "?")), ns.Money(t.sellFor), ns.Money(t.expected or 0),
        t.conf or 0), 0.9, 0.9, 0.9, true)
    else
      whyTip:AddLine("It wasn't on the deals list when you bought it.", 0.9, 0.9, 0.9, true)
    end
    for _, p in ipairs(t.posts or {}) do
      whyTip:AddLine(string.format("Listed %d at %s for %s each, deposit %s: %s", p.qty, p.at or "?", ns.Money(p.price),
        ns.Money(p.deposit or 0), p.state), 0.7, 0.85, 1, true)
    end
    if t.sold > 0 then
      whyTip:AddLine(string.format("Sold %d of %d%s for %s after the cut.", t.sold, t.qty,
        t.soldAt and (" at " .. t.soldAt) or "", ns.Money(t.got)), 0.3, 1, 0.3, true)
    end
    if t.lost > 0 then whyTip:AddLine("Deposits lost: " .. ns.Money(t.lost), 1, 0.5, 0.4, true) end
    if t.expected and d.left <= 0 then
      whyTip:AddLine(string.format("Made %s against %s expected.", ns.Money(d.made), ns.Money(t.expected)), 1, 1, 1, true)
    end
    whyTip:AddLine(" ")
    whyTip:AddLine("Right-click to stop tracking this trade.", 0.5, 0.5, 0.5)
  else
    for _, l in ipairs(ns.TooltipLines(d.id)) do whyTip:AddDoubleLine(l[1], l[2], 0.7, 0.7, 0.7, 1, 1, 1) end
  end
  whyTip:AddLine(" ")
  whyTip:AddLine("Click the row again to close. Double-click to search.", 0.5, 0.5, 0.5)
  whyTip:Show()
end

function ns.HideWhy() if whyTip then whyTip:Hide(); whyFor = nil end end

local function createRow(parent, i)
  local row = CreateFrame("Button", nil, parent)
  row:SetHeight(ROW_HEIGHT)
  row:SetPoint("TOPLEFT", parent.header, "BOTTOMLEFT", 0, -(i - 1) * ROW_HEIGHT)
  row:SetPoint("RIGHT", parent.header, "RIGHT")
  if i % 2 == 0 then
    local bg = row:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(1, 1, 1, 0.03)
  end
  row.tint = row:CreateTexture(nil, "BORDER")             -- My auctions: green, yellow or red
  row.tint:SetAllPoints()
  row.tint:Hide()
  local hl = row:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints()
  hl:SetColorTexture(1, 1, 1, 0.08)

  row.icon = row:CreateTexture(nil, "ARTWORK")
  row.icon:SetSize(ROW_HEIGHT - 4, ROW_HEIGHT - 4)
  row.icon:SetPoint("LEFT", row, "LEFT", 4, 0)

  -- one set of cells per view; the name cell is shared
  row.cells = {}
  local x = 0
  for _, v in ipairs(ALL_VIEWS) do
    local name = v[1]
    local columns = VIEWS[name]
    row.cells[name] = {}
    x = 0
    for c, col in ipairs(columns) do
      if c == 1 and row.cells.name then
        row.cells[name].name = row.cells.name
      else
        local fs = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        local left = x + 6
        if c == 1 then left = left + ROW_HEIGHT end
        fs:SetPoint("LEFT", row, "LEFT", left, 0)
        fs:SetWidth(col.width - (left - x) - 6)
        fs:SetJustifyH(col.align)
        if fs.SetWordWrap then fs:SetWordWrap(false) end
        row.cells[name][col.key] = fs
        if c == 1 then row.cells.name = fs end
      end
      x = x + col.width
    end
  end
  for key, fs in pairs(row.cells.deals) do row.cells[key] = fs end      -- deals cells by plain key
  x = 0
  for _, col in ipairs(VIEWS.deals) do x = x + col.width end

  row.search = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.search:SetSize(SEARCH_WIDTH - 6, ROW_HEIGHT - 2)
  row.search:SetPoint("LEFT", row, "LEFT", x + 3, 0)
  row.search:SetText("Search")
  row.search:SetScript("OnClick", function() searchDeal(row.deal) end)

  row:SetScript("OnEnter", function(self)
    if not self.deal then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(self.deal.id)
    GameTooltip:AddLine(view == "auctions" and "Click to see where yours stands" or "Click for why it is listed", 0.5, 0.8, 1)
    if atAuctionHouse() then GameTooltip:AddLine("Shift-click to search for it in the Buy tab", 0.5, 0.8, 1) end
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", function() GameTooltip:Hide() end)
  -- Shift-click: while typing in chat it links the item; at the auction house it searches for it in the
  -- Buy tab (like shift-clicking an item in your bags); elsewhere it links it in chat. Double-click searches.
  row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  row:SetScript("OnClick", function(self, button)
    if not self.deal then return end
    if button == "RightButton" then
      ns.HideWhy()
      if view == "deals" then
        StaticPopup_Show("PATTERNBROKER_TAKE_DEAL", self.deal.name, nil, { deal = self.deal, kind = kind })
      elseif view == "trades" then
        StaticPopup_Show("PATTERNBROKER_FORGET_TRADE", self.deal.name, nil, self.deal.trade)
      end
      return
    end
    if IsModifiedClick and IsModifiedClick("CHATLINK") then
      local _, link = GetItemInfo(self.deal.id)
      local typing = ChatEdit_GetActiveWindow and ChatEdit_GetActiveWindow()
      if atAuctionHouse() and not typing then
        searchDeal(self.deal)                    -- shift is held, so this uses Blizzard's Buy tab
      elseif link and ChatEdit_InsertLink then
        ChatEdit_InsertLink(link)
      end
      return
    end
    showWhy(self)
  end)
  row:SetScript("OnDoubleClick", function(self) searchDeal(self.deal) end)
  row:EnableMouseWheel(true)
  row:SetScript("OnMouseWheel", function(_, delta) scrollBy(delta) end)
  return row
end

local function createPanel()
  panel = CreateFrame("Frame", "PatternBrokerDealsFrame", UIParent)
  panel:Hide()

  local bg = panel:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.35)

  panel.viewButtons = {}
  local prevView
  for _, v in ipairs(VIEW_ORDER) do
    local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    b:SetSize(VIEW_WIDTH[v[1]] or 70, 22)
    if prevView then b:SetPoint("LEFT", prevView, "RIGHT", 4, 0) else b:SetPoint("TOPLEFT", panel, "TOPLEFT", 10, -7) end
    b:SetText(v[2])
    b:SetScript("OnClick", function() ns.SetDealsView(v[1]) end)
    panel.viewButtons[v[1]] = b
    prevView = b
  end

  panel.lastViewButton = prevView
  -- while a trade view is open: each trade / by item / by day
  panel.tradeButtons = {}
  local prevTrade = prevView
  for _, v in ipairs(TRADE_VIEWS) do
    local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    b:SetSize(v[1] == "trades" and 75 or 60, 20)
    b:SetPoint("LEFT", prevTrade, "RIGHT", prevTrade == prevView and 12 or 2, 0)
    b:SetText(v[2])
    b:SetScript("OnClick", function() ns.SetDealsView(v[1]) end)
    b:Hide()
    panel.tradeButtons[v[1]] = b
    prevTrade = b
  end

  panel.status = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
  panel.status:SetPoint("LEFT", prevView, "RIGHT", 10, 0)

  -- shown when the loaded prices are over an hour old: play mode has newer ones on disk, a reload loads them
  panel.reload = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  panel.reload:SetSize(170, 22)
  panel.reload:SetPoint("BOTTOM", panel, "BOTTOM", 0, 8)
  panel.reload:SetText("Load latest prices")
  panel.reload:SetScript("OnClick", function() ReloadUI() end)
  panel.reload:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText("Load latest prices")
    GameTooltip:AddLine("Reloads the interface to read the newest prices play mode saved. Blizzard publishes new ones every hour.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  panel.reload:SetScript("OnLeave", function() GameTooltip:Hide() end)
  panel.reload:Hide()

  panel.kindButtons = {}                 -- placed in refresh(), so there is no gap for a missing house
  for _, k in ipairs(KINDS) do
    local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    b:SetSize(76, 22)
    b:SetText(k)
    b:SetScript("OnClick", function() kind = k; ns.HideWhy(); refresh() end)
    b:Hide()
    panel.kindButtons[k] = b
  end

  panel.headers = {}
  for name, columns in pairs(VIEWS) do panel.headers[name] = createHeader(panel, columns) end
  panel.header = panel.headers.deals          -- rows and the scroll frame hang off this one

  local scroll = CreateFrame("ScrollFrame", "PatternBrokerDealsScroll", panel, "FauxScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", panel.header, "BOTTOMLEFT", 0, 0)
  scroll:SetPoint("RIGHT", panel.header, "RIGHT", 0, 0)
  scroll:SetHeight(NUM_ROWS * ROW_HEIGHT)
  scroll:SetScript("OnVerticalScroll", function(self, offset)
    FauxScrollFrame_OnVerticalScroll(self, offset, ROW_HEIGHT, update)
  end)
  panel.scroll = scroll

  for i = 1, NUM_ROWS do rows[i] = createRow(panel, i) end

  panel.empty = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
  panel.empty:SetPoint("CENTER", panel, "CENTER", 0, 10)
  panel.empty:SetJustifyH("CENTER")

  panel.totals = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
  panel.totals:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 12, 12)
  panel.totals:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -12, 12)
  panel.totals:SetJustifyH("LEFT")
  panel.totals:Hide()

  panel.check = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  panel.check:SetSize(150, 22)
  panel.check:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 10, 8)
  panel.check:SetScript("OnClick", function() ns.CheckMyAuctions(); update() end)
  panel.check:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText("Check prices now")
    GameTooltip:AddLine("Searches for each thing you have up at this auction house and brings the colours up to date. "
      .. "It only looks: it never buys, cancels or lists anything.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  panel.check:SetScript("OnLeave", function() GameTooltip:Hide() end)
  panel.check:Hide()

  panel.searchAll = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  panel.searchAll:SetSize(200, 22)
  panel.searchAll:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 10, 8)
  panel.searchAll:SetText("Search all in Auctionator")
  panel.searchAll:SetScript("OnClick", function() searchItems(dealNames()) end)
  panel.searchAll:Hide()

  panel.saveList = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  panel.saveList:SetSize(200, 22)
  panel.saveList:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 10, 8)
  panel.saveList:SetText("Save as Auctionator list")
  panel.saveList:SetScript("OnClick", saveShoppingList)
  panel.saveList:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText("Save as Auctionator list")
    GameTooltip:AddLine("Saves these deals as the shopping list \"" .. LIST_NAME .. "\".", 1, 1, 1, true)
    GameTooltip:AddLine("At the auction house, open Auctionator's Shopping tab and search it.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  panel.saveList:SetScript("OnLeave", function() GameTooltip:Hide() end)
  panel.saveList:Hide()

  -- the filter row, between the list and the bottom buttons
  panel.filterButtons = {}
  local prevFilter
  for _, f in ipairs(FILTERS) do
    local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    b:SetSize(f.key == "all" and 45 or 68, 20)
    if prevFilter then b:SetPoint("LEFT", prevFilter, "RIGHT", 3, 0) else b:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 10, 33) end
    b:SetText(f.label)
    b:SetScript("OnClick", function() ns.SetDealFilter(f.key) end)
    panel.filterButtons[f.key] = b
    prevFilter = b
  end
  local function label(text, after, gap)
    local fs = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    fs:SetPoint("LEFT", after, "RIGHT", gap, 0)
    fs:SetText(text)
    return fs
  end
  local function levelBox(which, after)
    local box = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
    box:SetSize(28, 20)
    box:SetPoint("LEFT", after, "RIGHT", 10, 0)
    box:SetAutoFocus(false)
    box:SetNumeric(true)
    box:SetMaxLetters(2)
    box:SetScript("OnTextChanged", function(self, typed)
      if not typed then return end
      local _, range = filterState()
      range[which] = tonumber(self:GetText())
      ns.HideWhy()
      refresh()
    end)
    box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_TOP")
      GameTooltip:SetText("Level needed to use it")
      GameTooltip:AddLine("45 to 45 shows only level 45. Leave the second box empty for 45 and up.", 1, 1, 1, true)
      GameTooltip:Show()
    end)
    box:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return box
  end
  panel.levelLabel = label("Level", prevFilter, 12)
  panel.levelMin = levelBox("min", panel.levelLabel)
  panel.levelTo = label("to", panel.levelMin, 6)
  panel.levelMax = levelBox("max", panel.levelTo)
  panel.updateFilters = function()
    local f, range = filterState()
    local on = FILTER_VIEW[view] == true
    for key, b in pairs(panel.filterButtons) do b:SetShown(on); b:SetEnabled(key ~= f.key) end
    local levels = on and f.levels == true
    for _, w in ipairs({ panel.levelLabel, panel.levelMin, panel.levelTo, panel.levelMax }) do w:SetShown(levels) end
    if not panel.levelMin:HasFocus() then panel.levelMin:SetText(range.min and tostring(range.min) or "") end
    if not panel.levelMax:HasFocus() then panel.levelMax:SetText(range.max and tostring(range.max) or "") end
  end

  panel.hint = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
  panel.hint:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -12, 14)
  panel.hint:SetText("Click a column to sort. /reload loads new prices.")

  panel:SetScript("OnShow", refresh)
  panel:SetScript("OnHide", function() ns.HideWhy() end)
  ns.SetDealsView(view)
end

-- Show one type of item: "all", "food", "elixirs", "potions", "ammo", "recipes" or "gear", with levels if given.
-- Recipes and gear are only in the Deals list, so choosing them from Consumables goes there.
function ns.SetDealFilter(key, min, max)
  local _, _, st = filterState()
  st.type = key
  local f, range = filterState()
  if min or max then range.min, range.max = min, max end
  if panel then panel.levelMin:ClearFocus(); panel.levelMax:ClearFocus() end
  ns.HideWhy()
  if panel and panel.scroll.ScrollBar then pcall(panel.scroll.ScrollBar.SetValue, panel.scroll.ScrollBar, 0) end
  if f.dealsOnly and view ~= "deals" then ns.SetDealsView("deals") else ns.RefreshDeals() end
end

function ns.RefreshDeals() if panel and panel:IsVisible() then refresh() end end
function ns.DealRows() return deals end                -- the rows of the open view, in order (for the tests)

-- Right-click a deal: "I bought this"; right-click a trade: stop tracking it
if StaticPopupDialogs then
  StaticPopupDialogs.PATTERNBROKER_TAKE_DEAL = {
    text = "Track a trade in %s.\nHow many did you buy? Type 20 to use the deal's price, or 20@1.05 for 1.05 gold each.",
    button1 = ACCEPT or "Accept", button2 = CANCEL or "Cancel", hasEditBox = true,
    OnShow = function(self, data)
      local box = self.editBox or self.EditBox
      if box and data then box:SetText(tostring(data.deal.units or "")) end
    end,
    OnAccept = function(self, data)
      local box = self.editBox or self.EditBox
      ns.TakeDealManually(data.deal, box and box:GetText(), data.kind)
    end,
    EditBoxOnEnterPressed = function(self)
      local parent = self:GetParent()
      ns.TakeDealManually(parent.data.deal, self:GetText(), parent.data.kind)
      parent:Hide()
    end,
    timeout = 0, whileDead = true, hideOnEscape = true,
  }
  StaticPopupDialogs.PATTERNBROKER_RELOAD = {
    text = "Pattern Broker: your prices are %s old.\nNewer ones are ready if play mode is running. Load them now? (reloads the interface)",
    button1 = "Load latest prices", button2 = "Later",
    OnAccept = function() ReloadUI() end,
    timeout = 0, whileDead = true, hideOnEscape = true,
  }
  StaticPopupDialogs.PATTERNBROKER_FORGET_TRADE = {
    text = "Stop tracking your trade in %s? Its figures are removed.",
    button1 = YES or "Yes", button2 = NO or "No",
    OnAccept = function(_, t) ns.ForgetTrade(t) end,
    timeout = 0, whileDead = true, hideOnEscape = true,
  }
end

-- Switches between the Deals window's views
function ns.SetDealsView(name)
  if not VIEWS[name] then return end
  view = name
  if name == "consumables" and filterState().dealsOnly then ns.db.settings.filter.type = "all" end
  sortKey, sortDesc = DEFAULT_SORT[name][1], DEFAULT_SORT[name][2]
  ns.HideWhy()
  if not panel then return end
  for v, header in pairs(panel.headers) do header:SetShown(v == view) end
  for _, row in ipairs(rows) do
    row.cells.name:SetWidth(VIEWS[view][1].width - ROW_HEIGHT - 12)
    for v, cells in pairs(row.cells) do
      if VIEWS[v] then
        for key, fs in pairs(cells) do if key ~= "name" then fs:SetShown(v == view) end end
      end
    end
  end
  for v, b in pairs(panel.viewButtons) do b:SetEnabled(v ~= view and not (v == "trades" and IS_TRADE_VIEW[view])) end
  if panel.scroll.ScrollBar then pcall(panel.scroll.ScrollBar.SetValue, panel.scroll.ScrollBar, 0) end
  if panel:IsVisible() then refresh() end
end

function ns.ShowView(name)
  ns.SetDealsView(name)
  if window and not (panel and panel:IsVisible()) then window:Show() end
end

-- Moves the one panel into a host frame (the AH tab or the window).
local function attach(host, left, top, right, bottom)
  if not panel then return end
  panel:SetParent(host)
  panel:ClearAllPoints()
  panel:SetPoint("TOPLEFT", host, "TOPLEFT", left, top)
  panel:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", right, bottom)
  panel:SetFrameLevel(host:GetFrameLevel() + 2)
  panel:Show()
  refresh()
end

---------------------------------------------------------------------------
-- The movable window (works anywhere)
---------------------------------------------------------------------------
local function createWindow()
  window = CreateFrame("Frame", "PatternBrokerDealsWindow", UIParent, "BasicFrameTemplateWithInset")
  window:SetSize(800, 480)
  window:SetPoint("CENTER")
  window:SetFrameStrata("HIGH")
  window:SetToplevel(true)
  window:SetClampedToScreen(true)
  window:SetMovable(true)
  window:EnableMouse(true)
  window:RegisterForDrag("LeftButton")
  window:SetScript("OnDragStart", window.StartMoving)
  window:SetScript("OnDragStop", window.StopMovingOrSizing)
  window:Hide()
  local title = window.TitleText
  if not title then
    title = window:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", window, "TOP", 0, -5)
  end
  title:SetText(TAB_TITLE .. (ns.VERSION and ns.VERSION ~= "?" and ("  (" .. ns.VERSION .. ")") or ""))
  tinsert(UISpecialFrames, "PatternBrokerDealsWindow")      -- Escape closes it

  window:SetScript("OnShow", function(self) attach(self, 6, -26, -6, 4) end)
  window:SetScript("OnHide", function()
    -- give the panel back to the AH tab if that is what's on screen
    if ahHost and ahHost:IsVisible() then attach(ahHost, 0, 0, 0, 0) else panel:Hide() end
  end)
end

function ns.ToggleDealsWindow()
  if not window then return end
  if window:IsShown() then window:Hide() else window:Show() end
end

---------------------------------------------------------------------------
-- Minimap button: click to open the window, drag to move it round the minimap
---------------------------------------------------------------------------
local minimapButton

local function placeMinimapButton()
  local angle = math.rad(ns.db.settings.minimapAngle or 210)
  minimapButton:ClearAllPoints()
  minimapButton:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * 80, math.sin(angle) * 80)
end

local function createMinimapButton()
  if not Minimap then return end
  local b = CreateFrame("Button", "PatternBrokerMinimapButton", Minimap)
  b:SetSize(31, 31)
  b:SetFrameStrata("MEDIUM")
  b:SetFrameLevel(8)
  b:RegisterForClicks("LeftButtonUp")
  b:RegisterForDrag("LeftButton")
  b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  local bg = b:CreateTexture(nil, "BACKGROUND")
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetSize(20, 20)
  bg:SetPoint("TOPLEFT", 7, -5)
  local icon = b:CreateTexture(nil, "ARTWORK")
  icon:SetTexture("Interface\\Icons\\INV_Misc_Coin_01")
  icon:SetSize(17, 17)
  icon:SetPoint("TOPLEFT", 7, -6)
  local border = b:CreateTexture(nil, "OVERLAY")
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetSize(53, 53)
  border:SetPoint("TOPLEFT")

  b:SetScript("OnClick", ns.ToggleDealsWindow)
  b:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
      local mx, my = Minimap:GetCenter()
      local px, py = GetCursorPosition()
      local scale = Minimap:GetEffectiveScale()
      ns.db.settings.minimapAngle = math.deg(math.atan2(py / scale - my, px / scale - mx))
      placeMinimapButton()
    end)
  end)
  b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText("Pattern Broker")
    GameTooltip:AddLine("Click: open or close the Deals window", 1, 1, 1)
    GameTooltip:AddLine("Drag: move this button", 1, 1, 1)
    GameTooltip:AddLine("/pb minimap hides it", 0.7, 0.7, 0.7)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  minimapButton = b
  placeMinimapButton()
  b:SetShown(not ns.db.settings.hideMinimap)
end

function ns.ToggleMinimapButton()
  ns.db.settings.hideMinimap = not ns.db.settings.hideMinimap
  if minimapButton then minimapButton:SetShown(not ns.db.settings.hideMinimap) end
  ns.Print(ns.db.settings.hideMinimap and "Minimap button hidden. /pb minimap shows it again."
    or "Minimap button shown.")
end

local function createOwnTab()
  local tabs = AuctionHouseFrame.Tabs
  local last = tabs and tabs[#tabs]
  local tab = CreateFrame("Button", "PatternBrokerDealsTab", AuctionHouseFrame, "AuctionHouseFrameDisplayModeTabTemplate")
  tab:SetText(TAB_TEXT)
  PanelTemplates_TabResize(tab, 20, nil, 70)
  if last then tab:SetPoint("TOPLEFT", last, "TOPRIGHT", 3, 0) end
  PanelTemplates_DeselectTab(tab)
  hooksecurefunc(AuctionHouseFrame, "SetDisplayMode", function(_, mode)
    if mode ~= nil and #mode > 0 then
      ahHost:Hide()
      PanelTemplates_DeselectTab(tab)
    end
  end)
  tab:SetScript("OnClick", function()
    AuctionHouseFrame:SetDisplayMode({})
    AuctionHouseFrame.displayMode = nil
    for _, t in ipairs(tabs or {}) do PanelTemplates_DeselectTab(t) end
    PanelTemplates_SelectTab(tab)
    AuctionHouseFrame:SetTitle(TAB_TITLE)
    ahHost:Show()
  end)
end

local function createTab()
  if ahHost or not AuctionHouseFrame then return end
  -- an empty frame inside the AH window; the panel moves into it when the tab is selected
  ahHost = CreateFrame("Frame", "PatternBrokerDealsTabFrame", AuctionHouseFrame)
  ahHost:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPLEFT", 8, -62)
  ahHost:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "BOTTOMRIGHT", -8, 28)
  ahHost:Hide()
  ahHost:SetScript("OnShow", function(self)
    if window and window:IsShown() then window:Hide() end   -- one copy on screen at a time
    attach(self, 0, 0, 0, 0)
  end)
  local lib = LibStub and LibStub("LibAHTab-1-0", true)
  if lib and pcall(lib.CreateTab, lib, TAB_ID, ahHost, TAB_TEXT, TAB_TITLE) then return end
  createOwnTab()
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local frame = CreateFrame("Frame")
frame:SetScript("OnEvent", function(_, event)
  if event == "AUCTION_HOUSE_SHOW" then
    createTab()
    C_Timer.After(0, update)          -- the window, if open, gains its Search buttons
  elseif event == "AUCTION_HOUSE_CLOSED" then
    C_Timer.After(0, update)
  elseif event == "GET_ITEM_INFO_RECEIVED" or event == "ITEM_DATA_LOAD_RESULT" then
    if waitingForNames and panel and panel:IsVisible() then queueRefresh() end
  end
end)

ns.OnReady(function()
  createPanel()
  createWindow()
  createMinimapButton()
  for _, ev in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "GET_ITEM_INFO_RECEIVED", "ITEM_DATA_LOAD_RESULT" }) do
    pcall(frame.RegisterEvent, frame, ev)
  end
end)
