-- Pattern Broker: which professions this character has and which items its recipes make.
-- The companion works out profitable crafts for every profession; the Deals list keeps the ones you
-- can make. Known recipes are read when you open a profession window.
local ADDON, ns = ...

-- Skill line IDs, the same numbers Blizzard's web API uses for professions
local IDS = {
  Tailoring = 197, Cooking = 185, Leatherworking = 165, Skinning = 393, Enchanting = 333, Mining = 186,
  Blacksmithing = 164, Engineering = 202, Fishing = 356, Alchemy = 171, Herbalism = 182, ["First Aid"] = 129,
}
ns.PROFESSION_NAMES = {}
for name, id in pairs(IDS) do ns.PROFESSION_NAMES[id] = name end

local function me()
  local guid = UnitGUID and UnitGUID("player") or "?"
  local c = ns.db.chars[guid]
  if not c then
    c = { profs = {}, known = {}, scanned = {} }
    ns.db.chars[guid] = c
  end
  c.name = UnitName and UnitName("player") or c.name
  c.known, c.scanned, c.profs = c.known or {}, c.scanned or {}, c.profs or {}
  return c
end

-- Reads the character's professions and their skill
local function readProfessions()
  local c = me()
  local found = {}
  if GetProfessions and GetProfessionInfo then
    local list = { GetProfessions() }
    for i = 1, select("#", GetProfessions()) do
      local idx = list[i]
      if idx then
        local ok, name, _, rank, _, _, _, skillLine = pcall(GetProfessionInfo, idx)
        local id = ok and (skillLine or IDS[name])
        if id then found[id] = rank or 0 end
      end
    end
  end
  if next(found) == nil and GetNumSkillLines and GetSkillLineInfo then       -- older clients
    for i = 1, GetNumSkillLines() do
      local name, isHeader, _, rank = GetSkillLineInfo(i)
      if not isHeader and IDS[name] then found[IDS[name]] = rank or 0 end
    end
  end
  if next(found) ~= nil then c.profs = found end
end

local function itemFromLink(link) return link and tonumber(link:match("item:(%d+)")) end

-- Reads the open profession window: every learned recipe and the item it makes
local function readRecipes()
  local c = me()
  local profId, got = nil, {}
  if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs then
    pcall(function()
      local info = C_TradeSkillUI.GetBaseProfessionInfo and C_TradeSkillUI.GetBaseProfessionInfo()
      profId = info and (info.professionID or info.skillLineID)
      if not profId and C_TradeSkillUI.GetTradeSkillLine then
        local _, name = C_TradeSkillUI.GetTradeSkillLine()
        profId = IDS[name]
      end
      for _, id in ipairs(C_TradeSkillUI.GetAllRecipeIDs() or {}) do
        local r = C_TradeSkillUI.GetRecipeInfo(id)
        if r and r.learned then
          local item
          if C_TradeSkillUI.GetRecipeSchematic then
            local sch = C_TradeSkillUI.GetRecipeSchematic(id, false)
            item = sch and sch.outputItemID
          end
          if not item and C_TradeSkillUI.GetRecipeItemLink then item = itemFromLink(C_TradeSkillUI.GetRecipeItemLink(id)) end
          if item then got[item] = true end
        end
      end
    end)
  end
  if next(got) == nil and GetNumTradeSkills and GetTradeSkillItemLink then      -- older clients
    pcall(function()
      local name = GetTradeSkillLine and GetTradeSkillLine()
      profId = profId or IDS[name]
      for i = 1, GetNumTradeSkills() do
        local _, kind = GetTradeSkillInfo(i)
        if kind ~= "header" then
          local item = itemFromLink(GetTradeSkillItemLink(i))
          if item then got[item] = true end
        end
      end
    end)
  end
  if next(got) ~= nil then
    for item in pairs(got) do c.known[item] = true end
    if profId then c.scanned[profId] = ns.now() end
  end
end

-- { [skill id] = rank } for this character
function ns.MyProfessions() return me().profs end

-- "known", "unknown" (you have the profession, the recipe wasn't seen in its window) or "unscanned"
function ns.RecipeState(profId, itemID)
  local c = me()
  if c.known[itemID] then return "known" end
  if c.scanned[profId] then return "unknown" end
  return "unscanned"
end

local frame = CreateFrame("Frame")
frame:SetScript("OnEvent", function(_, event)
  if event == "TRADE_SKILL_SHOW" or event == "TRADE_SKILL_LIST_UPDATE" or event == "TRADE_SKILL_UPDATE" then
    readRecipes()
  else
    readProfessions()
  end
end)
ns.OnReady(function()
  readProfessions()
  for _, ev in ipairs({ "SKILL_LINES_CHANGED", "PLAYER_ENTERING_WORLD", "TRADE_SKILL_SHOW",
                        "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_UPDATE" }) do
    pcall(frame.RegisterEvent, frame, ev)
  end
end)
