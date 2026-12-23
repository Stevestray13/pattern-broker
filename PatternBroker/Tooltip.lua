-- Pattern Broker: price lines on item tooltips.
local ADDON, ns = ...

local GREY, WHITE = 0.7, 1
local HEAD = "|cff33ff99Pattern Broker|r"

local function perDay(v)
  if not v or v <= 0 then return "0" end
  return v >= 10 and string.format("%d", math.floor(v + 0.5)) or string.format("%.1f", v)
end

-- The flip for this item, if the latest list has one: buy at one house, sell at the other.
-- Deal row: { item, name, lowest, sell for, units, profit, confidence, why, {reasons},
--   house to sell at, units a day sold there at the price or more, their value a day }
local function flipFor(itemID)
  local data = PatternBroker_Official
  if type(data) ~= "table" or type(data.deals) ~= "table" then return nil end
  for buyAt, list in pairs(data.deals) do
    for _, d in ipairs(list) do
      if d[1] == itemID and d[10] then return buyAt, d end
    end
  end
end

local function soldText(o)
  if not o or o.soldHour == nil then return "?" end
  if o.soldHour == 0 then return "0" end
  return string.format("%d (%s)", o.soldHour, ns.Money(o.soldHourValue or 0))
end

function ns.TooltipLines(itemID)
  local lines = {}
  local kind = UnitFactionGroup("player")
  local off = ns.Official(itemID, kind)
  local bw = ns.Official(itemID, "Blackwater")
  -- the newest lowest price at your faction's house and at Blackwater, with how old it is
  for _, k in ipairs({ kind, "Blackwater" }) do
    local l = k and ns.LatestPrice(itemID, k)
    local gone = k and ns.SoldOut(itemID, k)
    local snap = gone and PatternBroker_Official.houses[k].snapshot or 0
    if gone and (not l or (l.t or 0) <= snap) then
      lines[#lines + 1] = { string.format("%s: none listed (%s)", k, ns.Ago(snap)),
        string.format("last %s (%s)  ·  usual %s", ns.Money(gone.lastLow or 0), ns.Ago(gone.lastSeen),
          ns.Money(gone.usual or 0)), core = true }
    elseif l and l.none then
      local o = ns.Official(itemID, k)
      if o then
        lines[#lines + 1] = { string.format("%s: none listed (your scan, %s)", k, ns.Ago(l.t)),
          "was " .. ns.Money(o.low), core = true }
      end
    elseif l then
      lines[#lines + 1] = { string.format("%s lowest (%s%s)", k, l.mine and "your scan, " or "", ns.Ago(l.t)),
        string.format("%s  (%d up)", ns.Money(l.low), l.units or 0), core = true }
    end
  end
  -- sales in the last hour at each house: units, and what they were listed at in total
  if off or bw then
    lines[#lines + 1] = { "Sold last hour", string.format("%s %s  ·  Blackwater %s", kind, soldText(off), soldText(bw)) }
  end
  if (off and off.soldPerDay) or (bw and bw.soldPerDay) then
    lines[#lines + 1] = { "Sold per day (estimate)", string.format("%s %s  ·  Blackwater %s", kind,
      perDay(off and off.soldPerDay), perDay(bw and bw.soldPerDay)), core = true }
  end
  -- when to list it, at each house where it reliably goes thin
  for _, k in ipairs({ kind, "Blackwater" }) do
    local short = k and select(2, ns.TimingText(itemID, k))
    if short then lines[#lines + 1] = { "Best time to list (" .. k .. ")", short } end
  end
  local buyAt, d = flipFor(itemID)
  if d then
    -- what it really sold for at each house (listed price of what sold, from the hourly data)
    local function both(field, fmt)
      local parts = {}
      for _, k in ipairs({ kind, "Blackwater" }) do
        local o = ns.Official(itemID, k)
        parts[#parts + 1] = k .. " " .. ((o and o[field]) and fmt(o) or "-")
      end
      return table.concat(parts, "  ·  ")
    end
    lines[#lines + 1] = { "Avg sale price, 24 h", both("sale24", function(o) return ns.Money(o.sale24) end) }
    lines[#lines + 1] = { "Avg sale price, 7 days", both("sale7d", function(o) return ns.Money(o.sale7d) end) }
    lines[#lines + 1] = { "Last sale seen", both("lastSale", function(o)
      return ns.Money(o.lastSale) .. " (" .. ns.Ago(o.lastSaleAt) .. ")" end) }
    local f = ns.FreshDeal(d, buyAt)
    local label = string.format("Flip: buy at %s, sell at %s", buyAt, d[10])
    if f.enough then
      lines[#lines + 1] = { label, string.format("you have enough (%d unsold)", f.own and f.own.held or 0), core = true }
    elseif f.gone then
      lines[#lines + 1] = { label, "no profit at your newer prices", core = true }
    else
      lines[#lines + 1] = { label, string.format("+%s on %d", ns.Money(f.profit), f.units), core = true }
      local w = ns.Worth(itemID, f.units, f.profit, f.perDay)
      lines[#lines + 1] = { w.ok and "  Per listing" or "  Not worth the time",
        string.format("%s on %d, %d listing%s", ns.Money(w.per), w.size, w.listings, w.listings == 1 and "" or "s"), core = true }
      lines[#lines + 1] = { string.format("  %s, list there at %s each", ns.Money(f.buy), ns.Money(f.list)),
        string.format("%s a day sell there at that price (%s)", perDay(d[11]), ns.Money(d[12] or 0)), core = true }
      local vol = ns.VolumeOf and ns.VolumeOf(tonumber(d[11]) or 0)
      if vol then lines[#lines + 1] = { "  " .. vol.label, "ranks higher in the deals list" } end
    end
  end
  for _, o in ipairs(ns.OutliersFor and ns.OutliersFor(itemID) or {}) do
    local house, what, now, usual, ratio, perDay, listAt = unpack(o)
    if what == "empty" then
      lines[#lines + 1] = { "Outlier: none at " .. house, string.format("sells ~%s a day at %s", perDay >= 10 and
        string.format("%d", math.floor(perDay + 0.5)) or string.format("%.1f", perDay), ns.Money(usual)), core = true }
    elseif what == "high" then
      lines[#lines + 1] = { "Outlier: high at " .. house, string.format("%.1fx usual %s: list ~%s", ratio, ns.Money(usual),
        ns.Money(listAt or usual)), core = true }
    else
      lines[#lines + 1] = { "Outlier: low at " .. house, string.format("%d%% of usual %s: buy chance",
        math.floor(ratio * 100 + 0.5), ns.Money(usual)), core = true }
    end
  end
  local sales = ns.SalesStats(itemID, ns.ItemName(itemID))
  if sales then
    local txt = string.format("%d sold", sales.units)
    if sales.avgUnit then txt = txt .. " at " .. ns.Money(sales.avgUnit) end
    if sales.expired > 0 then txt = txt .. string.format(", %d expired", sales.expired) end
    lines[#lines + 1] = { "Your sales", txt }
  end
  return lines
end

-- The core lines only (both houses' price and age, sales a day, the flip, outliers), the rest while Shift is
-- held: a short tooltip by default, everything when you want it
function ns.ShortTooltipLines(lines, full)
  if full then return lines, 0 end
  local out, hidden = {}, 0
  for _, l in ipairs(lines) do
    if l.core then out[#out + 1] = l else hidden = hidden + 1 end
  end
  return out, hidden
end

local function addTo(tooltip, itemID)
  if not tooltip or not itemID or not ns.db then return end
  if tooltip.pbShownFor == itemID then return end
  local all = ns.TooltipLines(itemID)
  if #all == 0 then return end
  local lines, hidden = ns.ShortTooltipLines(all, IsShiftKeyDown and IsShiftKeyDown())
  tooltip.pbShownFor = itemID
  tooltip:AddLine(" ")
  tooltip:AddLine(HEAD)
  for _, l in ipairs(lines) do
    tooltip:AddDoubleLine(l[1], l[2], GREY, GREY, GREY, WHITE, WHITE, WHITE)
  end
  if hidden > 0 then tooltip:AddLine(string.format("Hold Shift for %d more", hidden), 0.5, 0.5, 0.5) end
  tooltip:Show()
end

-- Pressing or letting go of Shift over an item: show it again, with or without the extra lines
local shiftWatch = CreateFrame("Frame")
shiftWatch:SetScript("OnEvent", function(_, _, key)
  if key ~= "LSHIFT" and key ~= "RSHIFT" then return end
  if not GameTooltip or not GameTooltip:IsShown() or not GameTooltip.GetOwner then return end
  local owner = GameTooltip:GetOwner()
  local enter = owner and owner.GetScript and owner:GetScript("OnEnter")
  if enter and GameTooltip.pbShownFor then pcall(enter, owner) end
end)

local function idFromLink(link)
  return link and tonumber(link:match("item:(%d+)"))
end

local function clearMark(tooltip) tooltip.pbShownFor = nil end

ns.OnReady(function()
  if TooltipDataProcessor and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
      local id = data and data.id
      if not id and tooltip.GetItem then id = idFromLink(select(2, tooltip:GetItem())) end
      addTo(tooltip, id)
    end)
  else
    for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
      if tt then
        tt:HookScript("OnTooltipSetItem", function(self) addTo(self, idFromLink(select(2, self:GetItem()))) end)
      end
    end
  end
  for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
    if tt then tt:HookScript("OnTooltipCleared", clearMark) end
  end
  pcall(shiftWatch.RegisterEvent, shiftWatch, "MODIFIER_STATE_CHANGED")
end)
