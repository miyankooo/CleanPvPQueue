local addonName, ns = ...

-- Clean PvP Queue core: names, secret-value guards, Forever spec/role/iLvl/rank detection,
-- lobby and per-session chat channels, direct priority whisper transport, the community gate,
-- slash commands, and minimap launcher. Verified on Forever 1.60.1 (UI build 71542, resources build 71139).

local PREFIX = "CleanPvPQueue"
local LOBBY_CHANNEL = "CPQ"
local CHANNEL_MAX_LEN = 31 -- CreateChannelPopupEditBoxTemplate letters="31"
local INSPECT_INTERVAL = 1.25
local INSPECT_TTL = 180
local QUEUE_DRAIN_INTERVAL = 0.06
local REQUEST_LIFE, ASK_AGAIN = 900, 60 -- seconds an officer ignores a repeated join request, and until a player may ask again

ns.PREFIX = PREFIX
ns.LOBBY_CHANNEL = LOBBY_CHANNEL
ns.title = C_AddOns.GetAddOnMetadata(addonName, "Title") or "Clean PvP Queue"
ns.VERSION = C_AddOns.GetAddOnMetadata(addonName, "Version") or "1.0.0"
ns.ICON = 2022762 -- interface/icons/achievement_rankedpvp_07.blp

-- The club ID keys the gate, the same for every member, so a look-alike community named Clean PvP never counts.
ns.COMMUNITY = "Clean PvP"
ns.CLUB_ID = "217005992"
ns.DISCORD = "discord.gg/4y4HVYP2dB"
ns.member = nil -- true or false once the clubs are read, nil before

ns.ROLES = { "TANK", "HEALER", "DAMAGER", "FC" }
ns.ROLE_NAMES = { TANK = TANK, HEALER = HEALER, DAMAGER = DAMAGER, FC = "Flag Carrier" }
ns.CLASSES = { "WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST", "SHAMAN", "MAGE", "WARLOCK", "DRUID" }
local classNames = LocalizedClassList()

-- Secret value guard (restrictions.md) ---------------------------------------------------------------------------

function ns.CanAccess(value)
  if type(value) == "nil" then return true end
  local ok, accessible = pcall(canaccessvalue, value)
  return ok and accessible == true
end

function ns.SafeString(value)
  if not ns.CanAccess(value) or type(value) ~= "string" then return nil end
  return value
end

function ns.SafeNumber(value)
  if not ns.CanAccess(value) or type(value) ~= "number" then return nil end
  return value
end

function ns.Plain(text)
  return ((text or ""):gsub("|", "||"))
end

function ns.Print(message)
  print(NORMAL_FONT_COLOR:WrapTextInColorCode("[" .. ns.title .. "]") .. ": " .. message)
end

-- Own RaidWarningFrameTemplate instance so Blizzard's shared RaidWarningFrame pool and center anchors stay untainted.
local alertFrame
function ns.Alert(text, color, displayTime)
  if not alertFrame then
    alertFrame = CreateFrame("Frame", nil, UIParent, "RaidWarningFrameTemplate")
    alertFrame:UnregisterAllEvents()
    alertFrame:SetFrameStrata("HIGH")
    alertFrame:SetPoint("TOP", UIParent, "TOP", 0, -182) -- Blizzard_RaidWarning/RaidWarning.xml:20
  end
  alertFrame:AddMessage(text, color or NORMAL_FONT_COLOR, displayTime)
end

-- Names and formatting -------------------------------------------------------------------------------------------

function ns.ClassColored(class, text)
  local color = class and classNames[class] and C_ClassColor.GetClassColor(class)
  return color and color:WrapTextInColorCode(text) or text
end

function ns.ClassName(class)
  return class and classNames[class] or class or ""
end

function ns.FullName(name, surname)
  if not ns.CanAccess(name) or not name or name == "" then return nil end
  if not ns.CanAccess(surname) then surname = nil end
  return surname and surname ~= "" and (name .. "-" .. surname) or name
end

function ns.Canonical(name)
  if not ns.CanAccess(name) or type(name) ~= "string" then return "" end
  name = strtrim(name)
  local first, surname = name:match("^([^%s%-]+)[%s%-]+([^%s%-]+)")
  return first and (first .. "-" .. surname) or name
end

function ns.Display(name)
  if not name then return "" end
  return (name:gsub("%-", " ", 1))
end

function ns.RoleIconAtlas(role)
  if role == "FC" then
    local faction = UnitFactionGroup and ns.SafeString(UnitFactionGroup("player")) or nil
    return faction == "Horde" and "nameplates-icon-flag-horde" or "nameplates-icon-flag-alliance"
  end
  if role == "TANK" or role == "HEALER" or role == "DAMAGER" then
    return GetMicroIconForRole(role)
  end
  return GetMicroIconForRole("DAMAGER")
end

function ns.RoleIconMarkup(role, size)
  size = size or 16
  return CreateAtlasMarkup(ns.RoleIconAtlas(role), size, size)
end

local CHECK_PVP_REGIONS = { US = "us", EU = "eu", KR = "kr", TW = "tw" }

local function PercentEncode(part)
  return (part:gsub("[^%w]", function(char) return ("%%%02X"):format(char:byte()) end))
end

function ns.CheckPvPLink(name)
  local first, surname = (name or ""):match("^([^%-]+)%-(.+)$")
  local region = CHECK_PVP_REGIONS[GetCurrentRegionName()]
  if not (first and region) then return nil end
  return ("https://forever.check-pvp.fr/%s/%s/%s"):format(region, PercentEncode(surname), PercentEncode(first))
end

-- Session IDs and channel naming ---------------------------------------------------------------------------------

local WORDS_ADJ = {
  "wild", "swift", "iron", "bold", "grim", "keen", "frost", "storm", "dusk", "bright",
  "fierce", "silent", "stone", "amber", "scarlet", "silver", "crimson", "ashen", "golden", "shadow",
  "brisk", "sharp", "fleet", "stout", "red", "blue", "dark", "proud", "lunar", "solar",
}
local WORDS_NOUN = {
  "rabbit", "wolf", "falcon", "badger", "raven", "tiger", "boar", "lynx", "otter", "viper",
  "eagle", "fox", "stag", "bear", "hawk", "hound", "owl", "crane", "shark", "ram",
  "mantis", "panther", "cobra", "bison", "condor", "drake", "griffin", "wyvern", "jackal", "marten",
}
local WORDS_VERB = {
  "howling", "prowling", "charging", "leaping", "gliding", "roaring", "hunting", "dashing", "striking", "soaring",
  "stalking", "racing", "raiding", "guarding", "pushing", "rushing", "diving", "sprinting", "blazing", "surging",
}

function ns.GenerateSessionId()
  local a = WORDS_ADJ[math.random(#WORDS_ADJ)]
  local b = WORDS_NOUN[math.random(#WORDS_NOUN)]
  local c = WORDS_VERB[math.random(#WORDS_VERB)]
  return ("CPQ-%s-%s-%s"):format(a, b, c)
end

-- Turns any typed input ("wild-rabbit-howling" or "CPQ-wild-rabbit-howling" or "wild rabbit") into "CPQ-wild-rabbit-howling".
function ns.NormalizeSessionId(raw)
  if type(raw) ~= "string" then return nil end
  local cleaned = strtrim(raw):lower():gsub("[%s_]+", "-"):gsub("[^a-z0-9%-]", ""):gsub("%-+", "-"):gsub("^%-", ""):gsub("%-$", "")
  if cleaned == "" then return nil end
  cleaned = cleaned:gsub("^cpq%-?", "")
  if cleaned == "" then return nil end
  -- Keep the derived channel name within WoW's 31-character channel limit ("CPQ" + up to 28 alphanumeric chars).
  local out, alpha = {}, 0
  for i = 1, #cleaned do
    local ch = cleaned:sub(i, i)
    if ch == "-" then
      if #out > 0 and out[#out] ~= "-" then out[#out + 1] = ch end
    elseif alpha < (CHANNEL_MAX_LEN - 3) then
      out[#out + 1] = ch
      alpha = alpha + 1
    end
  end
  local slug = table.concat(out):gsub("%-$", "")
  if slug == "" then return nil end
  return "CPQ-" .. slug
end

-- WoW custom chat channel names reject hyphens and spaces, max 31 characters.
function ns.SessionChannelName(sessionId)
  local norm = ns.NormalizeSessionId(sessionId)
  if not norm then return nil end
  local slug = norm:sub(5):gsub("[^a-z0-9]", "")
  if slug == "" then return nil end
  return ("CPQ" .. slug):sub(1, CHANNEL_MAX_LEN)
end

-- Spec, Role, iLvl, and PvP Rank on Forever 1.60.1 (build 71346) -------------------------------------------------

local SHORT_SPECS = {
  ["Arms"] = "Arms", ["Fury"] = "Fury", ["Protection"] = "Prot",
  ["Holy"] = "Holy", ["Retribution"] = "Ret",
  ["Beast Mastery"] = "BM", ["Marksmanship"] = "MM", ["Survival"] = "Surv",
  ["Assassination"] = "Assa", ["Combat"] = "Combat", ["Subtlety"] = "Sub",
  ["Discipline"] = "Disc", ["Shadow"] = "Shadow",
  ["Elemental"] = "Ele", ["Enhancement"] = "Enh", ["Restoration"] = "Resto",
  ["Arcane"] = "Arcane", ["Fire"] = "Fire", ["Frost"] = "Frost",
  ["Affliction"] = "Affli", ["Demonology"] = "Demo", ["Destruction"] = "Destro",
  ["Balance"] = "Boomie", ["Feral Combat"] = "Feral", ["Feral"] = "Feral",
}

function ns.ShortSpec(spec)
  if not spec or spec == "" then return "" end
  return SHORT_SPECS[spec] or spec:sub(1, 6)
end

function ns.InferRole(class, spec)
  if not spec or spec == "" then
    if class == "PRIEST" then return "HEALER" end
    return "DAMAGER"
  end
  local s = spec:lower()
  if s:find("holy", 1, true) or s:find("disc", 1, true) or s:find("restor", 1, true) then
    return "HEALER"
  end
  if s:find("prot", 1, true) then
    return "TANK"
  end
  return "DAMAGER"
end

function ns.DetectSpecFromConfig(configID)
  if not (configID and C_Traits and C_Traits.GetConfigInfo) then return nil end
  local ok, info = pcall(C_Traits.GetConfigInfo, configID)
  if not (ok and info and info.treeIDs and info.treeIDs[1]) then return nil end
  local treeID = info.treeIDs[1]
  local okDisp, displayInfos = pcall(C_Traits.GetGroupDisplayInfoByTreeID, treeID)
  if not (okDisp and displayInfos and #displayInfos > 0) then return nil end
  local groupIDs = {}
  for i, d in ipairs(displayInfos) do groupIDs[i] = d.groupID end
  local okCur, currencyInfos = pcall(C_Traits.GetGroupCurrencyInfo, configID, groupIDs)
  if not (okCur and currencyInfos) then return nil end
  local spentByGroup = {}
  for _, ci in ipairs(currencyInfos) do
    local spent = ci.currencyInfos and ci.currencyInfos[1] and ci.currencyInfos[1].spent or 0
    spentByGroup[ci.traitNodeGroupID] = spent
  end
  local bestName, bestSpent = nil, 0
  for _, d in ipairs(displayInfos) do
    local spent = spentByGroup[d.groupID] or 0
    if spent > bestSpent then
      bestSpent = spent
      bestName = d.displayName
    end
  end
  return bestName
end

function ns.GetMySpec()
  local configID
  if C_SpecializationInfo and C_SpecializationInfo.GetActiveSpecGroup and C_SpecializationInfo.GetCombatConfigIDForSpecGroup then
    local grp = C_SpecializationInfo.GetActiveSpecGroup()
    if grp then configID = C_SpecializationInfo.GetCombatConfigIDForSpecGroup(grp) end
  end
  if not configID and C_ClassTalents and C_ClassTalents.GetActiveConfigID then
    configID = C_ClassTalents.GetActiveConfigID()
  end
  local spec = ns.DetectSpecFromConfig(configID)
  return spec or ""
end

function ns.GetMyRole()
  local spec = ns.GetMySpec()
  local key = (ns.class or "") .. ":" .. spec
  local override = ns.db and ns.db.roleOverride and ns.db.roleOverride[key]
  if override == "TANK" or override == "HEALER" or override == "DAMAGER" or override == "FC" then
    return override
  end
  return ns.InferRole(ns.class, spec)
end

function ns.SetMyRole(role)
  if role ~= "TANK" and role ~= "HEALER" and role ~= "DAMAGER" and role ~= "FC" then return end
  local spec = ns.GetMySpec()
  local key = (ns.class or "") .. ":" .. spec
  ns.db.roleOverride[key] = role
  if ns.OnSelfProfileChanged then ns.OnSelfProfileChanged() end
  ns.Refresh()
end

function ns.GetMyZone()
  local zone = GetRealZoneText and ns.SafeString(GetRealZoneText()) or nil
  if not zone or zone == "" then
    zone = GetZoneText and ns.SafeString(GetZoneText()) or ""
  end
  return zone or ""
end

function ns.GetMyItemLevel()
  local _, equipped = GetAverageItemLevel()
  return math.floor(ns.SafeNumber(equipped) or 0)
end

function ns.GetMyPvPRank()
  if C_MajorFactions and C_MajorFactions.GetMajorFactionProgressionInfo then
    local ok, info = pcall(C_MajorFactions.GetMajorFactionProgressionInfo, 2800)
    if ok and info and ns.CanAccess(info.renownLevel) and info.renownLevel and info.renownLevel > 0 then
      return math.min(14, math.max(0, info.renownLevel))
    end
  end
  if UnitPVPRank then
    local raw = ns.SafeNumber(UnitPVPRank("player"))
    if raw and raw > 4 then return math.min(14, raw - 4) end
  end
  return 0
end

-- Inspect cache for teammates without the addon ------------------------------------------------------------------

ns.inspectCache = {} -- Canonical name -> { spec, role, ilvl, at }
local inspectQueue = {} -- array of unit tokens
local inspectPending -- { unit, guid, name, class, started }
local inspectTimer

local INSPECT_SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18 }

local function ComputeUnitItemLevel(unit)
  local total, count, missing = 0, 0, 0
  for _, slot in ipairs(INSPECT_SLOTS) do
    local link = GetInventoryItemLink(unit, slot)
    if link and ns.CanAccess(link) then
      local ilvl = C_Item and C_Item.GetDetailedItemLevelInfo and C_Item.GetDetailedItemLevelInfo(link)
      if type(ilvl) == "number" and ilvl > 0 then
        total, count = total + ilvl, count + 1
      end
    else
      missing = missing + 1
    end
  end
  if count >= 12 and missing <= 5 then
    return math.floor(total / count + 0.5)
  end
  return 0
end

local function ProcessInspectQueue()
  if InCombatLockdown() or inspectPending then return end
  if InspectFrame and InspectFrame:IsShown() then return end
  while #inspectQueue > 0 do
    local unit = table.remove(inspectQueue, 1)
    if UnitExists(unit) and UnitIsConnected(unit) and not UnitIsUnit(unit, "player") then
      local name = ns.FullName(UnitName(unit))
      local guid = ns.SafeString(UnitGUID(unit))
      local cached = name and ns.inspectCache[name]
      if name and guid and (not cached or GetTime() - cached.at > INSPECT_TTL) and CanInspect(unit, false) then
        local class = select(2, UnitClass(unit))
        inspectPending = {
          unit = unit, guid = guid, name = name,
          class = ns.CanAccess(class) and class or nil,
          started = GetTime(),
        }
        NotifyInspect(unit)
        C_Timer.After(2.5, function()
          if inspectPending and inspectPending.guid == guid then
            inspectPending = nil
            ClearInspectPlayer()
          end
        end)
        return
      end
    end
  end
end

function ns.QueuePartyInspects()
  if InCombatLockdown() or not IsInGroup(LE_PARTY_CATEGORY_HOME) or IsInRaid(LE_PARTY_CATEGORY_HOME) then return end
  wipe(inspectQueue)
  for i = 1, GetNumSubgroupMembers(LE_PARTY_CATEGORY_HOME) do
    inspectQueue[#inspectQueue + 1] = "party" .. i
  end
  if not inspectTimer then
    inspectTimer = C_Timer.NewTicker(INSPECT_INTERVAL, ProcessInspectQueue)
  end
end

local function OnInspectReady(guid)
  if not inspectPending or not ns.CanAccess(guid) or guid ~= inspectPending.guid then return end
  local pending = inspectPending
  inspectPending = nil
  local configID = Constants and Constants.TraitConsts and Constants.TraitConsts.INSPECT_TRAIT_CONFIG_ID or -1
  local spec = ns.DetectSpecFromConfig(configID) or ""
  local ilvl = UnitExists(pending.unit) and ComputeUnitItemLevel(pending.unit) or 0
  local prev = ns.inspectCache[pending.name]
  ns.inspectCache[pending.name] = {
    spec = spec ~= "" and spec or (prev and prev.spec or ""),
    role = ns.InferRole(pending.class, spec ~= "" and spec or (prev and prev.spec or "")),
    ilvl = ilvl > 0 and ilvl or (prev and prev.ilvl or 0),
    at = GetTime(),
  }
  ClearInspectPlayer()
  if ns.OnInspectUpdated then ns.OnInspectUpdated(pending.name) end
end

-- Channels (Lobby + Per-Session Chat Channel) --------------------------------------------------------------------

ns.lobbyReady = false
ns.sessionChannel = nil -- e.g. "CPQwildrabbithowling"
ns.sessionChannelFull = false
local pendingLeaveChannels = {}

local function ChannelNumber(name)
  if not name or name == "" then return 0 end
  local id = GetChannelName(name)
  return (type(id) == "number" and id > 0) and id or 0
end

function ns.CountJoinedChannels()
  local list = { GetChannelList() }
  -- GetChannelList returns triples: id, name, disabled
  return math.floor(#list / 3)
end

function ns.GetSessionChannelNumber()
  return ChannelNumber(ns.sessionChannel)
end

function ns.GetChannelNumberForSession(sessionId)
  return ChannelNumber(ns.SessionChannelName(sessionId))
end

local function ChatFrameHasChannel(frame, chanName)
  if not (frame and frame.channelList) then return false end
  local upper = chanName:upper()
  for _, existing in pairs(frame.channelList) do
    if type(existing) == "string" and existing:upper() == upper then return true end
  end
  return false
end

local function EnsureVisibleInDefaultChat(chanName)
  if not (chanName and DEFAULT_CHAT_FRAME) then return end
  if not ChatFrameHasChannel(DEFAULT_CHAT_FRAME, chanName) then
    if DEFAULT_CHAT_FRAME.AddChannel then
      DEFAULT_CHAT_FRAME:AddChannel(chanName)
    elseif AddChatWindowChannel then
      AddChatWindowChannel(DEFAULT_CHAT_FRAME:GetID(), chanName)
    end
  end
end

local function IsAddonChannelName(name)
  if type(name) ~= "string" then return false end
  local lower = name:lower()
  if lower == LOBBY_CHANNEL:lower() then return true end
  if ns.sessionChannel and lower == ns.sessionChannel:lower() then return true end
  return false
end

-- Ensures addon channels (CPQ and CPQ<slug>) always sit AFTER the player's own channels, never in /1.
local function EnsureChannelAtEnd(chanName)
  if not (chanName and C_ChatInfo and C_ChatInfo.SwapChatChannelsByChannelIndex) then return end
  if C_ChatInfo.InChatMessagingLockdown() then return end
  local myIdx = ChannelNumber(chanName)
  if myIdx <= 0 then return end

  local list = { GetChannelList() }
  local occupied = {}
  local maxOther = 0
  for i = 1, #list, 3 do
    local id, name = list[i], list[i + 1]
    if type(id) == "number" and id > 0 then
      occupied[id] = name
      if not IsAddonChannelName(name) and id > maxOther then
        maxOther = id
      end
    end
  end

  if maxOther == 0 or myIdx > maxOther then return end

  -- Prefer moving directly into the first free slot AFTER maxOther (e.g. slot 9 when 1..8 are used)
  -- so none of the player's existing channel numbers shift.
  local targetSlot
  for s = maxOther + 1, 10 do
    if not occupied[s] then
      targetSlot = s
      break
    end
  end

  if targetSlot then
    C_ChatInfo.SwapChatChannelsByChannelIndex(myIdx, targetSlot)
  else
    -- All slots up to 10 are occupied: bubble addon channel cleanly to the end.
    for s = myIdx, maxOther - 1 do
      C_ChatInfo.SwapChatChannelsByChannelIndex(s, s + 1)
    end
  end
end

local function SendAsk()
  ns.SendLobby("Y", "Y", ns.class, UnitLevel("player"))
end

-- Members ask for running sessions, a player outside the community repeats the join request.
local function LobbyReady()
  if ns.member then
    if ns.OnLobbyReady then ns.OnLobbyReady() end
  elseif ns.db.asked then
    SendAsk()
  end
end

function ns.JoinLobbyChannel()
  if C_ChatInfo.InChatMessagingLockdown() then return end
  if ChannelNumber(LOBBY_CHANNEL) > 0 then
    EnsureChannelAtEnd(LOBBY_CHANNEL)
    ns.lobbyReady = true
    LobbyReady()
    return
  end
  JoinTemporaryChannel(LOBBY_CHANNEL)
end

-- Joins the session's dedicated chat channel and shows it in the default chat frame so all 2 or 3 groups can talk.
function ns.JoinSessionChannel(sessionId)
  local chanName = ns.SessionChannelName(sessionId)
  if not chanName then return nil end
  if ns.sessionChannel and ns.sessionChannel ~= chanName then
    ns.LeaveSessionChannel()
  end
  ns.sessionChannel = chanName
  ns.sessionChannelFull = false
  if C_ChatInfo.InChatMessagingLockdown() then return chanName end
  if ChannelNumber(chanName) > 0 then
    EnsureChannelAtEnd(chanName)
    EnsureVisibleInDefaultChat(chanName)
    if ns.OnSessionChannelReady then ns.OnSessionChannelReady(chanName) end
  else
    JoinTemporaryChannel(chanName, nil, DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME:GetID() or 1, 1)
    C_Timer.After(1.5, function()
      if ns.sessionChannel ~= chanName then return end
      if ChannelNumber(chanName) > 0 then
        ns.sessionChannelFull = false
        EnsureChannelAtEnd(chanName)
        EnsureVisibleInDefaultChat(chanName)
        if ns.OnSessionChannelReady then ns.OnSessionChannelReady(chanName) end
      elseif ns.CountJoinedChannels() >= 10 then
        ns.sessionChannelFull = true
        ns.Print(("Could not join session chat %s because you already have 10 chat channels. Leave one with /leave <channel>, then click Rejoin Chat."):format(chanName))
      end
      ns.Refresh()
    end)
  end
  return chanName
end

local function LeaveNamedChannel(chanName)
  if not chanName or chanName == "" then return end
  if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.RemoveChannel then
    DEFAULT_CHAT_FRAME:RemoveChannel(chanName)
  elseif RemoveChatWindowChannel and DEFAULT_CHAT_FRAME then
    RemoveChatWindowChannel(DEFAULT_CHAT_FRAME:GetID(), chanName)
  end
  if C_ChatInfo.InChatMessagingLockdown() then
    pendingLeaveChannels[chanName] = true
    return
  end
  pendingLeaveChannels[chanName] = nil
  if ChannelNumber(chanName) > 0 then
    LeaveChannelByName(chanName)
  end
end

local function FlushPendingChannelLeaves()
  if C_ChatInfo.InChatMessagingLockdown() then return end
  for chanName in pairs(pendingLeaveChannels) do
    if not (ns.sessionChannel and ns.sessionChannel:lower() == chanName:lower()) then
      LeaveNamedChannel(chanName)
    else
      pendingLeaveChannels[chanName] = nil
    end
  end
end

function ns.LeaveStaleSessionChannels()
  if C_ChatInfo.InChatMessagingLockdown() then return end
  local list = { GetChannelList() }
  local activeLower = ns.sessionChannel and ns.sessionChannel:lower() or nil
  for i = 1, #list, 3 do
    local name = list[i + 1]
    if type(name) == "string" and #name > #LOBBY_CHANNEL and name:sub(1, #LOBBY_CHANNEL):lower() == LOBBY_CHANNEL:lower() then
      if not activeLower or name:lower() ~= activeLower then
        LeaveNamedChannel(name)
      end
    end
  end
end

function ns.LeaveSessionChannel()
  local chanName = ns.sessionChannel
  ns.sessionChannel = nil
  ns.sessionChannelFull = false
  if not chanName then return end
  LeaveNamedChannel(chanName)
end

function ns.OpenOrJoinSessionChannel(sessionId)
  local targetId = sessionId or (ns.session and ns.session.id)
  local chanName = ns.SessionChannelName(targetId)
  if not chanName then return false end
  local num = ChannelNumber(chanName)
  if num > 0 then
    EnsureVisibleInDefaultChat(chanName)
    if ChatFrameUtil and ChatFrameUtil.OpenChat and ChatFrameUtil.GetSlashCommandForChannelOpenChat then
      ChatFrameUtil.OpenChat(ChatFrameUtil.GetSlashCommandForChannelOpenChat(num) .. " ")
    end
    return true
  end
  if C_ChatInfo.InChatMessagingLockdown() then
    UIErrorsFrame:AddExternalErrorMessage("Chat is restricted here. Join the channel after leaving combat or the battleground.")
    return false
  end
  if not ns.session or ns.session.id == targetId then
    ns.JoinSessionChannel(targetId)
  else
    JoinTemporaryChannel(chanName, nil, DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME:GetID() or 1, 1)
  end
  ns.Refresh()
  return true
end

-- Transport: Urgent Direct Whispers + Deduped Non-Urgent Queue ---------------------------------------------------

local function Encode(...)
  local n = select("#", ...)
  local parts = {}
  for i = 1, n do
    local v = select(i, ...)
    parts[i] = v == nil and "" or tostring(v)
  end
  return table.concat(parts, "\t")
end

local outQueue = {}
local drainTicker
local QUEUE_TTL = 30

local function TrySend(chatType, target, payload)
  if C_ChatInfo.InChatMessagingLockdown() then return "retry" end
  local res
  if chatType == "CHANNEL" then
    local num = ChannelNumber(target)
    if num <= 0 then return "retry" end
    res = C_ChatInfo.SendAddonMessage(PREFIX, payload, "CHANNEL", tostring(num))
  else
    res = C_ChatInfo.SendAddonMessage(PREFIX, payload, chatType, target)
  end
  if res == Enum.SendAddonMessageResult.Success then return "ok" end
  if res == Enum.SendAddonMessageResult.AddonMessageThrottle
    or res == Enum.SendAddonMessageResult.ChannelThrottle
    or res == Enum.SendAddonMessageResult.AddOnMessageLockdown then
    return "retry"
  end
  return "drop"
end

local function DrainOutQueue()
  local now = GetTime()
  for i = #outQueue, 1, -1 do
    if now - (outQueue[i].at or now) > QUEUE_TTL then
      table.remove(outQueue, i)
    end
  end
  if #outQueue == 0 then
    if drainTicker then drainTicker:Cancel(); drainTicker = nil end
    return
  end
  if C_ChatInfo.InChatMessagingLockdown() then return end
  -- Per-route throttle isolation: a throttled channel never stalls free whispers in the same tick.
  local blocked = {}
  local sent = 0
  local i = 1
  while i <= #outQueue and sent < 4 do
    local item = outQueue[i]
    local route = item.chatType == "CHANNEL" and ("C:" .. item.target) or ("W:" .. (item.target or ""))
    if blocked[route] then
      i = i + 1
    else
      local status = TrySend(item.chatType, item.target, item.payload)
      if status == "ok" then
        table.remove(outQueue, i)
        sent = sent + 1
      elseif status == "drop" then
        table.remove(outQueue, i)
      else
        item.tries = item.tries + 1
        if item.tries >= 10 then
          table.remove(outQueue, i)
        else
          blocked[route] = true
          i = i + 1
        end
      end
    end
  end
end

local function EnqueueSend(chatType, target, payload, dedupKey)
  local now = GetTime()
  if dedupKey then
    for i = #outQueue, 1, -1 do
      if outQueue[i].dedupKey == dedupKey then
        outQueue[i].payload = payload
        outQueue[i].at = now
        return
      end
    end
  end
  outQueue[#outQueue + 1] = { chatType = chatType, target = target, payload = payload, dedupKey = dedupKey, tries = 0, at = now }
  if not drainTicker then
    drainTicker = C_Timer.NewTicker(QUEUE_DRAIN_INTERVAL, DrainOutQueue)
  end
end

-- Urgent direct whisper: bypasses queue immediately for PING, PONG, GO, ABORT, BM, Q, POP, V.
function ns.WhisperUrgent(target, ...)
  if not target or target == "" or target == ns.me then return end
  local payload = Encode(...)
  if TrySend("WHISPER", target, payload) == "retry" then
    EnqueueSend("WHISPER", target, payload)
  end
end

function ns.Whisper(target, ...)
  if not target or target == "" or target == ns.me or C_ChatInfo.InChatMessagingLockdown() then return end
  EnqueueSend("WHISPER", target, Encode(...), nil)
end

function ns.WhisperLatest(dedupTag, target, ...)
  if not target or target == "" or target == ns.me or C_ChatInfo.InChatMessagingLockdown() then return end
  EnqueueSend("WHISPER", target, Encode(...), "W:" .. target .. ":" .. dedupTag)
end

function ns.SendLobby(dedupTag, ...)
  if C_ChatInfo.InChatMessagingLockdown() then return end
  if ChannelNumber(LOBBY_CHANNEL) <= 0 then return end
  local payload = Encode(...)
  local key = dedupTag and ("L:" .. dedupTag) or nil
  EnqueueSend("CHANNEL", LOBBY_CHANNEL, payload, key)
end

function ns.SendSession(dedupTag, ...)
  if C_ChatInfo.InChatMessagingLockdown() then return end
  if not ns.sessionChannel or ChannelNumber(ns.sessionChannel) <= 0 then return end
  local payload = Encode(...)
  local key = dedupTag and ("S:" .. dedupTag) or nil
  EnqueueSend("CHANNEL", ns.sessionChannel, payload, key)
end

-- Direct home PARTY/RAID addon relay so teammates receive session sync, countdowns and verdicts even without the chat channel.
function ns.SendOwnPartyAddon(...)
  if C_ChatInfo.InChatMessagingLockdown() or not IsInGroup(LE_PARTY_CATEGORY_HOME) then return end
  local chatType = IsInRaid(LE_PARTY_CATEGORY_HOME) and "RAID" or "PARTY"
  C_ChatInfo.SendAddonMessage(PREFIX, Encode(...), chatType)
end

function ns.SendPartyChat(text)
  if C_ChatInfo.InChatMessagingLockdown() then return end
  if IsInGroup(LE_PARTY_CATEGORY_HOME) then
    C_ChatInfo.SendChatMessage(text, IsInRaid(LE_PARTY_CATEGORY_HOME) and "RAID" or "PARTY")
  end
end

function ns.SendSessionChat(text)
  text = strtrim(text or "")
  if text == "" or C_ChatInfo.InChatMessagingLockdown() then return false end
  local num = ns.GetSessionChannelNumber()
  if num <= 0 then return false end
  C_ChatInfo.SendChatMessage(text, "CHANNEL", nil, tostring(num))
  return true
end

-- Version check --------------------------------------------------------------------------------------------------

local newestVersion = ns.VERSION
function ns.CheckVersion(version)
  if not version or version == "" then return end
  local mine = { strsplit(".", newestVersion) }
  local theirs = { strsplit(".", version) }
  for i = 1, 3 do
    local have, seen = tonumber(mine[i]) or 0, tonumber(theirs[i]) or 0
    if seen ~= have then
      if seen > have then
        newestVersion = version
        ns.Print(("Version %s is available. Update so your queue stays in sync."):format(version))
      end
      return
    end
  end
end

-- Refresh hook ---------------------------------------------------------------------------------------------------

function ns.Refresh()
  if ns.window and ns.window:IsShown() and ns.UpdateWindow then
    ns.UpdateWindow()
  end
end

-- Community gate (C_Club checked on build 71427) ------------------------------------------------------------------

local clubId -- the community's club ID while the player is a member
local channelsDue, featuresStarted, warned = false, false, false
local requests = {} -- name -> GetTime() an officer last heard their join request

-- The community's club ID, false when the player isn't in it, or nil while the clubs can't be read: before they
-- load (RequiresClubsInitialized) or in a chat lockdown (SecretInChatMessagingLockdown).
local function FindCommunity()
  if C_ChatInfo.InChatMessagingLockdown() then return nil end
  local clubs = C_Club.GetSubscribedClubs()
  if not clubs or not ns.CanAccess(clubs) then return nil end
  for _, club in ipairs(clubs) do
    if tostring(club.clubId) == ns.CLUB_ID then return club.clubId end
  end
  return false
end

-- Whether this member may hand out the community's invite link, as its owner, leaders and moderators can.
local function CanInvite()
  local privileges = clubId and C_Club.GetClubPrivileges(clubId)
  return privileges and privileges.canGetTicket == true
end

-- Asks the community's officers for an invite on the lobby channel. It repeats at every login until the player is in.
function ns.AskToJoin()
  ns.db.asked, ns.askedAt = true, GetTime()
  ns.JoinLobbyChannel()
  C_Timer.After(ASK_AGAIN, ns.Refresh)
  ns.Refresh()
end

function ns.CanAskAgain()
  return GetTime() - (ns.askedAt or -ASK_AGAIN) >= ASK_AGAIN
end

-- Tells an officer once per REQUEST_LIFE, with a Send Invite link, since addon code can't send a community invite.
local function OnJoinRequest(sender, class, level)
  if not ns.member or not CanInvite() then return end
  if requests[sender] and GetTime() - requests[sender] < REQUEST_LIFE then return end
  requests[sender] = GetTime()
  C_Club.RequestTickets(clubId)
  local who = GetPlayerLink(sender, "[" .. ns.ClassColored(class, ns.Display(sender)) .. "]")
  local invite = NORMAL_FONT_COLOR:WrapTextInColorCode(LinkUtil.FormatLink(LinkTypes.AddOn, "[Send Invite]", addonName, "invite", sender))
  ns.Print(("%s, level %d, asks to join the %s community. %s"):format(who, tonumber(level) or 0, ns.COMMUNITY, invite))
  PlaySound(SOUNDKIT.UI_GROUP_FINDER_RECEIVE_APPLICATION)
end

-- Whispers the community's first invite link, as its Link to Chat builds it (CommunitiesTicketManagerDialog.lua:514-523).
function ns.SendInvite(name)
  if C_ChatInfo.InChatMessagingLockdown() then
    return UIErrorsFrame:AddExternalErrorMessage("Chat is restricted here. Send the invite later.")
  end
  local tickets = clubId and C_Club.GetTickets(clubId)
  local ticket = tickets and ns.CanAccess(tickets) and tickets[1] or nil
  if not ticket then
    return UIErrorsFrame:AddExternalErrorMessage("Create an invite link in the community's Invite Members window first.")
  end
  C_ChatInfo.SendChatMessage(("Your invite to %s: %s"):format(ns.COMMUNITY,
    GetClubTicketLink(ticket.ticketId, ns.COMMUNITY, Enum.ClubType.Character)), "WHISPER", nil, name)
end

EventRegistry:RegisterCallback("SetItemRef", function(_, link)
  local linkType, addon, action, name = strsplit(":", link)
  if linkType == "addon" and addon == addonName and action == "invite" and name then ns.SendInvite(name) end
end)

-- Reads membership once the clubs load, and again when the player joins a community, so joining from the invite
-- starts the addon without a /reload. Nothing joins a channel or restores a session before the player is a member.
local function StartCommunity()
  local found = FindCommunity()
  if found == nil then return end
  if found == false then
    if ns.member and not ns.testMode then
      ns.member, clubId, featuresStarted = false, nil, false
      if ns.StopLfg and ns.lfgSelf then ns.StopLfg(true) end
      if ns.LeaveSession and ns.session then ns.LeaveSession(true) end
      if ns.directory then wipe(ns.directory) end
      if ns.lfg then wipe(ns.lfg) end
      LeaveNamedChannel(LOBBY_CHANNEL)
      ns.lobbyReady = false
      ns.Print(("You are no longer in the %s community. Access has been disabled."):format(ns.COMMUNITY))
      ns.Refresh()
    elseif ns.member == nil then
      ns.member, clubId = false, nil
      if not warned then
        warned = true
        ns.Print(("You are not in the %s community yet. Type /cpq and press Ask to Join, or find us on Discord: %s.")
          :format(ns.COMMUNITY, ns.DISCORD))
      end
      ns.Refresh()
    end
  elseif not ns.member then
    ns.member, clubId = true, found
    ns.db.asked = nil
    if CanInvite() then C_Club.RequestTickets(clubId) end
    ns.Refresh()
  end
  if not channelsDue then return end
  if ns.member then
    if featuresStarted then return end
    featuresStarted = true
    ns.JoinLobbyChannel()
    if ns.RestoreSavedSession then ns.RestoreSavedSession() end
    ns.LeaveStaleSessionChannels()
  elseif ns.db.asked then
    ns.JoinLobbyChannel()
  end
end

-- Events ---------------------------------------------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:SetScript("OnEvent", function(self, event, ...)
  if event == "CHAT_MSG_ADDON" then
    local prefix, text, distribution, sender = ...
    if C_ChatInfo.InChatMessagingLockdown() or prefix ~= PREFIX then return end
    sender = ns.Canonical(sender)
    if sender == "" or sender == ns.me then return end
    local kind, class, level = strsplit("\t", text)
    if kind == "Y" then
      OnJoinRequest(sender, class, level)
    elseif ns.member and ns.OnAddonMessage then
      ns.OnAddonMessage(distribution, sender, strsplit("\t", text))
    end
  elseif event == "CHAT_MSG_CHANNEL_NOTICE" then
    if C_ChatInfo.InChatMessagingLockdown() then return end
    local noticeType = ns.SafeString(select(1, ...))
    local chanName = ns.SafeString(select(9, ...))
    if not chanName then return end
    if chanName == LOBBY_CHANNEL then
      if ChannelNumber(LOBBY_CHANNEL) > 0 then
        EnsureChannelAtEnd(LOBBY_CHANNEL)
        ns.lobbyReady = true
        LobbyReady()
      else
        ns.lobbyReady = false
      end
      ns.Refresh()
    elseif ns.sessionChannel and chanName and chanName:lower() == ns.sessionChannel:lower() then
      if ChannelNumber(ns.sessionChannel) > 0 then
        ns.sessionChannelFull = false
        EnsureChannelAtEnd(ns.sessionChannel)
        EnsureVisibleInDefaultChat(ns.sessionChannel)
        if ns.OnSessionChannelReady then ns.OnSessionChannelReady(ns.sessionChannel) end
      end
      ns.Refresh()
    elseif noticeType == "YOU_JOINED" or noticeType == "YOU_CHANGED" or noticeType == "YOU_LEFT" then
      -- If a zone or permanent channel finished joining after our addon channels, keep addon channels at the end.
      if ChannelNumber(LOBBY_CHANNEL) > 0 then EnsureChannelAtEnd(LOBBY_CHANNEL) end
      if ns.sessionChannel and ChannelNumber(ns.sessionChannel) > 0 then EnsureChannelAtEnd(ns.sessionChannel) end
      if chanName and chanName:sub(1, #LOBBY_CHANNEL):lower() == LOBBY_CHANNEL:lower() then ns.Refresh() end
    end
  elseif event == "INITIAL_CLUBS_LOADED" or event == "CLUB_ADDED" or event == "CLUB_REMOVED" or event == "ADDON_RESTRICTION_STATE_CHANGED" then
    FlushPendingChannelLeaves()
    StartCommunity()
  elseif event == "INSPECT_READY" then
    OnInspectReady(...)
  elseif event == "TRAIT_CONFIG_UPDATED" or event == "PLAYER_EQUIPMENT_CHANGED" then
    if ns.OnSelfProfileChanged then ns.OnSelfProfileChanged() end
    ns.Refresh()
  elseif event == "ADDON_LOADED" and ... == addonName then
    self:UnregisterEvent("ADDON_LOADED")
    CleanPvPQueueDB = CleanPvPQueueDB or {}
    ns.db = CleanPvPQueueDB
    ns.db.position = ns.db.position or {}
    ns.db.minimap = ns.db.minimap or {}
    ns.db.battlemasters = ns.db.battlemasters or {}
    ns.db.bmOptions = ns.db.bmOptions or {}
    ns.db.roleOverride = ns.db.roleOverride or {}
    C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
  end
end)

EventUtil.ContinueOnPlayerLogin(function()
  ns.me = ns.FullName(UnitName("player"))
  ns.class = select(2, UnitClass("player"))
  events:RegisterEvent("CHAT_MSG_ADDON")
  events:RegisterEvent("CHAT_MSG_CHANNEL_NOTICE")
  events:RegisterEvent("INSPECT_READY")
  events:RegisterEvent("TRAIT_CONFIG_UPDATED")
  events:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
  events:RegisterEvent("INITIAL_CLUBS_LOADED")
  events:RegisterEvent("CLUB_ADDED")
  events:RegisterEvent("CLUB_REMOVED")
  events:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
  ns.SetupLauncher()
  StartCommunity()
  -- Wait for Blizzard's default zone and permanent channels (/1..N) to load first so CPQ joins at the end.
  local loginAttempts = 0
  local function DeferredChannelStartup()
    loginAttempts = loginAttempts + 1
    if ns.CountJoinedChannels() == 0 and loginAttempts < 5 then
      C_Timer.After(2.0, DeferredChannelStartup)
      return
    end
    channelsDue = true
    StartCommunity()
  end
  C_Timer.After(6.0, DeferredChannelStartup)
end)

-- Window toggle and minimap launcher -----------------------------------------------------------------------------

SLASH_CLEANPVPQUEUE1, SLASH_CLEANPVPQUEUE2 = "/cleanpvp", "/cpq"
SlashCmdList.CLEANPVPQUEUE = function(msg)
  local cmd, rest = strtrim(msg or ""):match("^(%S+)%s*(.*)$")
  if cmd and cmd:lower() == "test" and ns.HandleTestCommand then
    if ns.member ~= true and not ns.testMode then
      UIErrorsFrame:AddExternalErrorMessage(("Join the %s community to use test mode."):format(ns.COMMUNITY))
      return
    end
    ns.HandleTestCommand(rest)
    return
  end
  ns.Toggle()
end

local LDBIcon

local function FillTooltip(tooltip)
  local count = 0
  if ns.directory then
    for _ in pairs(ns.directory) do count = count + 1 end
  end
  GameTooltip_SetTitle(tooltip, ns.title)
  GameTooltip_AddColoredDoubleLine(tooltip, "Ongoing sessions", count, HIGHLIGHT_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
  if ns.session then
    GameTooltip_AddColoredDoubleLine(tooltip, "Active session", ns.session.id, NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
    local num = ns.GetSessionChannelNumber()
    if num > 0 then
      GameTooltip_AddColoredDoubleLine(tooltip, "Session chat", ("/%d %s"):format(num, ns.sessionChannel), HIGHLIGHT_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
    end
  end
  GameTooltip_AddInstructionLine(tooltip, "Click to open the window.")
end

function ns.SetupLauncher()
  LDBIcon = LibStub("LibDBIcon-1.0")
  if LDBIcon:IsRegistered(ns.title) then return end
  local object = LibStub("LibDataBroker-1.1"):NewDataObject(ns.title, {
    type = "launcher",
    text = ns.title,
    icon = ns.ICON,
    OnClick = function() ns.Toggle() end,
    OnTooltipShow = FillTooltip,
  })
  LDBIcon:Register(ns.title, object, ns.db.minimap)
  LDBIcon:AddButtonToCompartment(ns.title)
end
