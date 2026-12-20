-- Stand-ins for the WoW API, enough to load the addon outside the game and run its code.
-- Any frame method or unknown global becomes a harmless object you can call and chain, so a test only has to
-- set up what it checks. Use: local wow = dofile("tests/lua/wow.lua"); local ns = wow.load(); ...
local wow = { now = 1800000000, prints = {}, popups = {}, frames = {} }

local function stub()
  local obj = {}
  return setmetatable(obj, {
    __index = function(t, k)                 -- a method to call, or a child part (frame.ScrollBar): both work
      local child = stub()
      rawset(t, k, child)
      return child
    end,
    __call = function() return stub() end,
  })
end
wow.stub = stub

function wow.install()
  time = function() return wow.now end
  date = os.date
  GetTime = function() return wow.now end
  CreateFrame = function()
    local f = stub()
    f.handlers = {}
    f.events = {}
    f.SetScript = function(self, what, fn) self.handlers[what] = fn end
    f.GetScript = function(self, what) return self.handlers[what] end
    f.RegisterEvent = function(self, ev) self.events[ev] = true end
    f.UnregisterEvent = function(self, ev) self.events[ev] = nil end
    f.IsVisible = function() return true end
    f.IsShown = function() return true end
    f.GetWidth = function() return 800 end
    f.GetHeight = function() return 480 end
    wow.frames[#wow.frames + 1] = f
    return f
  end
  UnitFactionGroup = function() return "Horde" end
  UnitGUID = function() return "Player-5001-0ABCDEF" end
  UnitName = function() return "Tester" end
  GetRealmName = function() return "" end
  GetZoneText = function() return "Orgrimmar" end
  GetSubZoneText = function() return "" end
  GetMoney = function() return 0 end
  InCombatLockdown = function() return false end
  DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) wow.prints[#wow.prints + 1] = m end }
  C_Timer = { After = function(_, fn) fn() end, NewTimer = function(_, fn) fn(); return { Cancel = function() end } end,
              NewTicker = function() return { Cancel = function() end } end }
  hooksecurefunc = function(t, k, fn)
    if type(t) == "string" then return end
    local old = t[k]
    t[k] = function(...) local r = { old(...) }; fn(...); return unpack(r) end
  end
  StaticPopupDialogs = {}
  StaticPopup_Show = function(which, a, b) wow.popups[#wow.popups + 1] = { which, a, b } end
  SlashCmdList = {}
  Enum = { AuctionStatus = { Active = 0, Sold = 1 }, TooltipDataType = { Item = 0 } }
  GameTooltip = stub()
  UIParent = stub()
  GetItemInfo = function() return nil end
  C_Item = { GetItemInfo = function() return nil end, GetItemNameByID = function() return nil end,
             RequestLoadItemDataByID = function() end, GetItemInfoInstant = function(id) return id end,
             GetItemID = function() return nil end }
  C_AuctionHouse = { ReplicateItems = function() end, GetNumReplicateItems = function() return 0 end,
                     QueryOwnedAuctions = function() end, GetNumOwnedAuctions = function() return 0 end }
  -- WoW's shorthand for standard Lua functions
  tinsert, tremove, sort, format = table.insert, table.remove, table.sort, string.format
  strmatch, strfind, strsub, strlower, strupper, gsub = string.match, string.find, string.sub, string.lower, string.upper, string.gsub
  floor, ceil, max, min, abs = math.floor, math.ceil, math.max, math.min, math.abs
  strtrim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
  strsplit = function(sep, s)
    local out = {}
    for part in (s .. sep):gmatch("(.-)" .. sep:gsub("%p", "%%%0")) do out[#out + 1] = part end
    return unpack(out)
  end
  UISpecialFrames = {}
  FauxScrollFrame_Update = function() end
  FauxScrollFrame_GetOffset = function() return 0 end
  FauxScrollFrame_OnVerticalScroll = function() end
  wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
  unpack = unpack or table.unpack
  -- the screen objects the addon hangs its windows and buttons on; any other game function is simply missing,
  -- as on an older client, which the addon checks for
  for _, name in ipairs({ "UIParent", "Minimap", "GameTooltip", "ItemRefTooltip", "ShoppingTooltip1",
                          "TooltipDataProcessor", "GameFontNormal", "ChatFrame1" }) do _G[name] = stub() end
end

-- Loads every file the .toc lists, in order, as the game does, and returns the addon's namespace
function wow.load(prices)
  wow.install()
  PatternBroker_Official = prices
  local ns = {}
  for line in io.lines("PatternBroker/PatternBroker.toc") do
    local file = line:match("^([%w_]+%.lua)%s*$")
    if file then
      local chunk = assert(loadfile("PatternBroker/" .. file))
      chunk("PatternBroker", ns)
      if file == "PatternBroker_Data.lua" and prices then PatternBroker_Official = prices end
    end
  end
  -- the game's ADDON_LOADED and PLAYER_LOGIN
  for _, f in ipairs(wow.frames) do
    local h = f.handlers.OnEvent
    if h and f.events.ADDON_LOADED then h(f, "ADDON_LOADED", "PatternBroker") end
  end
  for _, f in ipairs(wow.frames) do
    local h = f.handlers.OnEvent
    if h and f.events.PLAYER_LOGIN then h(f, "PLAYER_LOGIN") end
  end
  return ns
end

-- Sends a game event to every frame listening for it
function wow.fire(event, ...)
  for _, f in ipairs(wow.frames) do
    local h = f.handlers.OnEvent
    if h and f.events[event] then h(f, event, ...) end
  end
end

local failures, passed = 0, 0
function wow.check(name, fn)
  local ok, err = pcall(fn)
  if ok then passed = passed + 1; print("ok    " .. name)
  else failures = failures + 1; print("FAIL  " .. name .. "\n      " .. tostring(err)) end
end
function wow.finish()
  print(string.format("%d passed, %d failed", passed, failures))
  os.exit(failures == 0 and 0 or 1)
end

return wow
