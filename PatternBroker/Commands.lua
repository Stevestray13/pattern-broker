-- Pattern Broker: slash commands. /pb or /patternbroker
local ADDON, ns = ...

local function count(t) local n = 0; for _ in pairs(t) do n = n + 1 end; return n end
local record                                     -- the track record, below

local function status()
  ns.Print("Pattern Broker " .. tostring(ns.VERSION) .. ".")
  local data = PatternBroker_Official
  if type(data) == "table" and data.houses then
    for kind, house in pairs(data.houses) do
      ns.Print(string.format("Official prices for %s: %d items, snapshot %s.", kind, count(house.items or {}), ns.Ago(house.snapshot)))
    end
  else
    ns.Print("No official prices yet. Run the companion script, then /reload.")
  end
  for key, house in pairs(ns.db.houses) do
    ns.Print(string.format("Your own observations at %s: %d items.", key, count(house.items)))
  end
  ns.Print(string.format("Auction mails logged: %d. Last full scan: %s.", #ns.db.sales, ns.Ago(ns.db.lastFullScan)))
  for subject in pairs(ns.db.unknownMail) do ns.Print("Auction mail not recognised: " .. subject) end
  local profs = {}
  for id, rank in pairs(ns.MyProfessions and ns.MyProfessions() or {}) do
    profs[#profs + 1] = string.format("%s %d", ns.PROFESSION_NAMES[id] or tostring(id), rank)
  end
  ns.Print("Professions seen: " .. (#profs > 0 and table.concat(profs, ", ") or "none") .. ".")
  local lv = type(data) == "table" and data.levels and data.levels[UnitFactionGroup("player")]
  if lv then
    local parts = {}
    for _, b in ipairs(lv[2] or {}) do
      if math.abs(b[4]) >= 100 then
        parts[#parts + 1] = string.format("levels %d-%d %s", b[1] * 10 + 1, b[1] * 10 + 10, ns.Percent(b[4] / 1000))
      end
    end
    ns.Print(string.format("Sales lately: %s overall%s.", ns.Percent(lv[1] / 1000),
      #parts > 0 and ("; share of sales " .. table.concat(parts, ", ")) or ""))
  end
  record(true)
end

local function deals()
  local data = PatternBroker_Official
  local kind = UnitFactionGroup("player")
  local list = type(data) == "table" and data.deals and data.deals[kind]
  if not list or #list == 0 then
    ns.Print("No deals in the latest data. The companion needs 3 days of prices and 6 watched hours of sales first.")
    return
  end
  ns.Print(string.format("Top deals at the %s auction house (from the companion, %s):", kind, ns.Ago(data.generated)))
  for i = 1, math.min(10, #list) do
    local d = list[i]
    -- d = { itemID, name, lowest, cautious resale price, units to buy, expected profit, confidence }
    ns.Print(string.format("%d. %s (%s) - %s, sell for about %s, buy %d, profit about %s, confidence %d",
      i, d[2] or ns.ItemName(d[1]) or ("item " .. d[1]), d[8] or "Dip", ns.Money(d[3]), ns.Money(d[4]), d[5] or 0,
      ns.Money(d[6]), d[7] or 0))
  end
end

-- record[kind] = { {reason, checked, came true, average share of expected profit, confidence factor} (per mille) }
record = function(summaryOnly)
  local data = PatternBroker_Official
  local kind = UnitFactionGroup("player")
  local rows = type(data) == "table" and data.record and data.record[kind]
  if not rows or #rows == 0 then
    if not summaryOnly then
      ns.Print("No track record yet. Each suggestion is checked once its time is up (about 2 days), so the first results come in a couple of days after the companion starts.")
    end
    return
  end
  local n, hits = 0, 0
  for _, r in ipairs(rows) do n = n + r[2]; hits = hits + r[3] end
  if summaryOnly then
    ns.Print(string.format("Learning: %d earlier suggestions checked at %s, %d came true (%d%%). /pb record for more.",
      n, kind, hits, math.floor(hits / n * 100 + 0.5)))
    return
  end
  table.sort(rows, function(a, b) return a[2] > b[2] end)
  ns.Print(string.format("Track record at the %s auction house (earlier suggestions, checked once their time was up):", kind))
  for _, r in ipairs(rows) do
    ns.Print(string.format("%s: %d of %d came true (%d%%), on average %d%% of the expected profit; confidence x%.2f%s",
      r[1], r[3], r[2], math.floor(r[3] / r[2] * 100 + 0.5), math.floor(r[4] / 10 + 0.5), r[5] / 1000,
      r[2] < 3 and " (too few to use yet)" or ""))
    if (r[6] or 0) > 0 then
      ns.Print(string.format("    your trades: %d of %d made money, %s%s", r[7] or 0, r[6], (r[8] or 0) < 0 and "-" or "+",
        ns.Money(math.abs(r[8] or 0))))
    end
  end
end

local function trades()
  local by, all = ns.TradeTotals()
  if all.taken == 0 then
    ns.Print("No trades tracked yet. Purchases at the auction house are tracked until they sell; right-click a deal for one the addon missed.")
    return
  end
  local done = all.doneProfit or 0
  ns.Print(string.format("Total profit so far: %s%s. Spent %s, received back %s after the cut%s; %d units unsold (cost %s).",
    all.profit < 0 and "-" or "+", ns.Money(math.abs(all.profit)), ns.Money(all.spent), ns.Money(all.received),
    all.lost > 0 and (", deposits lost " .. ns.Money(all.lost)) or "", all.held, ns.Money(all.heldCost)))
  ns.Print(string.format("Your trades: %d taken, %d finished, %d made money, %s%s so far.%s",
    all.taken, all.closed, all.won, all.profit < 0 and "-" or "+", ns.Money(math.abs(all.profit)),
    all.closed > 0 and string.format(" Finished ones made %s%s against %s expected.", done < 0 and "-" or "",
      ns.Money(math.abs(done)), ns.Money(all.expected)) or ""))
  for why, r in pairs(by) do
    ns.Print(string.format("  %s: %d taken, %d finished, %d made money, %s%s", why, r.taken, r.closed, r.won,
      r.profit < 0 and "-" or "+", ns.Money(math.abs(r.profit))))
  end
  ns.Print("The My trades button in the Deals window lists each one.")
end

local function sales()
  local n = #ns.db.sales
  if n == 0 then ns.Print("No auction mail logged yet. Open your mailbox."); return end
  ns.Print("Latest auction mail:")
  for i = n, math.max(1, n - 9), -1 do
    local s = ns.db.sales[i]
    ns.Print(string.format("%s %s x%d %s (%s%s)", s.kind, s.item or "?", s.qty or 1, ns.Money(s.amount),
      s.approx and "seen " or "", ns.Ago(s.t)))
  end
end

-- Your last 7 days, and your best and worst items, in chat
local function signed(m) return (m < 0 and "-" or "+") .. ns.Money(math.abs(m)) end
local function days()
  local list = ns.TradeDays()
  if #list == 0 then ns.Print("No sales or purchases yet. Open your mailbox to bring your sales in."); return end
  ns.Print("Your last 7 days (spent / received / profit):")
  for i = 1, math.min(7, #list) do
    local d = list[i]
    ns.Print(string.format("  %s: %s / %s / %s  (%d sold%s)", d.label, ns.Money(d.spent), ns.Money(d.received),
      signed(d.profit), d.sales, d.expired > 0 and string.format(", %d came back", d.expired) or ""))
  end
  local w = ns.TradePeriod(ns.now() - 6 * ns.DAY)
  ns.Print(string.format("  7 days: spent %s, received %s, profit %s. My trades > By day has every day.", ns.Money(w.spent),
    ns.Money(w.received), signed(w.profit)))
end
local function items()
  local list = ns.TradeItems()
  if #list == 0 then ns.Print("No sales or purchases yet."); return end
  local s = ns.TradeSummary()
  ns.Print(string.format("Profit %s over %d items%s. Best and worst:", signed(s.profit), #list,
    s.roi and string.format(" (a %+d%% return)", math.floor(s.roi * 100 + 0.5)) or ""))
  local function line(r)
    local sold = r.sold > 0 and string.format("sold %d at %s", r.sold, ns.Money(math.floor(r.avgSell + 0.5))) or "none sold yet"
    ns.Print(string.format("  %s: %s (%s, %s)", r.name or "?", signed(r.profit), r.bought > 0 and
      string.format("bought %d at %s", r.bought, ns.Money(math.floor(r.avgBuy + 0.5))) or "farmed or crafted", sold))
  end
  for i = 1, math.min(5, #list) do line(list[i]) end
  if #list > 5 then for i = math.max(6, #list - 2), #list do if list[i].profit < 0 then line(list[i]) end end end
end

local function help()
  ns.Print("/pb status - what data is loaded")
  ns.Print("/pb scan - full auction house scan (at the auction house)")
  ns.Print("/pb deals - open or close the Deals window (works anywhere)")
  ns.Print("/pb auctions - your auctions, and how many are listed cheaper than each")
  ns.Print("/pb worth 10 - leave out flips that make under 10 silver per listing")
  ns.Print("/pb list - top 10 deals in chat")
  ns.Print("/pb sales - your latest sales, purchases and expiries")
  ns.Print("/pb record - how earlier suggestions turned out, per reason")
  ns.Print("/pb trades - your own trades: bought, sold, profit")
  ns.Print("/pb days - spent, received and profit for each of your last 7 days")
  ns.Print("/pb items - your best and worst items, with average buy and sell prices")
  ns.Print("/pb minimap - show or hide the minimap button")
  ns.Print("At the auction house, Deals is also a tab at the bottom.")
end

SLASH_PATTERNBROKER1 = "/pb"
SLASH_PATTERNBROKER2 = "/patternbroker"
SlashCmdList.PATTERNBROKER = function(msg)
  local cmd = (msg or ""):lower():match("^%s*(%S*)")
  if cmd == "scan" then ns.StartFullScan()
  elseif cmd == "status" then status()
  elseif cmd == "deals" then
    if ns.ToggleDealsWindow then ns.ToggleDealsWindow() else deals() end
  elseif cmd == "auctions" then ns.ShowView("auctions")
  elseif cmd == "worth" then
    local silver = tonumber((msg or ""):match("%S+%s+([%d%.]+)"))
    if silver then
      ns.db.settings.effort = math.floor(silver * 100 + 0.5)
      if ns.RefreshDeals then ns.RefreshDeals() end
    end
    ns.Print(string.format("Each listing counts as %s of your time: flips that make less than that per listing are left "
      .. "out. Change it with /pb worth 20 (silver); 0 shows everything.", ns.Money(ns.db.settings.effort or 1000)))
  elseif cmd == "list" then deals()
  elseif cmd == "minimap" then
    if ns.ToggleMinimapButton then ns.ToggleMinimapButton() end
  elseif cmd == "sales" then sales()
  elseif cmd == "record" then record()
  elseif cmd == "trades" or cmd == "trade" then trades()
  elseif cmd == "days" or cmd == "history" then days()
  elseif cmd == "items" then items()
  else help() end
end
