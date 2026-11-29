-- Pattern Broker: your own auctions, by their auction number, so the cloud can tell you when they sell.
--
-- The game lists your auctions (with their numbers) at the auction house. Blizzard's hourly data lists every
-- auction by the same number, so when one of yours disappears from it before its time is up, it was bought.
-- The companion's play mode sends this list with your scan; the cloud checks it every hour and sends a phone
-- alert. Cancelling at the auction house is noted here, so it isn't reported as a sale.
--
-- ns.db.myAuctions[auctionID] = { item, qty, left, kind, posted, expires, seen, price, state, at }
--   state: nil while up, "sold" (the game says so), "cancelled", or "gone" (no longer in your list)
local ADDON, ns = ...

local AH = C_AuctionHouse
local frame = CreateFrame("Frame")
local KEEP = 3 * 86400          -- finished ones are forgotten after 3 days
local SOLD = Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold or 1

local function mine()
  ns.db.myAuctions = ns.db.myAuctions or {}
  return ns.db.myAuctions
end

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
end

frame:SetScript("OnEvent", function(_, event, a)
  if event == "AUCTION_HOUSE_SHOW" then
    C_Timer.After(1, query)
  elseif event == "OWNED_AUCTIONS_UPDATED" then
    readOwned()
  elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
    C_Timer.After(1, query)                          -- fetch it with its number
  elseif event == "AUCTION_CANCELED" then
    local m = a and mine()[a]
    if m then m.state, m.at = "cancelled", ns.now() end
  end
end)

ns.OnReady(function()
  for _, ev in ipairs({ "AUCTION_HOUSE_SHOW", "OWNED_AUCTIONS_UPDATED", "AUCTION_HOUSE_AUCTION_CREATED",
                        "AUCTION_CANCELED" }) do
    pcall(frame.RegisterEvent, frame, ev)
  end
end)
