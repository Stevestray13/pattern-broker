-- Pattern Broker: price lines on item tooltips.
local ADDON, ns = ...

local GREY, WHITE = 0.7, 1
local HEAD = "|cff33ff99Pattern Broker|r"

local function trendWords(avg3, avg14)
  if not avg3 or not avg14 or avg14 == 0 then return nil end
  local change = (avg3 - avg14) / avg14
  if math.abs(change) < 0.05 then return "steady" end
  return string.format("%s %d%%", change > 0 and "up" or "down", math.floor(math.abs(change) * 100 + 0.5))
end

function ns.TooltipLines(itemID)
  local lines = {}
  local kind = UnitFactionGroup("player")
  local off = ns.Official(itemID, kind)
  if off then
    lines[#lines + 1] = { string.format("Market (%s, %s)", kind, ns.Ago(off.snapshot)), ns.Money(off.market) }
    lines[#lines + 1] = { "Lowest listed", string.format("%s  (%d up)", ns.Money(off.low), off.units or 0) }
    if off.avg14 then
      local tw = trendWords(off.avg3, off.avg14)
      local label = off.days and string.format("Usual (%d day%s)", off.days, off.days == 1 and "" or "s") or "Usual"
      lines[#lines + 1] = { label, ns.Money(off.avg14) .. (tw and ("  " .. tw) or "") }
    end
    if off.soldPerDay and off.soldPerDay > 0 then
      lines[#lines + 1] = { "Sells about (estimate)", string.format("%s a day", off.soldPerDay >= 10 and
        string.format("%d", math.floor(off.soldPerDay + 0.5)) or string.format("%.1f", off.soldPerDay)) }
    end
    if off.mixed then lines[#lines + 1] = { "Random-suffix gear", "all versions together" } end
    if off.sellDay then lines[#lines + 1] = { "Best day to sell / buy", off.sellDay .. " / " .. (off.buyDay or "?") } end
  end
  local fl = ns.Floor(itemID, kind)
  if fl then
    lines[#lines + 1] = { "Floor", string.format("%d at %s%s", fl.units, ns.Money(fl.price),
      fl.inFront > 0 and string.format("  (%d cheaper)", fl.inFront) or "") }
    lines[#lines + 1] = { "Next price up", fl.nextPrice and string.format("%s (%s), %d between",
      ns.Money(fl.nextPrice), ns.Percent(fl.gap), fl.between) or "almost nothing above" }
    if fl.clearDays then
      local soon = fl.clearDays <= 1 and (not fl.gap or fl.gap >= 0.15)
      lines[#lines + 1] = { "Sales clear it in", ns.ClearsIn(fl.clearDays) .. (soon and "  - may jump soon" or "") }
    end
    if fl.ending > fl.units / 2 then lines[#lines + 1] = { "Floor stock", "mostly ends within 2 hours" } end
    if fl.flip then
      lines[#lines + 1] = { "Flip under the floor", string.format("buy %d, relist at %s: ~%s", fl.flipUnits,
        ns.Money(fl.price - 1), ns.Money(fl.flip)) }
    end
  end
  local we = ns.Weekend(itemID, kind)
  if we and we.change then
    local how = we.consistent and string.format("every weekend, %d", we.weekends)
      or string.format("%d weekend%s", we.weekends, we.weekends == 1 and "" or "s")
    lines[#lines + 1] = { "At the weekend", string.format("%s  (%s)", ns.Percent(we.change), how) }
  end
  local bw = ns.Official(itemID, "Blackwater")
  if bw and bw.market then
    lines[#lines + 1] = { "Blackwater market", ns.Money(bw.market) }
  end
  local loc = ns.LocalStats(itemID)
  if loc then
    lines[#lines + 1] = { "Your last look (" .. ns.Ago(loc.lastTime) .. ")", ns.Money(loc.lastLow) }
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

local function addTo(tooltip, itemID)
  if not tooltip or not itemID or not ns.db then return end
  if tooltip.pbShownFor == itemID then return end
  local lines = ns.TooltipLines(itemID)
  if #lines == 0 then return end
  tooltip.pbShownFor = itemID
  tooltip:AddLine(" ")
  tooltip:AddLine(HEAD)
  for _, l in ipairs(lines) do
    tooltip:AddDoubleLine(l[1], l[2], GREY, GREY, GREY, WHITE, WHITE, WHITE)
  end
  tooltip:Show()
end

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
end)
