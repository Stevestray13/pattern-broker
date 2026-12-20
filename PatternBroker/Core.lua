-- Pattern Broker: core data store and helpers.
local ADDON, ns = ...
ns = ns or {}
PatternBroker = ns

ns.VERSION = "0.9.0"
ns.DAY = 86400
-- Your own price points only feed "your scan" lines and the re-check of deals (the newest point, and a 14-day
-- average); the long history lives in the cloud. The saved file is rewritten on every /reload, so keep it small.
ns.RAW_DAYS = 3           -- keep every point this long, then fold into daily summaries
ns.SUMMARY_DAYS = 14      -- keep daily summaries this long
ns.MERGE_WINDOW = 600     -- points from the same source within 10 minutes replace each other
ns.MARKET_SHARE = 0.15    -- market price = mean of the cheapest 15% of units

local BLACKWATER_ZONES = { ["Booty Bay"] = true, ["Gadgetzan"] = true, ["Everlook"] = true }

-- Source codes stored with each point: s = your search, f = full scan, a = official API (companion)
ns.SRC_SEARCH, ns.SRC_FULLSCAN = "s", "f"

local function now() return time() end
ns.now = now

function ns.Print(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99Pattern Broker|r: " .. tostring(msg))
end

---------------------------------------------------------------------------
-- Saved data
---------------------------------------------------------------------------
local DEFAULTS = {
  version = 1,
  houses = {},      -- [houseKey] = { items = { [itemID] = { p = {...}, d = {...} } } }
  names = {},       -- [itemName] = itemID, learned from scans (mail only gives names)
  sales = {},       -- list of sale / purchase / expiry records from the mailbox
  unknownMail = {}, -- [subject] = time, auction mail the addon didn't recognise
  chars = {},       -- [character GUID] = { name, profs = { [skill id] = rank }, known = { [item made] = true },
                    --   scanned = { [skill id] = time the profession window was last read } }
  trades = {},      -- your own trades: purchase, listings and sales (Trades.lua)
  settings = { sessionLimit = 0, minSightings = 5 },
}

local function fillDefaults(db, defaults)
  for k, v in pairs(defaults) do
    if db[k] == nil then
      if type(v) == "table" then
        db[k] = {}
        fillDefaults(db[k], v)
      else
        db[k] = v
      end
    elseif type(v) == "table" and type(db[k]) == "table" then
      fillDefaults(db[k], v)
    end
  end
end

function ns.InitDB()
  PatternBrokerDB = PatternBrokerDB or {}
  fillDefaults(PatternBrokerDB, DEFAULTS)
  ns.db = PatternBrokerDB
end

---------------------------------------------------------------------------
-- Which auction house are we at?
---------------------------------------------------------------------------
-- Horde and Alliance houses are per faction. The neutral Blackwater house sits in goblin towns.
function ns.HouseKind()
  local zone = (GetZoneText and GetZoneText()) or ""
  local sub = (GetSubZoneText and GetSubZoneText()) or ""
  if BLACKWATER_ZONES[zone] or BLACKWATER_ZONES[sub] then return "Blackwater" end
  return UnitFactionGroup("player") or "Unknown"
end

-- WoW Forever has no realm names, so the server number in your character's ID is used instead.
function ns.RealmKey()
  local name = GetRealmName and GetRealmName()
  if name and name ~= "" then return name end
  local guid = UnitGUID and UnitGUID("player")
  local id = type(guid) == "string" and guid:match("^Player%-(%d+)%-")
  return id and ("server" .. id) or "Realm"
end

function ns.HouseKey(kind)
  return ns.RealmKey() .. "|" .. (kind or ns.HouseKind())
end

-- Versions before 0.4 saved prices under a blank realm ("|Horde"). Move them to this realm once.
function ns.MigrateHouses()
  local realm = ns.RealmKey()
  if realm == "Realm" then return end
  local old = {}
  for key in pairs(ns.db.houses) do
    if key:sub(1, 1) == "|" then old[#old + 1] = key end
  end
  for _, key in ipairs(old) do
    if not ns.db.houses[realm .. key] then
      ns.db.houses[realm .. key] = ns.db.houses[key]
      ns.db.houses[key] = nil
    end
  end
end

local function houseItems(key)
  local houses = ns.db.houses
  houses[key] = houses[key] or { items = {} }
  return houses[key].items
end

---------------------------------------------------------------------------
-- Prices
---------------------------------------------------------------------------
-- entries = list of { price = copper per unit, qty = units }
-- returns lowest unit price, market price, total units, listing count
function ns.Summarise(entries)
  local n = #entries
  if n == 0 then return nil end
  table.sort(entries, function(a, b) return a.price < b.price end)
  local total = 0
  for i = 1, n do total = total + (entries[i].qty or 1) end
  local want = math.max(1, math.floor(total * ns.MARKET_SHARE + 0.5))
  local taken, sum = 0, 0
  for i = 1, n do
    local q = math.min(entries[i].qty or 1, want - taken)
    if q <= 0 then break end
    sum = sum + entries[i].price * q
    taken = taken + q
  end
  local market = math.floor(sum / taken + 0.5)
  return entries[1].price, market, total, n
end

-- Store one observation. Point layout: { time, lowest, market, units, source }
function ns.Record(itemID, low, market, units, src, houseKey)
  if not itemID or not low or low <= 0 then return end
  local items = houseItems(houseKey or ns.HouseKey())
  local rec = items[itemID]
  if not rec then rec = { p = {}, d = {} }; items[itemID] = rec end
  local t = now()
  local last = rec.p[#rec.p]
  local point = { t, low, market or low, units or 0, src }
  if src == ns.SRC_FULLSCAN then
    -- one full-scan point per item per day: a later scan the same day replaces the earlier one
    local day = t - (t % ns.DAY)
    for i = #rec.p, 1, -1 do
      local pt = rec.p[i]
      if pt[1] < day then break end
      if pt[5] == src then table.remove(rec.p, i); break end
    end
    rec.p[#rec.p + 1] = point
  elseif last and last[5] == src and (t - last[1]) < ns.MERGE_WINDOW then
    rec.p[#rec.p] = point
  else
    rec.p[#rec.p + 1] = point
  end
end

function ns.LearnName(itemID, name)
  if itemID and name and name ~= "" then ns.db.names[name] = itemID end
end

-- Item ID for a name from the mailbox. Random-suffix gear ("Cerulean Talisman of the Monkey") is
-- known by its base name, so the " of ..." endings are tried away. Second result: true if one was.
function ns.ItemIDForName(name)
  if type(name) ~= "string" then return nil end
  local id = ns.db.names[name]
  if id then return id, false end
  local base = name
  while true do
    base = base:match("^(.+) of .-$")
    if not base then return nil end
    if ns.db.names[base] then return ns.db.names[base], true end
  end
end

function ns.ItemName(itemID)
  if C_Item and C_Item.GetItemNameByID then
    local n = C_Item.GetItemNameByID(itemID)
    if n then return n end
  end
  if GetItemInfo then return (GetItemInfo(itemID)) end
end

-- Latest point and simple stats from your own observations
function ns.LocalStats(itemID, houseKey)
  local house = ns.db.houses[houseKey or ns.HouseKey()]
  local rec = house and house.items[itemID]
  if not rec or #rec.p == 0 then return nil end
  local last = rec.p[#rec.p]
  local cutoff = now() - 14 * ns.DAY
  local sum, n = 0, 0
  for i = 1, #rec.p do
    local pt = rec.p[i]
    if pt[1] >= cutoff then sum = sum + pt[3]; n = n + 1 end
  end
  for i = 1, #rec.d do
    local dd = rec.d[i]
    if dd[1] >= cutoff then sum = sum + dd[2]; n = n + 1 end
  end
  return {
    lastTime = last[1], lastLow = last[2], lastMarket = last[3], lastUnits = last[4],
    avg14 = n > 0 and math.floor(sum / n + 0.5) or nil, sightings = #rec.p + #rec.d,
  }
end

---------------------------------------------------------------------------
-- Keep the saved file small: fold old points into one summary per day
---------------------------------------------------------------------------
-- Daily summary layout: { dayStart, average market, lowest low, average units, points }
function ns.Prune()
  local t = now()
  local rawCut = t - ns.RAW_DAYS * ns.DAY
  local sumCut = t - ns.SUMMARY_DAYS * ns.DAY
  for _, house in pairs(ns.db.houses) do
    for itemID, rec in pairs(house.items) do
      local keep, byDay = {}, {}
      for i = 1, #rec.p do
        local pt = rec.p[i]
        if pt[1] >= rawCut then
          keep[#keep + 1] = pt
        else
          local day = pt[1] - (pt[1] % ns.DAY)
          local b = byDay[day]
          if not b then b = { day, 0, pt[2], 0, 0 }; byDay[day] = b end
          b[2] = b[2] + pt[3]
          b[3] = math.min(b[3], pt[2])
          b[4] = b[4] + pt[4]
          b[5] = b[5] + 1
        end
      end
      for _, b in pairs(byDay) do
        b[2] = math.floor(b[2] / b[5] + 0.5)
        b[4] = math.floor(b[4] / b[5] + 0.5)
        rec.d[#rec.d + 1] = b
      end
      local days = {}
      for i = 1, #rec.d do if rec.d[i][1] >= sumCut then days[#days + 1] = rec.d[i] end end
      table.sort(days, function(a, b) return a[1] < b[1] end)
      rec.p, rec.d = keep, days
      if #keep == 0 and #days == 0 then house.items[itemID] = nil end
    end
  end
end

---------------------------------------------------------------------------
-- Official data written by the companion script
---------------------------------------------------------------------------
-- PatternBroker_Official.houses[kind].items[itemID] =
--   { lowest, market, units, avg14, avg3, soldPerDay, bestSellDay, bestBuyDay, hoursOfData,
--     days behind avg14 (at most 14), 1 if random-suffix gear is mixed under this ID }
function ns.Official(itemID, kind)
  local data = PatternBroker_Official
  if type(data) ~= "table" or type(data.houses) ~= "table" then return nil end
  local house = data.houses[kind or UnitFactionGroup("player")]
  if not house or not house.items then return nil end
  local row = house.items[itemID]
  if not row then return nil end
  return {
    low = row[1], market = row[2], units = row[3], avg14 = row[4], avg3 = row[5],
    soldPerDay = row[6], sellDay = row[7], buyDay = row[8], hours = row[9],
    days = row[10], mixed = row[11] == 1, soldHour = row[12], soldHourValue = row[13],
    sale24 = row[14], sale7d = row[15], lastSale = row[16], lastSaleAt = row[17], timing = row[18],
    snapshot = house.snapshot,
  }
end

-- Weekend study for one item, or nil. Changes are fractions (0.08 = 8% higher at the weekend).
-- PatternBroker_Official.weekend[kind].items[itemID] =
--   { change, units listed change, sales change (all per mille), weekends, 1 if same way every
--     weekend, weekday price, weekend price, 1 if one-sided }
local function perMille(v) return v and v / 1000 end
function ns.Weekend(itemID, kind)
  local data = PatternBroker_Official
  local w = type(data) == "table" and type(data.weekend) == "table" and data.weekend[kind or UnitFactionGroup("player")]
  local row = w and w.items and w.items[itemID]
  if not row then return nil end
  return { change = perMille(row[1]), supply = perMille(row[2]), sales = perMille(row[3]), weekends = row[4],
           consistent = row[5] == 1, weekdayPrice = row[6], weekendPrice = row[7], oneSided = row[8] == 1 }
end

-- The whole auction house: { change, supply, sales, items, weekends, up, down, oneSided }
function ns.WeekendIndex(kind)
  local data = PatternBroker_Official
  local w = type(data) == "table" and type(data.weekend) == "table" and data.weekend[kind or UnitFactionGroup("player")]
  local ix = w and w.index
  if not ix then return nil end
  return { change = perMille(ix[1]), supply = perMille(ix[2]), sales = perMille(ix[3]), items = ix[4] or 0,
           weekends = ix[5] or 0, up = ix[6] or 0, down = ix[7] or 0, oneSided = ix[8] == 1 }
end

-- Price floor for one item, or nil: a price where far more units sit than just above it.
-- PatternBroker_Official.floors[kind][itemID] = { floor price, units at it, units cheaper, units between
--   it and the next price, next price, days of sales to clear it, units ending within 2 h, flip profit, flip units }
function ns.Floor(itemID, kind)
  local data = PatternBroker_Official
  local f = type(data) == "table" and type(data.floors) == "table" and data.floors[kind or UnitFactionGroup("player")]
  local row = f and f[itemID]
  if not row then return nil end
  return { price = row[1], units = row[2], inFront = row[3] or 0, between = row[4] or 0, nextPrice = row[5],
           gap = row[5] and row[1] > 0 and (row[5] / row[1] - 1) or nil, clearDays = row[6], ending = row[7] or 0,
           flip = row[8], flipUnits = row[9] }
end

function ns.ClearsIn(days)
  if not days then return "-" end
  if days < 2 then return string.format("%d h", math.max(1, math.floor(days * 24 + 0.5))) end
  return string.format("%d days", math.floor(days + 0.5))
end

function ns.Percent(v)
  if not v then return "-" end
  return string.format("%+d%%", math.floor(v * 100 + 0.5))
end

---------------------------------------------------------------------------
-- Formatting
---------------------------------------------------------------------------
-- When to list an item at one house, from the hourly data. timing = { thin start hour (UTC), usual lowest
-- price then, cheapest start hour (UTC), usual lowest price then, days it ran out or nearly, days seen, start hour
-- of the most new listings }. Hours are shown on this PC's clock. Returns the long text and a short one, or nil.
local TIMING_HOURS = 3
local function localHour(utcHour)
  local now = time()
  local offset = math.floor((now - time(date("!*t", now))) / 3600 + 0.5)
  return (utcHour + offset) % 24
end
local function span(utcHour)
  local h = localHour(utcHour)
  return string.format("%02d:00-%02d:00", h, (h + TIMING_HOURS) % 24)
end
-- Sold out at a house: none listed at the latest hourly snapshot, but seen in the last 3 days and selling.
-- Returns { lastSeen = time, lastLow = copper, usual = copper, timing = {...} } or nil.
function ns.SoldOut(itemID, kind)
  local data = PatternBroker_Official
  local house = type(data) == "table" and type(data.houses) == "table" and data.houses[kind]
  local row = house and house.soldOut and house.soldOut[itemID]
  if not row then return nil end
  return { lastSeen = row[1], lastLow = row[2], usual = row[3], timing = row[4] }
end

function ns.TimingText(itemID, kind)
  local o = ns.Official(itemID, kind) or ns.SoldOut(itemID, kind)
  local t = o and o.timing
  if type(t) ~= "table" or not t[1] or not t[3] or not t[4] then return nil end
  local long = string.format("Best time to list at %s: %s, when few are listed%s. Cheapest %s (usually %s)",
    kind, span(t[1]), t[2] and (" and the lowest is usually " .. ns.Money(t[2])) or "", span(t[3]), ns.Money(t[4]))
  if (t[5] or 0) > 0 then
    long = long .. string.format("; it ran out or nearly on %d of the last %d days", t[5], t[6] or 0)
  end
  long = long .. "."
  if t[7] then
    long = long .. string.format(" Most new listings arrive %s: list before then, and only what sells by then.",
      span(t[7]))
  end
  local short = span(t[1]) .. (t[2] and (", about " .. ns.Money(t[2])) or "")
    .. "  ·  cheapest " .. span(t[3])
  return long, short
end

function ns.Money(copper)
  if not copper then return "?" end
  copper = math.floor(copper + 0.5)
  if GetCoinTextureString then return GetCoinTextureString(copper) end
  local g = math.floor(copper / 10000)
  local s = math.floor((copper % 10000) / 100)
  local c = copper % 100
  if g > 0 then return string.format("%dg %02ds %02dc", g, s, c) end
  if s > 0 then return string.format("%ds %02dc", s, c) end
  return string.format("%dc", c)
end

-- Outliers for one item at any house: { { house, "empty"/"high"/"low", now, usual, ratio, sold a day, list at } }
function ns.OutliersFor(itemID)
  local data = PatternBroker_Official
  local out = {}
  if type(data) ~= "table" or type(data.outliers) ~= "table" then return out end
  for house, list in pairs(data.outliers) do
    for _, o in ipairs(list) do
      if o[2] == itemID then out[#out + 1] = { house, o[1], o[3], o[4], (o[5] or 0) / 1000, o[6], o[11] } end
    end
  end
  return out
end

-- The addon's version, from its .toc (bumped with every change, so you can tell what's installed)
do
  local get = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
  ns.VERSION = get and get("PatternBroker", "Version") or "?"
end

-- How old the newest prices the addon loaded are (seconds), or nil with none. The game only reads new prices
-- on /reload or login; play mode keeps the file on disk current, Blizzard publishes hourly.
function ns.PricesAge()
  local data = PatternBroker_Official
  if type(data) ~= "table" or type(data.houses) ~= "table" then return nil end
  local newest
  for _, h in pairs(data.houses) do
    if h.snapshot and (not newest or h.snapshot > newest) then newest = h.snapshot end
  end
  return newest and (now() - newest) or nil
end

-- Blizzard publishes at about :21, the cloud takes it at :30 and play mode fetches it a few minutes later, so
-- the newest prices are normally up to about 80 minutes old just before the next ones arrive. Past this,
-- newer ones should be on disk (if play mode is running).
ns.STALE_AFTER = 90 * 60

-- Newest snapshot time in the loaded prices (or nil)
local function loadedSnapshot()
  local age = ns.PricesAge()
  return age and (now() - age) or nil
end

-- Offer to load newer prices: only when they're over STALE_AFTER old, never in combat, and never twice for the
-- same loaded prices (remembered across reloads): if a reload brought nothing newer, say so once instead.
function ns.OfferReload()
  local age, snap = ns.PricesAge(), loadedSnapshot()
  if not age or age < ns.STALE_AFTER or not ns.db then return end
  if InCombatLockdown and InCombatLockdown() then return end
  if ns.db.reloadOfferedFor == snap then
    if not ns.saidNoNewer then
      ns.saidNoNewer = true
      ns.Print(string.format("no newer prices on disk yet (these are %s old). Check play mode is running and "
        .. "connected; the next hourly update follows soon.", (ns.Ago(snap):gsub(" ago$", ""))))
    end
    return
  end
  ns.db.reloadOfferedFor = snap
  if StaticPopup_Show then StaticPopup_Show("PATTERNBROKER_RELOAD", (ns.Ago(snap):gsub(" ago$", ""))) end
end

function ns.Ago(t)
  if not t then return "never" end
  local d = now() - t
  if d < 90 then return "just now" end
  if d < 5400 then return string.format("%d min ago", math.floor(d / 60 + 0.5)) end
  if d < 2 * ns.DAY then return string.format("%d h ago", math.floor(d / 3600 + 0.5)) end
  return string.format("%d days ago", math.floor(d / ns.DAY + 0.5))
end

---------------------------------------------------------------------------
-- Start-up
---------------------------------------------------------------------------
ns.readyHooks = {}
function ns.OnReady(fn) ns.readyHooks[#ns.readyHooks + 1] = fn end

local boot = CreateFrame("Frame")
boot:RegisterEvent("ADDON_LOADED")
boot:RegisterEvent("PLAYER_LOGIN")
boot:SetScript("OnEvent", function(self, event, name)
  if event == "PLAYER_LOGIN" then        -- the character's ID is known from here on
    if ns.db then ns.MigrateHouses() end
    return
  end
  if name ~= ADDON then return end
  ns.InitDB()
  ns.Prune()
  for i = 1, #ns.readyHooks do ns.readyHooks[i]() end
  self:UnregisterEvent("ADDON_LOADED")
end)

-- At login: prices over 3 hours old mean play mode wasn't running (it keeps them current)
ns.OnReady(function()
  local age = ns.PricesAge()
  if age and age > 3 * 3600 and C_Timer then
    C_Timer.After(6, function()
      ns.Print(string.format("prices are %s old. Is play mode running? It keeps them current on disk; then "
        .. "/reload (or the Load latest prices button) loads them. A /pb scan updates the house you're at straight away.",
        (ns.Ago(now() - age):gsub(" ago$", ""))))
    end)
  end
end)
