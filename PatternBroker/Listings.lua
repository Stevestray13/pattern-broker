-- Pattern Broker: your own auctions, by their auction number, so the cloud can tell you when they sell.
--
-- The game lists your auctions (with their numbers) at the auction house. Blizzard's hourly data lists every
-- auction by the same number, so when one of yours disappears from it before its time is up, it was bought.
-- The companion's play mode sends this list with your scan; the cloud checks it every hour and sends a phone
-- alert. Cancelling at the auction house is noted here, so it isn't reported as a sale.
--
-- ns.db.myAuctions[auctionID] = { item, qty, left, kind, posted, expires, seen, price, state, at, suffix }
--   price: for one unit; suffix: which version of random-suffix gear ("of the Monkey"), if it is one
--   state: nil while up, "sold" (the game says so), "cancelled", or "gone" (no longer in your list)
--
-- The Deals window's My auctions view is worked out here too: how many units are listed cheaper than yours.
local ADDON, ns = ...

local AH = C_AuctionHouse
local frame = CreateFrame("Frame")
local KEEP = 3 * 86400          -- finished ones are forgotten after 3 days
local SOLD = Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold or 1

local function mine()
  ns.db.myAuctions = ns.db.myAuctions or {}
  return ns.db.myAuctions
end

local itemKeys = {}             -- [item .. ":" .. suffix] = the game's key for searching for it, from your own list
local function keyOf(item, suffix) return item .. ":" .. (suffix or 0) end

local function query()
  if AH and AH.QueryOwnedAuctions then pcall(AH.QueryOwnedAuctions, {}) end
end

-- The game's answer to QueryOwnedAuctions: every auction you have at this house
local function readOwned()
  if not AH or not AH.GetNumOwnedAuctions then return end
  local kind, now = ns.HouseKind(), ns.now()
  local n = AH.GetNumOwnedAuctions() or 0
  local seen = {}
  for i = 1, n do
    local ok, a = pcall(AH.GetOwnedAuctionInfo, i)
    if ok and type(a) == "table" and a.auctionID and a.itemKey and a.itemKey.itemID then
      local m = mine()[a.auctionID]
      if not m then
        m = { item = a.itemKey.itemID, qty = a.quantity or 1, kind = kind, posted = now }
        mine()[a.auctionID] = m
      end
      seen[a.auctionID] = true
      local suffix = a.itemKey.itemSuffix or 0
      m.suffix = suffix ~= 0 and suffix or nil
      itemKeys[keyOf(m.item, m.suffix)] = a.itemKey
      if m.state == "gone" then m.state, m.at = nil, nil end      -- still up: the list was briefly empty
      m.left, m.seen = a.quantity or m.left or m.qty, now
      m.price = a.buyoutAmount or m.price
      if a.timeLeftSeconds then m.expires = now + a.timeLeftSeconds end
      if a.status == SOLD and m.state ~= "sold" then m.state, m.at = "sold", now end
      if ns.NoteItem then ns.NoteItem(m.item) end
    end
  end
  for id, m in pairs(mine()) do
    -- an empty answer is often just the list not being loaded yet: only a list with something in it says
    -- which of yours are gone
    if n > 0 and m.kind == kind and not seen[id] and not m.state then m.state, m.at = "gone", now end
    if m.state and now - (m.at or now) > KEEP then mine()[id] = nil end
    if not m.state and m.expires and now - m.expires > KEEP then mine()[id] = nil end
  end
  ns.PruneBooks()
  if ns.PricesChanged then ns.PricesChanged() end
end

---------------------------------------------------------------------------
-- My auctions: where each of yours stands
---------------------------------------------------------------------------
-- A search that lists every price of something you have up is kept until none of yours is left:
-- ns.db.myBooks[kind][item:suffix] = { t, low = lowest price, levels = { price, units, ... } no dearer than yours }
local BOOK_MAX = 100            -- price levels kept
local MANY_MIN = 3              -- never "a lot ahead" with this few units ahead, however slowly it sells
local MANY_UNKNOWN = 10         -- the limit when it isn't known how many sell in a day
local SCAN_LEVELS = 8           -- a full scan keeps this many prices per item (Scan.lua, BOOK_LEVELS)

local function isUp(m)
  local now = ns.now()
  return not m.state and (m.left or m.qty or 1) > 0 and (m.expires or (m.posted or 0) + 2 * 86400) > now
end

function ns.PruneBooks()
  local keep = {}
  for _, m in pairs(mine()) do if isUp(m) then keep[m.kind .. keyOf(m.item, m.suffix)] = true end end
  for kind, books in pairs(ns.db.myBooks or {}) do
    for key in pairs(books) do if not keep[kind .. key] then books[key] = nil end end
  end
end

-- entries = { { price = each, qty = units }, ... }: everything a search found (Scan.lua)
function ns.NoteBook(item, suffix, entries)
  if suffix == 0 then suffix = nil end
  local kind, top = ns.HouseKind(), nil
  for _, m in pairs(mine()) do
    if m.item == item and m.suffix == suffix and m.kind == kind and m.price and isUp(m) then top = math.max(top or 0, m.price) end
  end
  if not top or #entries == 0 then return end
  local list = {}
  for i, e in ipairs(entries) do list[i] = e end
  table.sort(list, function(a, b) return a.price < b.price end)
  local levels = {}
  for _, e in ipairs(list) do
    if e.price > top then break end
    if levels[#levels - 1] == e.price then levels[#levels] = levels[#levels] + e.qty
    elseif #levels >= BOOK_MAX * 2 then break
    else levels[#levels + 1] = e.price; levels[#levels + 1] = e.qty end
  end
  ns.db.myBooks = ns.db.myBooks or {}
  ns.db.myBooks[kind] = ns.db.myBooks[kind] or {}
  ns.db.myBooks[kind][keyOf(item, suffix)] = { t = ns.now(), low = list[1].price, levels = levels }
end

-- The newest prices for something of yours: { t, low, levels or nil, more = true if dearer levels are missing,
-- versions = true if they are for every version of random-suffix gear together }, or nil
local function newestBook(item, suffix, kind)
  local own = ns.db.myBooks and ns.db.myBooks[kind] and ns.db.myBooks[kind][keyOf(item, suffix)]
  local p = ns.LatestPrice(item, kind)
  if own and (suffix or not p or own.t >= p.t or p.low == own.low) then
    return { t = suffix and own.t or math.max(own.t, p and p.t or 0), low = own.low, levels = own.levels, more = #own.levels >= BOOK_MAX * 2 }
  end
  if not p then return nil end
  local o = ns.Official(item, kind)
  local versions = suffix ~= nil or (o ~= nil and o.mixed)
  if p.none then return { t = p.t, levels = {}, versions = versions } end
  local levels = ns.LatestLevels(item, kind)
  return { t = p.t, low = p.low, levels = levels, more = levels and #levels >= (SCAN_LEVELS - 1) * 2, versions = versions }
end

-- Where a price of yours stands among the others: { spot, ahead = units listed cheaper by others (nil: not known),
-- more = true if there may be more than that, low = the lowest price, rival = the lowest of the others under yours,
-- same = others' units at your price, t = when the prices are from, perDay = units sold a day there }
--   spot: "lowest"   nobody is cheaper
--         "some"     some are cheaper, but no more than sell in a day
--         "many"     more are cheaper than sell in a day, so yours probably won't sell before it ends
--         "unknown"  can't tell
-- ownAt[price] = your own units at each price: yours never count as ahead of yours
local function standing(item, suffix, kind, price, ownAt)
  local o = ns.Official(item, kind)
  local r = { spot = "unknown", perDay = o and o.soldPerDay }
  local book = price and newestBook(item, suffix, kind)
  if not book then return r end
  r.t, r.low = book.t, math.min(book.low or price, price)
  if not book.low or book.low >= price then r.spot, r.ahead = "lowest", 0 end
  if book.versions and r.spot ~= "lowest" then r.versions = true; return r end
  if not book.levels then
    -- hourly prices: only the lowest is known, not how many are under yours
    if r.spot ~= "lowest" and not ownAt[book.low] then r.spot, r.rival = "some", book.low end
    return r
  end
  local ahead, last = 0, 0
  for i = 1, #book.levels, 2 do
    local at, units = book.levels[i], book.levels[i + 1]
    local others = math.max(0, units - (ownAt[at] or 0))
    last = at
    if at < price then
      ahead = ahead + others
      if others > 0 and not r.rival then r.rival = at end
    elseif at == price and not book.versions then r.same = others end
  end
  r.ahead, r.more = ahead, book.more and last < price or nil
  local limit = math.max(MANY_MIN, r.perDay or MANY_UNKNOWN)
  r.spot = ahead == 0 and "lowest" or ahead > limit and "many" or "some"
  return r
end

local ORDER = { many = 1, some = 2, unknown = 3, lowest = 4 }

-- Your auctions that are up, at every house, the ones furthest behind first. The same item at the same price is one
-- row: { item, suffix, kind, price, units, count = auctions, ends = when the first one ends, seen, and standing's }
function ns.MyAuctions()
  local groups, list, own = {}, {}, {}
  for _, m in pairs(mine()) do
    if isUp(m) then
      local units, what = m.left or m.qty or 1, m.kind .. keyOf(m.item, m.suffix)
      own[what] = own[what] or {}
      if m.price then own[what][m.price] = (own[what][m.price] or 0) + units end
      local id = what .. "@" .. (m.price or 0)
      local g = groups[id]
      if not g then
        g = { item = m.item, suffix = m.suffix, kind = m.kind, price = m.price, units = 0, count = 0, what = what, id = id }
        groups[id] = g
        list[#list + 1] = g
      end
      g.units, g.count = g.units + units, g.count + 1
      if m.expires and (not g.ends or m.expires < g.ends) then g.ends = m.expires end
      if m.seen and (not g.seen or m.seen < g.seen) then g.seen = m.seen end
    end
  end
  for _, g in ipairs(list) do
    for k, v in pairs(standing(g.item, g.suffix, g.kind, g.price, own[g.what])) do g[k] = v end
    g.order = ORDER[g.spot]
  end
  table.sort(list, function(a, b)
    if a.order ~= b.order then return a.order < b.order end
    if (a.ahead or 0) ~= (b.ahead or 0) then return (a.ahead or 0) > (b.ahead or 0) end
    return a.id < b.id
  end)
  return list
end

---------------------------------------------------------------------------
-- Check prices now: searches for each thing you have up at this house, one after another. It only looks.
---------------------------------------------------------------------------
local ANSWER_WAIT = 5           -- seconds to wait for one search before going on without it
local atAH = false
local check                     -- { keys, at, missed, waiting = item id }

function ns.CheckProgress() if check then return math.min(check.at, #check.keys), #check.keys end end

local function endCheck(text)
  check = nil
  ns.Print(text)
  if ns.RefreshDeals then ns.RefreshDeals() end
end

local nextCheck
local function send(c, tries)
  if check ~= c then return end
  if AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() then
    -- the server takes only so many searches at a time
    if tries >= 100 then return endCheck("The auction house is too busy to check prices now. Try again in a moment.") end
    C_Timer.After(0.2, function() send(c, tries + 1) end)
    return
  end
  local at, key = c.at, c.keys[c.at]
  c.waiting = key.itemID
  local info = AH.GetItemKeyInfo and AH.GetItemKeyInfo(key)
  local order = info and info.isCommodity == false and 4 or 0       -- cheapest first: by buyout for single items
  local ok = pcall(AH.SendSearchQuery, key, { { sortOrder = order, reverseSort = false } }, true)
  C_Timer.After(ok and ANSWER_WAIT or 0.1, function()
    if check == c and c.at == at and c.waiting then c.missed = c.missed + 1; nextCheck(c) end
  end)
end

nextCheck = function(c)
  if check ~= c then return end
  c.at, c.waiting = c.at + 1, nil
  if c.at > #c.keys then
    return endCheck(string.format("Checked the prices of %d item%s you have listed%s.", #c.keys - c.missed,
      #c.keys - c.missed == 1 and "" or "s", c.missed > 0 and string.format(" (%d didn't answer)", c.missed) or ""))
  end
  if ns.PricesChanged then ns.PricesChanged() end
  send(c, 0)
end

function ns.CheckMyAuctions()
  if check then return end
  if not atAH or not AH or not AH.SendSearchQuery then ns.Print("Open the auction house first."); return end
  local kind, keys, had = ns.HouseKind(), {}, {}
  for _, g in ipairs(ns.MyAuctions()) do
    local name = keyOf(g.item, g.suffix)
    local key = itemKeys[name] or (not g.suffix and AH.MakeItemKey and AH.MakeItemKey(g.item))
    if g.kind == kind and key and not had[name] then had[name] = true; keys[#keys + 1] = key end
  end
  if #keys == 0 then ns.Print("You have no auctions up at the " .. kind .. " auction house."); return end
  check = { keys = keys, at = 0, missed = 0 }
  nextCheck(check)
end

local function answered(item)
  local c = check
  if not c or not c.waiting or c.waiting ~= item then return end
  c.waiting = nil
  C_Timer.After(0.1, function() nextCheck(c) end)      -- Scan.lua saves the answer first
end

frame:SetScript("OnEvent", function(_, event, a)
  if event == "AUCTION_HOUSE_SHOW" then
    atAH = true
    C_Timer.After(1, query)
  elseif event == "AUCTION_HOUSE_CLOSED" then
    atAH, check = false, nil
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    answered(a)
  elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
    answered(type(a) == "table" and a.itemID)
  elseif event == "OWNED_AUCTIONS_UPDATED" then
    readOwned()
  elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
    C_Timer.After(1, query)                          -- fetch it with its number
  elseif event == "AUCTION_CANCELED" then
    local m = a and mine()[a]
    if m then m.state, m.at = "cancelled", ns.now() end
    if m and ns.PricesChanged then ns.PricesChanged() end
  end
end)

ns.OnReady(function()
  for _, ev in ipairs({ "AUCTION_HOUSE_SHOW", "OWNED_AUCTIONS_UPDATED", "AUCTION_HOUSE_AUCTION_CREATED",
                        "AUCTION_CANCELED", "AUCTION_HOUSE_CLOSED", "COMMODITY_SEARCH_RESULTS_UPDATED",
                        "ITEM_SEARCH_RESULTS_UPDATED" }) do
    pcall(frame.RegisterEvent, frame, ev)
  end
end)
