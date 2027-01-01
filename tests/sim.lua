-- Several addon clients on stubbed WoW APIs with one message bus and one clock.
local REPO = "."
local FILES = { "Core.lua", "Session.lua", "Sync.lua", "Window.lua", "Tutorial.lua", "Test.lua" }
local clock, timers, clients = 1000, {}, {}
local function split(sep, s) local o, i = {}, 1; while true do local j = s:find(sep, i, true); if not j then o[#o+1] = s:sub(i) return unpack(o) end; o[#o+1] = s:sub(i, j-1); i = j + #sep end end
local function after(t, fn, every) local h = { at = clock + t, fn = fn, every = every }; function h:Cancel() h.dead = true end; h.IsCancelled = function() return h.dead end; timers[#timers+1] = h; return h end
function run(sec)
  local stop = clock + sec
  while true do
    local best
    for _, h in ipairs(timers) do if not h.dead and h.at <= stop and (not best or h.at < best.at) then best = h end end
    if not best then break end
    clock = math.max(clock, best.at)
    if best.every then best.at = clock + best.every else best.dead = true end
    best.fn(best)
    if #timers > 400 then local k = {}; for _, h in ipairs(timers) do if not h.dead then k[#k+1] = h end end; timers = k end
  end
  clock = stop
end
local parties = {}  -- list of { leader, members }
local function partyOf(n) for _, p in ipairs(parties) do for i, m in ipairs(p) do if m == n then return p, i end end end end
function setParty(...) parties[#parties+1] = { ... } end
function clearParty(n) for i, p in ipairs(parties) do if p[1] == n then table.remove(parties, i) end end end

local function any(name)
  return setmetatable({}, { __index = function(t, k) local v = any(name .. "." .. tostring(k)); rawset(t, k, v); return v end,
    __call = function() return nil end, __tostring = function() return name end })
end
local frameMT = {}
local function newFrame(env, kind, name, parent)
  local f = { _ev = {}, _s = {}, _shown = true, _parent = parent, _text = "" }
  setmetatable(f, frameMT)
  env.frames[#env.frames+1] = f
  if name then env[name] = f end
  return f
end
local M = {}
frameMT.__index = function(t, k)
  if M[k] then return M[k] end
  if type(k) == "string" and k:match("^[A-Z]") and not k:match("^Set") and not k:match("^Get") and not k:match("^Is")
    and (k == "Text" or k == "Inset" or k == "Bg" or k == "NineSlice" or k == "ScrollBar" or k == "Instructions" or k:match("^BGCorner") or k == "ResetButton") then
    local c = setmetatable({ _ev = {}, _s = {}, _shown = true, _parent = t, _text = "" }, frameMT); rawset(t, k, c); return c
  end
  if k == "text" then local c = setmetatable({ _ev = {}, _s = {}, _shown = true, _parent = t, _text = "" }, frameMT); rawset(t, k, c); return c end
  if type(k) == "string" and k:match("^[A-Z]") then return function() return nil end end
end
function M:CreateFontString() return setmetatable({ _ev = {}, _s = {}, _shown = true, _parent = self, _text = "" }, frameMT) end
M.CreateTexture = M.CreateFontString
function M:SetText(t) assert(t ~= nil or true); self._text = t or ""; if self._s.OnTextChanged then self._s.OnTextChanged(self, false) end end
function M:GetText() return self._text end
function M:GetStringWidth() return #tostring(self._text) * 6 end
function M:GetTextColor() return 1, 1, 1 end
function M:RegisterEvent(e) self._ev[e] = true end
function M:RegisterUnitEvent(e) self._ev[e] = true end
function M:UnregisterEvent(e) self._ev[e] = nil end
function M:SetScript(s, fn) self._s[s] = fn end
function M:HookScript(s, fn) local o = self._s[s]; self._s[s] = o and function(...) o(...) fn(...) end or fn end
function M:GetScript(s) return self._s[s] end
function M:Show() local w = self._shown; self._shown = true; if not w and self._s.OnShow then self._s.OnShow(self) end end
function M:Hide() local w = self._shown; self._shown = false; if w and self._s.OnHide then self._s.OnHide(self) end end
function M:SetShown(v) if v then self:Show() else self:Hide() end end
function M:IsShown() return self._shown end
function M:IsVisible() local f = self; while f do if not f._shown then return false end; f = f._parent end; return true end
function M:GetParent() return self._parent end
function M:SetEnabled(v) self._off = not v end
function M:Disable() self._off = true end
function M:Enable() self._off = false end
function M:IsEnabled() return not self._off end
function M:SetChecked(v) self._c = v end
function M:GetChecked() return self._c end
function M:HasFocus() return false end
function M:GetPoint() return "CENTER", nil, "CENTER", 0, 0 end
function M:Click() assert(self:IsEnabled(), "disabled: " .. tostring(self._text)); assert(self:IsVisible(), "hidden: " .. tostring(self._text)); self._s.OnClick(self, "LeftButton") end
function M:AddExternalErrorMessage(t) self._err = t end
function M:SetupMenu(fn) self._menu = fn; local d = any("desc"); d.CreateRadio = function() return any("r") end; d.CreateCheckbox = d.CreateRadio; d.CreateButton = d.CreateRadio; fn(self, d) end
function M:SetSelectionText(fn) fn() end
function M:Reset() self.info = nil end
function M:Init(p, info, target) self.info, self.target = info, target; assert(info.text and info.targetPoint) end

function newClient(name, class, db, member)
  local env = setmetatable({ frames = {} }, { __index = _G }); env._G = env
  local c = { name = name, env = env, log = {}, channels = { "General" } }
  local g = function(k, v) env[k] = v end
  for _, k in ipairs{ "ADD","ALL","BATTLEGROUND","CANCEL","CLASS","CLEAR_ALL","CMD_KEY_TEXT","CTRL_KEY_TEXT","DAMAGER","HEALER","TANK","INVITE","ITEM_LEVEL_ABBR","LABEL_NOTE","LEVEL","READY_CHECK","REMOVE","ROLE","WHISPER","ZONE" } do g(k, k) end
  for _, k in ipairs{ "GRAY","GREEN","HIGHLIGHT","NORMAL","ORANGE","RED","YELLOW" } do g(k .. "_FONT_COLOR", { WrapTextInColorCode = function(_, t) assert(t, "nil text") return t end, GetRGBA = function() return 1,1,1,1 end }) end
  for _, k in ipairs{ "GameFontDisable","GameFontHighlight","GameFontNormal","GameFontNormalLarge","SOUNDKIT","TextureKitConstants","Constants","C_ClassTalents","C_Traits","C_SpecializationInfo","C_MajorFactions","EventRegistry","LinkTypes","ChatFrameUtil","C_Item" } do g(k, any(k)) end
  env.Enum = any("Enum"); env.Enum.SendAddonMessageResult = { Success = 0, AddonMessageThrottle = 3, ChannelThrottle = 8, AddOnMessageLockdown = 11 }
  env.Enum.PlayerClubRequestStatus = { None = 0, Pending = 1, AutoApproved = 2, Declined = 3, Approved = 4 }
  for _, k in ipairs{ "GameTooltip_AddColoredDoubleLine","GameTooltip_AddColoredLine","GameTooltip_AddErrorLine","GameTooltip_AddInstructionLine","GameTooltip_AddNormalLine","GameTooltip_Hide","GameTooltip_SetTitle","PlaySound","SetClampedTextureRotation","PanelTemplates_SetNumTabs","PanelTemplates_SetTab","PanelTemplates_TabResize","FrameTemplate_SetButtonBarHeight","EditBox_ClearFocus","EditBox_HighlightText","ClearInspectPlayer","NotifyInspect","GetBattlefieldStatus","GetInventoryItemLink" } do g(k, function() end) end
  g("CreateFrame", function(k, n, p, tpl) return newFrame(env, k, n, p) end)
  for _, k in ipairs{ "UIParent","GameTooltip","UIErrorsFrame","DEFAULT_CHAT_FRAME","GossipFrame" } do newFrame(env, "Frame", k) end
  env.GossipFrame._shown = false
  g("UISpecialFrames", {}); g("SlashCmdList", {}); g("tinsert", table.insert); g("wipe", function(t) for k in pairs(t) do t[k] = nil end return t end)
  g("strsplit", split); g("strjoin", function(s, ...) return table.concat({ ... }, s) end); g("strtrim", function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end)
  g("tInvert", function(t) local o = {}; for k, v in pairs(t) do o[v] = k end return o end)
  g("tFilter", function(t, p) local o = {}; for _, v in ipairs(t) do if p(v) then o[#o+1] = v end end return o end)
  g("CountTable", function(t) local n = 0; for _ in pairs(t) do n = n + 1 end return n end)
  g("canaccessvalue", function() return true end); g("hooksecurefunc", function() end)
  g("print", function(t) c.log[#c.log+1] = t end)
  g("GetTime", function() return clock end); g("GetTimePreciseSec", function() return clock end); g("GetServerTime", function() return math.floor(clock) end)
  g("IsMacClient", function() return true end); g("IsMetaKeyDown", function() return false end); g("IsControlKeyDown", g)
  g("CreateAtlasMarkup", function(a) return "{" .. tostring(a) .. "}" end); g("GetMicroIconForRole", function(r) return r end)
  g("GetPlayerLink", function(n, t) return t end); g("LinkUtil", { FormatLink = function(t, x) return x end }); g("GetClubTicketLink", function() return "" end)
  g("LocalizedClassList", function() return { WARRIOR = "Warrior", PRIEST = "Priest", MAGE = "Mage", DRUID = "Druid" } end)
  g("C_ClassColor", { GetClassColor = function() return env.NORMAL_FONT_COLOR end })
  g("GetCVarBool", function() return false end); g("RunNextFrame", function(fn) after(0, fn) end)
  g("C_Timer", { After = function(t, fn) after(t, fn) end, NewTimer = function(t, fn) return after(t, fn) end, NewTicker = function(t, fn) return after(t, fn, t) end })
  g("C_AddOns", { GetAddOnMetadata = function(_, k) return k == "Version" and "1.2.1" or "Clean PvP Queue" end })
  g("C_PvP", { GetBattlegroundInfo = function(i) return { name = ({ "Warsong Gulch", "Arathi Basin" })[i] } end }); g("GetNumBattlegroundTypes", function() return 2 end)
  g("C_UnitAuras", { GetUnitAuraBySpellID = function() end }); g("GetNetStats", function() return 0, 0, 20, 20 end)
  g("GetCurrentRegionName", function() return "EU" end); g("GetRealZoneText", function() return "Orgrimmar" end); g("GetAverageItemLevel", function() return 60, 60 end)
  g("InCombatLockdown", function() return false end); g("IsInInstance", function() return false, "none" end); g("GetMaxBattlefieldID", function() return 0 end)
  g("CanInspect", function() return false end); g("LE_PARTY_CATEGORY_HOME", 1); g("LE_PARTY_CATEGORY_INSTANCE", 2)
  local function unit(u) if u == "player" then return name end; local i = tonumber(u:match("^party(%d)")); local p = partyOf(name); if not (p and i) then return nil end
    local o = {}; for _, m in ipairs(p) do if m ~= name then o[#o+1] = m end end return o[i] end
  g("UnitName", function(u) local n = unit(u); if n then return n:match("^(.-)%-(.+)$") end end)
  g("UnitClass", function(u) local cl = clients[unit(u)]; return "x", cl and cl.class or "MAGE" end); g("UnitLevel", function() return 60 end)
  g("UnitExists", function(u) return unit(u) ~= nil end); g("UnitIsAFK", function() return false end); g("UnitIsConnected", function() return true end); g("UnitIsPlayer", function() return true end)
  g("UnitIsUnit", function(a, b) return unit(a) == unit(b) end); g("UnitFactionGroup", function() return "Horde" end)
  g("UnitGUID", function(u) return u == "npc" and c.npc and ("Creature-0-1-1-1-" .. c.npc .. "-0") or nil end)
  g("UnitIsGroupLeader", function(u) local p = partyOf(name); return p ~= nil and p[1] == unit(u) end)
  g("IsInGroup", function(cat) return cat ~= 2 and partyOf(name) ~= nil end); g("IsInRaid", function() return false end)
  g("GetNumGroupMembers", function() local p = partyOf(name); return p and #p or 0 end); g("GetNumSubgroupMembers", function() local p = partyOf(name); return p and #p - 1 or 0 end)
  g("GetReadyCheckStatus", function() end)
  g("C_PartyInfo", { InviteUnit = function(n) c.invited = n end, UninviteUnit = function() end, DoReadyCheck = function() end })
  g("C_GossipInfo", { GetOptions = function() return c.npc and { { gossipOptionID = 1, name = "I would like to go to the battleground.", icon = 132052, overrideIconID = nil } } or {} end, GetText = function() return "Warsong Gulch" end, SelectOption = function() c.selected = clock end, CloseGossip = function() end })
  g("Menu", { ModifyMenu = function() end }); g("MenuUtil", any("MenuUtil"))
  g("HelpTip", { Point = { TopEdgeCenter = 2, BottomEdgeCenter = 5, RightEdgeCenter = 8 }, Alignment = { Left = 1, Right = 3 }, ButtonStyle = { GotIt = 4, Next = 5 } })
  g("LibStub", function() return { IsRegistered = function() return true end } end)
  local fns = {}; g("EventUtil", { ContinueOnPlayerLogin = function(fn) fns[#fns+1] = fn end })
  c.member = member ~= false
  g("C_Club", { GetSubscribedClubs = function() return c.member and { { clubId = "217005992" } } or {} end, GetClubPrivileges = function() return {} end, RequestTickets = function() end, GetTickets = function() end })
  g("C_ClubFinder", { IsEnabled = function() return true end, IsCommunityFinderEnabled = function() return true end, RequestPostingInformationFromClubId = function() c.asked = true end,
    GetRecruitingClubInfoFromClubID = function() return c.listing end, IsListingEnabledFromFlags = function() return true end, GetPlayerClubApplicationStatus = function() return c.status or 0 end })
  local function chan(n) for i, x in ipairs(c.channels) do if x:lower() == tostring(n):lower() then return i end end return 0 end
  c.chan = chan
  g("GetChannelName", function(n) return chan(n) end)
  g("GetChannelList", function() local o = {}; for i, x in ipairs(c.channels) do o[#o+1] = i; o[#o+1] = x; o[#o+1] = false end return unpack(o) end)
  g("JoinTemporaryChannel", function(n) after(0.3, function() if clients[name] == c and chan(n) == 0 then c.channels[#c.channels+1] = n; c.fire("CHAT_MSG_CHANNEL_NOTICE", "YOU_JOINED", nil, nil, nil, nil, nil, nil, nil, n) end end) end)
  g("LeaveChannelByName", function(n) local i = chan(n); if i > 0 then table.remove(c.channels, i) end end)
  g("C_ChatInfo", { InChatMessagingLockdown = function() return false end, RegisterAddonMessagePrefix = function() end, SendChatMessage = function() end, SwapChatChannelsByChannelIndex = function() end,
    SendAddonMessage = function(prefix, payload, kind, target)
      assert(#payload <= 255 or TOOLONG, "payload " .. #payload .. ": " .. payload:sub(1, 60))
      after(0.02, function()
        for n, o in pairs(clients) do
          local hit = kind == "WHISPER" and n == target or kind == "PARTY" and partyOf(name) and partyOf(n) == partyOf(name) or kind == "CHANNEL" and o.chan(c.channels[tonumber(target)] or "-") > 0
          if hit then o.fire("CHAT_MSG_ADDON", prefix, payload, kind, name:gsub("%-", " ", 1), nil) end
        end
      end)
      return 0
    end })
  c.class = class
  c.fire = function(e, ...) for _, f in ipairs(env.frames) do if f._ev[e] then f._s.OnEvent(f, e, ...) end end end
  local ns = {}; c.ns = ns
  clients[name] = c
  env.CleanPvPQueueDB = db
  for _, file in ipairs(FILES) do local fn = assert(loadfile(REPO .. "/" .. file)); setfenv(fn, env); fn("CleanPvPQueue", ns) end
  c.fire("ADDON_LOADED", "CleanPvPQueue")
  for _, fn in ipairs(fns) do fn() end
  return c
end
function reload(c) c.fire("PLAYER_LOGOUT"); local n = newClient(c.name, c.class, c.env.CleanPvPQueueDB, c.member); n.channels = c.channels; n.npc = c.npc; return n end
function gossip(c, npc) c.npc = npc; c.env.GossipFrame._shown = npc ~= nil; c.fire(npc and "GOSSIP_SHOW" or "GOSSIP_CLOSED") end
function check(v, msg) print((v and "ok   " or "FAIL ") .. msg); if not v then FAILED = true end end
function slots(c) local S = c.ns.session; if not S then return "none" end; local o = {}; for k = 1, S.maxParties do local p = S.parties[k]; o[k] = p and p.leader and (p.leader:match("^%a+") .. ":" .. #p.members) or "-" end return table.concat(o, " ") end
function now() return clock end
