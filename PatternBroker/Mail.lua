-- Pattern Broker: learns from auction house mail.
-- Sales tell us what really sells and for how much; expired mail tells us what didn't.
--
-- One mail must be logged once, however often the mailbox is opened. Each logged mail keeps the moment
-- it will be deleted (exp), which stays the same on every visit, and the mails in the box are paired
-- one to one with the log. So two identical sales count as two, and one mail seen twice counts once.
local ADDON, ns = ...

local frame = CreateFrame("Frame")
local DAY = 86400
local MAIL_DAYS = 30          -- a mail's age is 30 days minus daysLeft
local SAME = 300              -- two readings of one mail's deletion time may differ by this many seconds

-- Turn "Auction expired: %s" style strings into patterns that capture the item name
local function subjectPattern(fmt)
  if type(fmt) ~= "string" then return nil end
  local p = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1")
  p = p:gsub("%%s", "(.+)")
  return "^" .. p .. "$"
end

local EXPIRED = subjectPattern(AUCTION_EXPIRED_MAIL_SUBJECT)
local CANCELLED = subjectPattern(AUCTION_REMOVED_MAIL_SUBJECT)
local OTHER_KNOWN = {}        -- recognised, but logged from their invoice or not needed
for _, fmt in ipairs({ AUCTION_SOLD_MAIL_SUBJECT or false, AUCTION_WON_MAIL_SUBJECT or false,
                       AUCTION_OUTBID_MAIL_SUBJECT or false, AUCTION_INVOICE_MAIL_SUBJECT or false }) do
  OTHER_KNOWN[#OTHER_KNOWN + 1] = subjectPattern(fmt)
end

local function signature(kind, name, qty, amount)
  return table.concat({ kind, name, qty or 1, amount or 0 }, "|")
end

local function whoAmI()
  return (UnitGUID and UnitGUID("player")) or (UnitName and UnitName("player")) or "?"
end

---------------------------------------------------------------------------
-- Reading one mail
---------------------------------------------------------------------------
local function noteUnknown(subject)
  if not subject:lower():find("auction", 1, true) then return end
  for _, p in ipairs(OTHER_KNOWN) do if subject:match(p) then return end end
  local n = 0
  for _ in pairs(ns.db.unknownMail) do n = n + 1 end
  if n < 20 then ns.db.unknownMail[subject] = ns.now() end
end

-- Returned items are attached to the mail, so their ID and count can be read directly
local function attachment(i)
  if not GetInboxItem then return nil end
  local name, itemID, _, count = GetInboxItem(i, 1)
  if name then return tonumber(itemID), count end
end

-- Returns kind, name, qty, amount, extra; nil if it isn't auction mail or hasn't loaded yet
local function readMail(i, subject)
  local invoiceType, itemName, bid, deposit, cut, count, _
  if GetInboxInvoiceInfo then
    invoiceType, itemName, _, bid, _, deposit, cut, _, _, _, count = GetInboxInvoiceInfo(i)
  end
  if invoiceType == "seller" or invoiceType == "buyer" then
    if not itemName or itemName == "" or not bid then return nil end       -- try again when it has loaded
    if invoiceType == "buyer" then return "bought", itemName, count or 1, bid, nil end
    -- bid = sale price; cut = the 5% cut; the deposit is returned with the sale
    return "sold", itemName, count or 1, bid, { cut = cut or 0, deposit = deposit or 0 }
  end
  if invoiceType or not subject then return nil end
  local kind, name = "expired", EXPIRED and subject:match(EXPIRED)
  if not name then kind, name = "cancelled", CANCELLED and subject:match(CANCELLED) end
  if not name then noteUnknown(subject); return nil end
  local inSubject = tonumber(name:match("%((%d+)%)$"))
  name = name:gsub("%s*%(%d+%)$", "")
  local id, qty = attachment(i)
  -- the attachment goes when it is taken, so only the subject may decide which mail this is
  return kind, name, inSubject or 1, 0, { id = id, returned = qty }
end

---------------------------------------------------------------------------
-- Pairing mails with the log
---------------------------------------------------------------------------
local function isSameMail(e, received, exp, daysLeft, who)
  if e.who and e.who ~= who then return false end
  if e.old then                                  -- logged before 0.4, when only a time was kept
    if e.approx then return received <= e.t + 60 or daysLeft == nil or daysLeft > MAIL_DAYS end
    return math.abs(received - e.t) <= 3700
  end
  if not exp or not e.exp then return ns.now() - (e.seen or e.t) < (MAIL_DAYS + 1) * DAY end
  if math.abs(e.exp - exp) <= SAME then return true end
  if e.dl and math.abs(e.dl - daysLeft) < 0.0001 then return true end     -- a countdown that stands still
  local whole = daysLeft == math.floor(daysLeft)                          -- a countdown in whole days
  return whole and e.dl == math.floor(e.dl or 0.5) and math.abs(e.exp - exp) <= DAY + SAME or false
end

local function scanInbox()
  if not GetInboxNumItems then return end
  local now, who = ns.now(), whoAmI()
  local bySig = {}
  for _, e in ipairs(ns.db.sales) do
    local sig = signature(e.kind, e.item or "?", e.qty, e.amount)
    bySig[sig] = bySig[sig] or {}
    table.insert(bySig[sig], e)
  end

  local used, added = {}, 0
  for i = 1, GetInboxNumItems() or 0 do
    local _, _, _, subject, _, _, daysLeft = GetInboxHeaderInfo(i)
    local kind, name, qty, amount, extra = readMail(i, subject)
    if kind then
      -- exactly 30 days left means the countdown hasn't started: the sale time isn't known
      local timed = daysLeft ~= nil and daysLeft < MAIL_DAYS
      local received = timed and now - math.floor((MAIL_DAYS - daysLeft) * DAY + 0.5) or now
      local exp = daysLeft and math.floor(now + daysLeft * DAY + 0.5) or nil
      local sig = signature(kind, name, qty, amount)
      local entry
      for _, e in ipairs(bySig[sig] or {}) do
        if not used[e] and isSameMail(e, received, exp, daysLeft, who) then entry = e; break end
      end
      if entry then
        if entry.old then
          entry.old = nil
          if timed and entry.approx then entry.t, entry.approx = received, nil end
        end
        if not entry.exp then entry.exp, entry.dl = exp, daysLeft end
        entry.who = entry.who or who
      else
        local id, suffixed = ns.ItemIDForName(name)
        -- approx: the sale time isn't known, t is when the mail was first seen
        entry = { t = received, approx = not timed or nil, kind = kind, item = name, id = id,
                  suffixed = suffixed or nil, qty = qty, amount = amount, exp = exp, dl = daysLeft,
                  seen = now, who = who }
        if extra then for k, v in pairs(extra) do entry[k] = v end end
        table.insert(ns.db.sales, entry)
        bySig[sig] = bySig[sig] or {}
        table.insert(bySig[sig], entry)
        added = added + 1
        if ns.OnMailLogged then ns.OnMailLogged(entry) end      -- your trades (Trades.lua)
      end
      used[entry] = true
    end
  end
  if added > 0 then ns.Print(string.format("Logged %d auction mail(s).", added)) end
end

-- Once, for a log written before 0.4: mark which times are only "when the mailbox was opened"
-- (the old code stored that moment as the sale time) and fill in missing item IDs.
local function migrate()
  local db = ns.db
  if db.seenMail then
    for _, e in ipairs(db.sales) do
      local key = table.concat({ e.kind, e.item or "?", e.qty or 0, e.amount or 0, math.floor(e.t / 3600) }, "|")
      if db.seenMail[key] == e.t then e.approx = true end
      e.old = true
    end
    db.seenMail = nil
  end
  for _, e in ipairs(db.sales) do
    if e.dl and e.dl >= MAIL_DAYS and not e.approx then e.approx = true end   -- logged as exact by 0.4
    if not e.id then
      local id, suffixed = ns.ItemIDForName(e.item)
      e.id, e.suffixed = id, suffixed or nil
    end
  end
end

-- Totals for one item from your own mail history
function ns.SalesStats(itemID, name)
  local sold, units, gross, expired = 0, 0, 0, 0
  for _, s in ipairs(ns.db.sales) do
    local match = (itemID and s.id == itemID) or (name and s.item == name)
    if match then
      if s.kind == "sold" then
        sold = sold + 1
        units = units + (s.qty or 1)
        gross = gross + (s.amount or 0)
      elseif s.kind == "expired" then
        expired = expired + 1
      end
    end
  end
  if sold == 0 and expired == 0 then return nil end
  return {
    sold = sold, units = units, avgUnit = units > 0 and math.floor(gross / units + 0.5) or nil,
    expired = expired, sellRate = sold / (sold + expired),
  }
end

frame:SetScript("OnEvent", function() scanInbox() end)
ns.OnReady(function()
  migrate()
  frame:RegisterEvent("MAIL_INBOX_UPDATE")
end)
