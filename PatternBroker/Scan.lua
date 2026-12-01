-- Pattern Broker: records prices from the auction house.
-- Passive: every search you make is saved. Active: /pb scan runs a full scan
-- (the server allows one about every 15 minutes). Full scans started by other addons (Auctionator's
-- Full Scan button) are saved too, and the latest one per house is kept for the companion to upload.
local ADDON, ns = ...

local AH = C_AuctionHouse
local frame = CreateFrame("Frame")
local atAH = false
local scanRequested = false
local scanTimer

local function itemIDFromKey(itemKey)
  return itemKey and itemKey.itemID
end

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
      if not b then b = { low = r.minPrice, units = 0 }; byItem[id] = b end
      if r.minPrice < b.low then b.low = r.minPrice end
      b.units = b.units + (r.totalQuantity or 0)
    end
  end
  for id, b in pairs(byItem) do
    -- browse rows have no market price, so lowest stands in for it
    ns.Record(id, b.low, b.low, b.units, ns.SRC_SEARCH)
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
    ns.Record(itemID, low, market, units, ns.SRC_SEARCH)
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
    ns.Record(id, low, market, units, ns.SRC_SEARCH)
    ns.LearnName(id, ns.ItemName(id))
  end
end

---------------------------------------------------------------------------
-- Item details from the game: Blizzard's web database is missing thousands of WoW Forever items
-- (no name, type or slot), so the addon notes what the game knows and the companion sends it on.
-- ns.db.itemInfo[itemID] = { type id, subtype id, slot, rarity, item level, required level,
--                            name, type name, subtype name, merchant price }
---------------------------------------------------------------------------
local BOOK_LEVELS = 8           -- cheapest prices kept per item from a full scan, for flips from your scan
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
local function processReplicate()
  scanTimer = nil
  if not scanRequested then return end
  scanRequested = false
  local n = AH and AH.GetNumReplicateItems and AH.GetNumReplicateItems() or 0
  if n == 0 then
    ns.Print("Full scan returned nothing. The server allows one about every 15 minutes - try again later.")
    return
  end
  local byItem, names = {}, {}
  -- replicate indexes start at 0
  for i = 0, n - 1 do
    local name, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID = AH.GetReplicateItemInfo(i)
    if itemID and buyout and buyout > 0 then
      local qty = math.max(1, count or 1)
      local list = byItem[itemID]
      if not list then list = {}; byItem[itemID] = list end
      list[#list + 1] = { price = math.floor(buyout / qty + 0.5), qty = qty }
      if name and name ~= "" then names[itemID] = name end
    end
  end
  local items = 0
  -- the latest full scan per house, compact, for the companion's play mode to send to the phone app
  local kind = ns.HouseKind()
  local latest = { t = ns.now(), kind = kind, realm = ns.RealmKey(), items = {} }
  for itemID, list in pairs(byItem) do
    local low, market, units = ns.Summarise(list)
    ns.Record(itemID, low, market, units, ns.SRC_FULLSCAN)
    ns.LearnName(itemID, names[itemID])
    latest.items[itemID] = { low, market, units }
    ns.NoteItem(itemID)
    items = items + 1
  end
  ns.db.lastScans = ns.db.lastScans or {}
  ns.db.lastScans[kind] = latest
  -- the cheapest listings of each item, for working out flips from this scan straight away (Deals.lua):
  -- books[item] = { price, units, price, units, ... } for up to BOOK_LEVELS prices, cheapest first
  local books = {}
  for itemID, list in pairs(byItem) do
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
    books[itemID] = flat
  end
  ns.db.scanBooks = ns.db.scanBooks or {}
  ns.db.scanBooks[kind] = { t = latest.t, items = books }
  if ns.RefreshDeals then ns.RefreshDeals() end
  ns.db.lastFullScan = ns.now()
  ns.Print(string.format("Full scan saved: %d listings, %d different items. Type /reload to send it to the phone app.",
    n, items))
end

function ns.StartFullScan()
  if not atAH then ns.Print("Open the auction house first."); return end
  if not AH or not AH.ReplicateItems then ns.Print("Full scans aren't available on this client."); return end
  scanRequested = true
  AH.ReplicateItems()
  ns.Print("Full scan started. This can take a few seconds.")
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
  elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" or event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
    onBrowse()
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    onCommodity(arg1)
  elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
    onItem(arg1)
  elseif event == "REPLICATE_ITEM_LIST_UPDATE" then
    -- the list can arrive in several parts; wait until it settles
    if scanRequested then
      if scanTimer then scanTimer:Cancel() end
      scanTimer = C_Timer.NewTimer(2, processReplicate)
    end
  end
end)

ns.OnReady(function()
  -- notice full scans that another addon (Auctionator) starts, not only /pb scan
  if AH and AH.ReplicateItems and hooksecurefunc then
    hooksecurefunc(AH, "ReplicateItems", function() scanRequested = true end)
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
