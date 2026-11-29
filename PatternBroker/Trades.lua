-- Pattern Broker: your own trades, from purchase to sale, so deals get real success numbers.
--
--   * Buying: the auction house's own buy calls are watched (this sees purchases made through Auctionator
--     too). "Auction won" mail is the backup when a purchase wasn't seen. A purchase of an item on the deals
--     list is tied to that deal: its reason, resale price, expected profit and where to sell it.
--   * Listing: posts of an item you hold a trade in are noted, with the deposit.
--   * Selling: "Auction successful" mail is matched to your oldest units of that item first (net of the cut).
--     Expired and cancelled mail mark a listing as returned; its deposit counts as lost.
-- Nothing here buys or sells anything. The companion reads these trades to weigh its track record.
local ADDON, ns = ...

local frame = CreateFrame("Frame")
local DAY = 86400
local HOLD_DAYS = 14          -- after this a trade with units left counts as "still holding"

local function trades() return ns.db.trades end

local function itemName(id)
  local name = (C_Item and C_Item.GetItemInfo and C_Item.GetItemInfo(id)) or (GetItemInfo and GetItemInfo(id))
  return name or ns.ItemName(id)
end

-- The deal for this item at the house you're at, from the companion's latest list
local function currentDeal(itemID, kind)
  local data = PatternBroker_Official
  local list = type(data) == "table" and type(data.deals) == "table" and data.deals[kind]
  for _, d in ipairs(list or {}) do
    -- d = { itemID, name, lowest, sell for, units to buy, expected profit, confidence, why, {reasons} }
    if d[1] == itemID then return d end
  end
end

local function sellHouse(why, kind)
  local other = type(why) == "string" and why:match("^Sell at (%a+)")
  return other or kind
end

local function cutAt(kind) return kind == "Blackwater" and 0.15 or 0.05 end

-- A new trade. cost = total paid in copper.
local function addTrade(itemID, qty, cost, source, kind)
  if not itemID or not qty or qty < 1 then return end
  kind = kind or ns.HouseKind()
  local d = currentDeal(itemID, kind)
  local t = {
    id = (ns.db.nextTrade or 1), item = itemID, name = itemName(itemID), t = ns.now(), at = kind,
    who = UnitGUID and UnitGUID("player"), qty = qty, cost = cost or 0, source = source,
    sold = 0, got = 0, lost = 0, posts = {},
  }
  ns.db.nextTrade = t.id + 1
  if d then
    local why = (d[8] or "Dip"):gsub(" %+%d+$", ""):gsub(" %(quick%)$", "")
    t.why, t.sellFor, t.conf = why, d[4], d[7]
    t.sellAt = sellHouse(why, kind)
    -- the expected profit for what you bought, at the deal's resale price
    t.expected = math.floor((d[4] * (1 - cutAt(t.sellAt)) * qty) - (cost or 0) + 0.5)
  end
  table.insert(trades(), t)
  if ns.RefreshDeals then ns.RefreshDeals() end
  local each = qty > 0 and math.floor((cost or 0) / qty + 0.5) or 0
  if t.why then
    ns.Print(string.format("Tracking a trade: %d x %s at %s each (%s: sell %s for %s).", qty, t.name or "?",
      ns.Money(each), t.why, t.sellAt == kind and "here" or ("at " .. t.sellAt), ns.Money(t.sellFor)))
  else
    ns.Print(string.format("Tracking a purchase: %d x %s at %s each (not on the deals list).", qty, t.name or "?",
      ns.Money(each)))
  end
  return t
end
ns.AddTrade = addTrade

-- Trades of this item with units not yet sold, oldest first
local function openTrades(itemID, name)
  local out = {}
  for _, t in ipairs(trades()) do
    if (t.item == itemID or (name and t.name == name)) and t.sold < t.qty and not t.closed then
      out[#out + 1] = t
    end
  end
  table.sort(out, function(a, b) return a.t < b.t end)
  return out
end

---------------------------------------------------------------------------
-- Watching the auction house
---------------------------------------------------------------------------
local pending                  -- a commodity purchase in progress: { item, qty, total }
local pendingItems = {}        -- [auctionID] = { item, qty, total }
local recent = {}              -- purchases seen by the hooks, for matching their mail: { item, qty, cost, t }

local function purchased(itemID, qty, total)
  local t = addTrade(itemID, qty, total, "seen")
  if t then recent[#recent + 1] = { trade = t, item = itemID, name = t.name, qty = qty, cost = total, t = ns.now() } end
end

-- Mail only gives the item's name, and its ID only if the addon has learned it
local function same(item, name, id, mailName)
  return (id and item == id) or (mailName and name == mailName)
end

local function hook(name, fn)
  if C_AuctionHouse and type(C_AuctionHouse[name]) == "function" and hooksecurefunc then
    hooksecurefunc(C_AuctionHouse, name, fn)
  end
end

local function itemFromLocation(loc)
  local ok, id = pcall(function() return C_Item.GetItemID(loc) end)
  return ok and id or nil
end

-- Units of a trade that are neither sold nor up on the auction house
local function unposted(t)
  local listed = 0
  for _, p in ipairs(t.posts) do if p.state == "listed" then listed = listed + (p.left or p.qty) end end
  return t.qty - t.sold - listed
end

-- A listing is shared out over your trades of that item, oldest first, each taking the units it still holds,
-- so 6 recipes bought as 6 trades get one listing each (and each its share of the deposit).
local function notePost(itemID, qty, unitPrice, deposit)
  local open = itemID and openTrades(itemID) or {}
  if #open == 0 then return end                                  -- only items you hold a trade in
  qty, deposit = qty or 1, deposit or 0
  local left = qty
  for i, t in ipairs(open) do
    if left <= 0 then break end
    local n = (i == #open) and left or math.min(left, math.max(0, unposted(t)))
    if n > 0 then
      t.posts[#t.posts + 1] = { t = ns.now(), qty = n, left = n, price = unitPrice, at = ns.HouseKind(),
                                deposit = math.floor(deposit * n / qty + 0.5), state = "listed" }
      left = left - n
    end
  end
  if ns.RefreshDeals then ns.RefreshDeals() end
end

local function setupHooks()
  hook("StartCommoditiesPurchase", function(itemID, qty)
    pending = { item = itemID, qty = qty }
  end)
  hook("ConfirmCommoditiesPurchase", function(itemID, qty)
    if pending and pending.item == itemID then
      pending.qty, pending.confirmed = qty, true
    else
      pending = { item = itemID, qty = qty, confirmed = true }
    end
    pending.money = GetMoney and GetMoney()
  end)
  hook("PlaceBid", function(auctionID, bid)
    local ok, info = pcall(C_AuctionHouse.GetAuctionInfoByID, auctionID)
    if ok and type(info) == "table" and info.itemKey and info.buyoutAmount and bid and bid >= info.buyoutAmount then
      pendingItems[auctionID] = { item = info.itemKey.itemID, qty = info.quantity or 1, total = bid }
    end
  end)
  hook("PostCommodity", function(loc, duration, qty, unitPrice)
    local id = itemFromLocation(loc)
    local ok, dep = pcall(C_AuctionHouse.CalculateCommodityDeposit, id, duration, qty)
    notePost(id, qty, unitPrice, ok and dep or 0)
  end)
  hook("PostItem", function(loc, duration, qty, bid, buyout)
    local id = itemFromLocation(loc)
    local ok, dep = pcall(C_AuctionHouse.CalculateItemDeposit, loc, duration, qty)
    -- the buyout is for each one: posting 4 recipes at 65s 90c lists 4 auctions of 65s 90c
    notePost(id, qty, buyout, ok and dep or 0)
  end)
end

frame:SetScript("OnEvent", function(_, event, a, b)
  if event == "COMMODITY_PRICE_UPDATED" then
    if pending then pending.total = b end                      -- (unit price, total price)
  elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
    if pending and pending.confirmed then
      local total = pending.total
      if not total and pending.money and GetMoney then total = pending.money - GetMoney() end
      purchased(pending.item, pending.qty, total)
    end
    pending = nil
  elseif event == "COMMODITY_PURCHASE_FAILED" then
    pending = nil
  elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then
    local p = pendingItems[a]
    if p then purchased(p.item, p.qty, p.total); pendingItems[a] = nil end
  end
end)

---------------------------------------------------------------------------
-- Mail: purchases not seen above, sales, returns
---------------------------------------------------------------------------
-- The oldest listing still up, preferring one of exactly this many units
local function oldestPost(t, qty)
  local best
  for _, p in ipairs(t.posts) do
    if p.state == "listed" and (not best or ((p.left or p.qty) == qty and (best.left or best.qty) ~= qty)) then
      best = p
    end
  end
  if best then return best end
  -- older versions noted every listing of an item on its first trade: take one of the listings a trade
  -- holds beyond its own units
  for _, o in ipairs(trades()) do
    if o ~= t and o.item == t.item and unposted(o) < 0 then
      for _, p in ipairs(o.posts or {}) do
        if p.state == "listed" and (not best or ((p.left or p.qty) == qty and (best.left or best.qty) ~= qty)) then
          best = p
        end
      end
    end
  end
  return best
end

local function onMail(e)
  local id = e.id or ns.ItemIDForName(e.item)
  if e.kind == "bought" then
    -- already seen by the hooks? (same item, amount and quantity)
    for i, r in ipairs(recent) do
      if same(r.item, r.name, id, e.item) and r.qty == (e.qty or 1) and math.abs((r.cost or 0) - (e.amount or 0)) <= 1 then
        table.remove(recent, i)
        r.trade.mailed = true
        return
      end
    end
    for _, t in ipairs(trades()) do                  -- or seen before a /reload
      if same(t.item, t.name, id, e.item) and t.qty == (e.qty or 1) and math.abs(t.cost - (e.amount or 0)) <= 1
          and t.source ~= "mail" and not t.mailed and ns.now() - t.t < 3 * DAY then
        t.mailed = true
        return
      end
    end
    if id and ns.now() - (e.t or ns.now()) < 2 * DAY then
      local t = addTrade(id, e.qty or 1, e.amount or 0, "mail")
      if t then t.t, t.mailed = e.t or t.t, true end
    end
  elseif e.kind == "sold" then
    local left = e.qty or 1
    local net = (e.amount or 0) - (e.cut or 0)
    local blackwater = (e.amount or 0) > 0 and (e.cut or 0) / e.amount > 0.1
    for _, t in ipairs(openTrades(id, e.item)) do
      if left <= 0 then break end
      local n = math.min(left, t.qty - t.sold)
      t.sold = t.sold + n
      t.got = t.got + math.floor(net * n / (e.qty or 1) + 0.5)
      t.soldAt = blackwater and "Blackwater" or (t.soldAt or (t.at ~= "Blackwater" and t.at) or "Horde")
      t.lastSale = e.t
      local p = oldestPost(t, n)
      if p then
        p.left = math.max(0, (p.left or p.qty) - n)
        if p.left == 0 then p.state = "sold" end
      end
      if t.sold >= t.qty then t.closed = e.t or ns.now() end
      left = left - n
    end
  elseif e.kind == "expired" or e.kind == "cancelled" then
    local n = e.returned or e.qty or 1
    for _, t in ipairs(openTrades(id, e.item)) do
      local p = oldestPost(t, n)
      if p then
        -- the deposit is lost for the part that came back
        t.lost = t.lost + math.floor((p.deposit or 0) * math.min(1, n / math.max(1, p.qty)) + 0.5)
        p.left = math.max(0, (p.left or p.qty) - n)
        p.state = p.left == 0 and (p.qty > n and "part sold" or e.kind) or "listed"
        return
      end
    end
  end
end

function ns.OnMailLogged(e)
  if not ns.db or not e then return end
  onMail(e)
  if ns.RefreshDeals then ns.RefreshDeals() end
end

---------------------------------------------------------------------------
-- Figures
---------------------------------------------------------------------------
-- One trade: profit so far (from units sold), units left, and a short status
function ns.TradeState(t)
  local each = t.qty > 0 and t.cost / t.qty or 0
  local profit = math.floor(t.got - each * t.sold - t.lost + 0.5)
  local left = t.qty - t.sold
  local listed = 0
  for _, p in ipairs(t.posts or {}) do if p.state == "listed" then listed = listed + (p.left or p.qty) end end
  local status
  if left <= 0 then status = "Sold"
  elseif ns.now() - t.t > HOLD_DAYS * DAY then status = "Holding " .. left .. " (old)"
  elseif listed > 0 then status = (t.sold > 0 and (t.sold .. "/" .. t.qty .. " sold, ") or "Listed ") .. math.min(listed, left)
  elseif t.sold > 0 then status = t.sold .. "/" .. t.qty .. " sold"
  else status = "Holding " .. left end
  return profit, left, status, each
end

-- Your trades of one item: { taken, units, profit, closed, won }
function ns.TradeStats(itemID)
  local out = { taken = 0, units = 0, profit = 0, closed = 0, won = 0 }
  for _, t in ipairs(trades()) do
    if t.item == itemID then
      local profit, left = ns.TradeState(t)
      out.taken, out.units, out.profit = out.taken + 1, out.units + t.qty, out.profit + profit
      if left <= 0 then
        out.closed = out.closed + 1
        if profit > 0 then out.won = out.won + 1 end
      end
    end
  end
  if out.taken == 0 then return nil end
  return out
end

-- Totals per reason: { [why] = { taken, closed, won, profit, expected } }, plus the overall total, which also
-- has: spent (paid for everything), received (from sales, after the cut), lost (deposits), and the units still
-- held or selling with what they cost
function ns.TradeTotals()
  local by, all = {}, { taken = 0, closed = 0, won = 0, profit = 0, expected = 0, spent = 0, received = 0, lost = 0,
                        held = 0, heldCost = 0 }
  for _, t in ipairs(trades()) do
    local why = t.why or "Your own pick"
    local r = by[why] or { taken = 0, closed = 0, won = 0, profit = 0, expected = 0 }
    by[why] = r
    local profit, left, _, each = ns.TradeState(t)
    all.spent, all.received, all.lost = all.spent + (t.cost or 0), all.received + (t.got or 0), all.lost + (t.lost or 0)
    if left > 0 then all.held, all.heldCost = all.held + left, all.heldCost + math.floor(each * left + 0.5) end
    for _, x in ipairs({ r, all }) do
      x.taken, x.profit = x.taken + 1, x.profit + profit
      if left <= 0 then
        x.closed = x.closed + 1
        x.expected = x.expected + (t.expected or 0)
        x.doneProfit = (x.doneProfit or 0) + profit
        if profit > 0 then x.won = x.won + 1 end
      end
    end
  end
  return by, all
end

-- Manual entry, for a purchase the addon didn't see: "20" (at the deal's price) or "20@1.05" (gold each)
function ns.TakeDealManually(d, text, kind)
  local qty, gold = (text or ""):match("^%s*(%d+)%s*@?%s*([%d%.]*)%s*$")
  qty = tonumber(qty)
  if not qty or qty < 1 then ns.Print("Type how many you bought, e.g. 20, or 20@1.05 for 1.05 gold each."); return end
  local each = tonumber(gold) and math.floor(tonumber(gold) * 10000 + 0.5) or d.low or 0
  local t = addTrade(d.id, qty, each * qty, "manual", kind)
  if t and not t.why and d.why then         -- the deal may be from the other house's list (e.g. a trip)
    t.why, t.sellFor, t.conf = d.why:gsub(" %+%d+$", ""):gsub(" %(quick%)$", ""), d.usual, d.conf
    t.sellAt = sellHouse(t.why, t.at)
    t.expected = math.floor(d.usual * (1 - cutAt(t.sellAt)) * qty - each * qty + 0.5)
  end
  if ns.RefreshDeals then ns.RefreshDeals() end
end

function ns.ForgetTrade(t)
  for i, x in ipairs(trades()) do
    if x == t then table.remove(trades(), i); ns.Print("Stopped tracking that trade."); break end
  end
  if ns.RefreshDeals then ns.RefreshDeals() end
end

ns.OnReady(function()
  ns.db.trades = ns.db.trades or {}
  setupHooks()
  for _, e in ipairs({ "COMMODITY_PRICE_UPDATED", "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED",
                       "AUCTION_HOUSE_PURCHASE_COMPLETED" }) do
    pcall(frame.RegisterEvent, frame, e)                       -- some may not exist in this client
  end
end)
