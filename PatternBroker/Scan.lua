-- Pattern Broker: records prices from the auction house.
-- Passive: every search you make is saved. Active: /pb scan runs a full scan
-- (the server allows one about every 15 minutes). Full scans started by other addons (Auctionator's
-- Full Scan button) are saved too, and the latest one per house is kept for the companion to upload.
local ADDON, ns = ...

local AH = C_AuctionHouse
local frame = CreateFrame("Frame")
local atAH = false
local scanRequested = false
local scanAnswered = false
local NO_ANSWER = 30            -- seconds to wait for a full scan before saying it didn't happen

local function itemIDFromKey(itemKey)
  return itemKey and itemKey.itemID
end

-- The cheapest price levels of a list of auctions: { price, units, price, units, ... }, cheapest first
local BOOK_LEVELS = 8           -- cheapest prices kept per item from a full scan, for flips from your scan
local function priceLevels(list)
  table.sort(list, function(a, b) return a.price < b.price end)
  local flat, levels, last = {}, 0, nil
  for _, e in ipairs(list) do
    if e.price == last then
      flat[#flat] = flat[#flat] + e.qty
    elseif levels < BOOK_LEVELS then
      flat[#flat + 1], flat[#flat + 2] = e.price, e.qty
      levels, last = levels + 1, e.price
    else
      break
    end
  end
  return flat
end

-- Save what a search found. `oneVersion`: it covers only one version of random-suffix gear ("of the Monkey"),
-- which all share an item ID, so a dearer version mustn't replace the item's lowest price.
local function recordSearch(id, low, market, units, oneVersion, entries)
  local kind = ns.HouseKind()
  if oneVersion then
    local known = ns.LatestPrice(id, kind)
    if known and known.low and known.low < low then return end
  end
  ns.Record(id, low, market, units, ns.SRC_SEARCH)
  -- a search that lists every price brings the item's levels from your full scan up to date too
  local scan = ns.db.scanBooks and ns.db.scanBooks[kind]
  if entries and not oneVersion and scan and scan.items then scan.items[id] = priceLevels(entries) end
  if ns.PricesChanged then ns.PricesChanged() end
end

local function isVersion(itemKey) return (itemKey.itemSuffix or 0) ~= 0 end

-- Browse results give one row per item: its lowest price and total units.
local function onBrowse()
  if not AH or not AH.GetBrowseResults then return end
  local results = AH.GetBrowseResults()
  if not results then return end
  local byItem = {}
  for _, r in ipairs(results) do
    local id = itemIDFromKey(r.itemKey)
    if id and r.minPrice and r.minPrice > 0 then
      local b = byItem[id]
      if not b then b = { low = r.minPrice, units = 0, rows = 0 }; byItem[id] = b end
      if r.minPrice < b.low then b.low = r.minPrice end
      b.units = b.units + (r.totalQuantity or 0)
      b.rows, b.version = b.rows + 1, isVersion(r.itemKey)
    end
  end
  for id, b in pairs(byItem) do
    -- browse rows have no market price, so lowest stands in for it
    recordSearch(id, b.low, b.low, b.units, b.version and b.rows == 1)
    ns.LearnName(id, ns.ItemName(id))
    ns.NoteItem(id)
  end
end

-- Clicking a stackable item (leather, ore, herbs) lists every unit price.
local function onCommodity(itemID)
  if not itemID or not AH or not AH.GetNumCommoditySearchResults then return end
  local n = AH.GetNumCommoditySearchResults(itemID) or 0
  local entries = {}
  for i = 1, n do
    local info = AH.GetCommoditySearchResultInfo(itemID, i)
    if info and info.unitPrice and info.unitPrice > 0 then
      entries[#entries + 1] = { price = info.unitPrice, qty = info.quantity or 1 }
    end
  end
  local low, market, units = ns.Summarise(entries)
  if low then
    ns.NoteBook(itemID, nil, entries)
    recordSearch(itemID, low, market, units, false, entries)
    ns.LearnName(itemID, ns.ItemName(itemID))
  end
end

-- Clicking gear or other single items lists each auction.
local function onItem(itemKey)
  if not itemKey or not AH or not AH.GetNumItemSearchResults then return end
  local id = itemIDFromKey(itemKey)
  local n = AH.GetNumItemSearchResults(itemKey) or 0
  local entries = {}
  for i = 1, n do
    local info = AH.GetItemSearchResultInfo(itemKey, i)
    if info and info.buyoutAmount and info.buyoutAmount > 0 then
      local qty = math.max(1, info.quantity or 1)
      entries[#entries + 1] = { price = math.floor(info.buyoutAmount / qty + 0.5), qty = qty }
    end
  end
  local low, market, units = ns.Summarise(entries)
  if low then
    ns.NoteBook(id, itemKey.itemSuffix, entries)
    recordSearch(id, low, market, units, isVersion(itemKey), entries)
    ns.LearnName(id, ns.ItemName(id))
  end
end

---------------------------------------------------------------------------
-- Item details from the game: Blizzard's web database is missing thousands of WoW Forever items
-- (no name, type or slot), so the addon notes what the game knows and the companion sends it on.
-- ns.db.itemInfo[itemID] = { type id, subtype id, slot, rarity, item level, required level,
--                            name, type name, subtype name, merchant price }
---------------------------------------------------------------------------
local SLOT_FIX = { ["2HWEAPON"] = "TWOHWEAPON", [""] = "NON_EQUIP" }   -- the web database's names
local pendingInfo, pendingCount, infoTimer, infoTries = {}, 0, nil, 0

local function gameInfo(id)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  if not get then return nil end
  local name, _, quality, ilvl, req, typeName, subName, _, equipLoc, _, sell, classID, subID = get(id)
  if not name or not classID then return nil end
  local slot = (equipLoc or ""):gsub("^INVTYPE_", "")
  return { classID, subID or 0, SLOT_FIX[slot] or slot, quality or 1, ilvl or 0, req or 0,
           name, typeName, subName, sell or 0 }
end

local retryInfo
retryInfo = function()
  infoTimer = nil
  infoTries = infoTries + 1
  for id in pairs(pendingInfo) do
    local info = gameInfo(id)
    if info then ns.db.itemInfo[id] = info; pendingInfo[id] = nil; pendingCount = pendingCount - 1 end
  end
  if pendingCount > 0 and infoTries < 12 and C_Timer then   -- the game loads item data in the background
    infoTimer = C_Timer.NewTimer(5, retryInfo)
  else
    pendingInfo, pendingCount, infoTries = {}, 0, 0
  end
end

function ns.NoteItem(id)
  if not id or not ns.db then return end
  ns.db.itemInfo = ns.db.itemInfo or {}
  if ns.db.itemInfo[id] or pendingInfo[id] then return end
  local info = gameInfo(id)
  if info then ns.db.itemInfo[id] = info; return end
  pendingInfo[id] = true
  pendingCount = pendingCount + 1
  if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
  if not infoTimer and C_Timer then infoTries = 0; infoTimer = C_Timer.NewTimer(5, retryInfo) end
end

---------------------------------------------------------------------------
-- Full scan
---------------------------------------------------------------------------
-- The main auction house has several times Blackwater's listings, so a scan is read in small steps: the game
-- stops addon code that runs too long at once. Reading starts shortly after the server's FIRST answer. (Before
-- 0.10.2 it waited for 2 quiet seconds, which a busy auction house may never give.)
local READ_STEP, SAVE_STEP = 500, 150      -- listings read, and items saved, per screen update
local RETRIES = 5                          -- goes at listings the game had no item for yet, a second apart
local scan                                 -- the scan being read, or nil

local function finishScan(sc)
  local latest = { t = sc.t, kind = sc.kind, realm = sc.realm, items = sc.latest }
  -- the latest full scan per house, compact, for the companion's play mode to send to the phone app
  ns.db.lastScans = ns.db.lastScans or {}
  ns.db.lastScans[sc.kind] = latest
  -- the cheapest listings of each item, for working out flips from this scan straight away (Deals.lua):
  -- books[item] = { price, units, price, units, ... } for up to BOOK_LEVELS prices, cheapest first
  ns.db.scanBooks = ns.db.scanBooks or {}
  ns.db.scanBooks[sc.kind] = { t = sc.t, items = sc.books }
  ns.db.lastFullScan = sc.t
  scan = nil
  if ns.RefreshDeals then ns.RefreshDeals() end
  ns.Print(string.format("%s full scan saved: %d listings, %d different items. Type /reload to send it to the phone app.",
    sc.kind, sc.read, #sc.ids))
  if sc.unread > 0 then ns.Print(string.format("%d listings couldn't be read.", sc.unread)) end
end

local function saveStep(sc)
  if scan ~= sc then return end
  local last = math.min(sc.saved + SAVE_STEP, #sc.ids)
  for i = sc.saved + 1, last do
    local itemID = sc.ids[i]
    local list = sc.byItem[itemID]
    local low, market, units = ns.Summarise(list)
    ns.Record(itemID, low, market, units, ns.SRC_FULLSCAN, sc.house)
    ns.LearnName(itemID, sc.names[itemID])
    sc.latest[itemID] = { low, market, units }
    sc.books[itemID] = priceLevels(list)
    ns.NoteItem(itemID)
  end
  sc.saved = last
  if last < #sc.ids then C_Timer.After(0.01, function() saveStep(sc) end) else finishScan(sc) end
end

-- One listing. False when the game doesn't know its item yet.
local function readListing(sc, i)
  local name, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID = AH.GetReplicateItemInfo(i)
  if not itemID or itemID == 0 then return false end
  sc.read = sc.read + 1
  if buyout and buyout > 0 then
    local qty = math.max(1, count or 1)
    local list = sc.byItem[itemID]
    if not list then list = {}; sc.byItem[itemID] = list; sc.ids[#sc.ids + 1] = itemID end
    list[#list + 1] = { price = math.floor(buyout / qty + 0.5), qty = qty }
    if name and name ~= "" then sc.names[itemID] = name end
  end
  return true
end

local readStep
readStep = function(sc)
  if scan ~= sc then return end
  local n = AH.GetNumReplicateItems() or 0         -- asked again each time: more may have arrived
  if sc.at < n then
    local stop = math.min(sc.at + READ_STEP, n)
    for i = sc.at, stop - 1 do                     -- replicate indexes start at 0
      if not readListing(sc, i) then sc.missing[#sc.missing + 1] = i end
    end
    sc.at = stop
    C_Timer.After(0.01, function() readStep(sc) end)
  elseif #sc.missing > 0 and sc.tries < RETRIES then
    sc.tries = sc.tries + 1
    local again = sc.missing
    sc.missing = {}
    for _, i in ipairs(again) do if not readListing(sc, i) then sc.missing[#sc.missing + 1] = i end end
    C_Timer.After(#sc.missing > 0 and 1 or 0.01, function() readStep(sc) end)
  else
    sc.unread = #sc.missing
    saveStep(sc)
  end
end

local function beginRead()
  if not scanRequested then return end
  scanRequested = false
  local n = AH and AH.GetNumReplicateItems and AH.GetNumReplicateItems() or 0
  if n == 0 then
    ns.Print("Full scan returned nothing. The server allows one about every 15 minutes - try again later.")
    return
  end
  local kind = ns.HouseKind()
  scan = { t = ns.now(), kind = kind, house = ns.HouseKey(kind), realm = ns.RealmKey(), at = 0, read = 0, saved = 0,
           tries = 0, unread = 0, missing = {}, byItem = {}, ids = {}, names = {}, latest = {}, books = {} }
  ns.Print(string.format("Reading %d listings. Keep the auction house open.", n))
  readStep(scan)
end

function ns.StartFullScan()
  if not atAH then ns.Print("Open the auction house first."); return end
  if not AH or not AH.ReplicateItems then ns.Print("Full scans aren't available on this client."); return end
  if scan then ns.Print("A full scan is still being read."); return end
  scanRequested = true
  scanAnswered = false
  AH.ReplicateItems()
  ns.Print("Full scan started. This can take a few seconds.")
  -- the server ignores a scan asked for too soon after the last one, without saying so
  C_Timer.After(NO_ANSWER, function()
    if scanAnswered then return end
    ns.Print(string.format("No answer to the full scan, so prices have NOT been updated (last full scan: %s). The "
      .. "server allows one about every 15 minutes, counting Auctionator's.", ns.Ago(ns.db.lastFullScan)))
  end)
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
frame:SetScript("OnEvent", function(_, event, arg1)
  if event == "AUCTION_HOUSE_SHOW" then
    atAH = true
    if ns.OfferReload and C_Timer then C_Timer.After(1.5, function() ns.OfferReload() end) end
  elseif event == "AUCTION_HOUSE_CLOSED" then
    atAH = false
    if scan and scan.at < (AH.GetNumReplicateItems() or 0) then
      scan = nil
      ns.Print("Full scan stopped: the auction house was closed before it was read. Prices have NOT been updated.")
    end
    scanRequested = false
  elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" or event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
    onBrowse()
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    onCommodity(arg1)
  elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
    onItem(arg1)
  elseif event == "REPLICATE_ITEM_LIST_UPDATE" then
    -- the first answer starts the reading; later ones only add to the list being read
    if scanRequested and not scanAnswered then
      scanAnswered = true
      C_Timer.After(1, beginRead)
    end
  end
end)

ns.OnReady(function()
  -- notice full scans that another addon (Auctionator) starts, not only /pb scan
  if AH and AH.ReplicateItems and hooksecurefunc then
    hooksecurefunc(AH, "ReplicateItems", function()
      if not scan then scanRequested, scanAnswered = true, false end
    end)
  end
  for _, ev in ipairs({
    "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED",
    "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
    "COMMODITY_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_UPDATED",
    "REPLICATE_ITEM_LIST_UPDATE",
  }) do
    pcall(frame.RegisterEvent, frame, ev)
  end
end)
