local _, ns = ...

-- Session management: running sessions directory, joining by Session ID, 2x5 and 3x5 party slots,
-- applicants and FIFO waiting list, cross-party invites with overflow handoff, kick requests,
-- ready checks, Deserter/AFK/bracket checks, automatic leader handover, and /reload persistence.
--
-- Addon message kinds (tab-separated):
-- Lobby channel (CPQ):
--   SQ                                              -> ask active hosts & LFG players to re-advertise
--   SL  id bg maxP pCnt plyrCnt T H D wlCnt host class status note ver lfm needs -> running session advertisement
--   SD  id                                          -> session closed / delisted
--   SRD id                                          -> browser asks host for live party/member roster preview
--   SDET id slot leader rosterBlob                  -> host replies with party roster preview for browser
--   LG  class lvl spec role ilvl rank zone bgs note -> solo player signed up in LFG
--   LGX                                             -> solo player left LFG
--   AP  id mode class lvl spec role ilvl rank note  -> solo player applies or joins waitlist (lobby or whisper)
--   AW  id                                          -> applicant withdraws from waitlist
--   WHB id                                          -> waitlist heartbeat from waiting player (3-min prune)
--   Y   class lvl                                   -> non-member asks officers for a community invite (Core.lua)
-- Session channel (CPQ<slug>) & direct WHISPER:
--   JR  id wantParty class lvl spec role ilvl rank note partyBlob mode -> join session as party leader, applicant or bench
--   SS  id host bg maxP priv note slot1..slot3 lfm needs -> full session header + leader mapping + LFM needs
--   PR  id slot leader inRaid bmNpc bmBg pingMs rosterBlob -> party slot live roster & battlemaster report
--   WL  id waitlistBlob                             -> updated applicants and bench list
--   PL  id slot                                     -> party leader leaves session slot
--   TAKE id slot oldLeader                          -> automatic party leader handover
--   INV id targetName                               -> ask partner leader to invite player into their party
--   SUG id targetName targetSlot                    -> session member suggests inviting a player to a party
--   KICK id targetName                              -> ask partner leader to remove player from their party
--   K   id                                          -> synced ready check request
--   A   id text                                     -> broadcast message to party chats (fallback when not in channel)
-- PARTY channel (leader <-> own party members with addon):
--   SM  id bg maxP mySlot channel host              -> auto-syncs party members into the session & its chat channel
--   MP  id pingMs                                   -> party member reports world ping for leader ping advice

local PARTY_SIZE = 5
local DESERTER_SPELL_ID = 26013 -- wago.tools SpellName build 71139
local ADVERTISE_INTERVAL = 45
local SESSION_EXPIRE = 160
local LFG_EXPIRE = 180
local LFG_HEARTBEAT = 45
local LFG_MAX_AGE = 3600
local MATCH_NOTICE_COOLDOWN = 300
local HEARTBEAT_INTERVAL = 15
local MEMBER_PING_TTL = 90
local WAITLIST_OFFLINE_TTL = 180 -- prune stale/offline waiting list entries after 3 minutes
local READY_ASK_COOLDOWN = 25
local INSIDE_CHECK_DELAY = 40
local RELOAD_TTL = 300

local SOUND_APPLICANT = SOUNDKIT.UI_GROUP_FINDER_RECEIVE_APPLICATION
local memberPings = {} -- Canonical name -> { ms, at }
local matchNoticedAt = {} -- key -> GetTime() for quiet LFM/LFG match notices

ns.PARTY_SIZE = PARTY_SIZE
ns.directory = {} -- sessionId -> { id, host, hostClass, bg, maxParties, partyCount, playerCount, tanks, healers, dps, waitCount, note, version, lfm, needs, expires }
ns.session = nil  -- active session table
ns.form = { bg = nil, maxParties = 3, private = false, lfm = true, note = "" }
ns.lfg = {}       -- Canonical name -> { name, class, level, spec, role, ilvl, rank, zone, bgs, note, since, expires }
ns.lfgSelf = nil  -- { role, bgs, note, since, lastSent } when local player is signed up in LFG
ns.lfgForm = { role = nil, bgs = {}, note = "" }

-- Battleground list (verified on Forever 1.60.1) -----------------------------------------------------------------

local CLASSIC_BATTLEGROUNDS = { "Warsong Gulch", "Arathi Basin", "Darkspear Islands" }

function ns.Battlegrounds()
  local names = {}
  if GetNumBattlegroundTypes and C_PvP and C_PvP.GetBattlegroundInfo then
    for index = 1, GetNumBattlegroundTypes() do
      local info = C_PvP.GetBattlegroundInfo(index)
      if info and info.name and not info.isRandom then
        names[#names + 1] = info.name
      end
    end
  end
  return #names > 0 and names or CLASSIC_BATTLEGROUNDS
end

-- Live WoW group abstraction (swapped by Test.lua during solo test mode) -----------------------------------------

local function UnitDeserterExpiry(unit)
  if unit == "player" and C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID then
    local aura = C_UnitAuras.GetPlayerAuraBySpellID(DESERTER_SPELL_ID)
    local exp = aura and ns.SafeNumber(aura.expirationTime)
    return (exp and exp > GetTime()) and exp or 0
  end
  if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
    for i = 1, 40 do
      local aura = C_UnitAuras.GetAuraDataByIndex(unit, i, "HARMFUL")
      if not aura then break end
      local sid = ns.SafeNumber(aura.spellId)
      if sid == DESERTER_SPELL_ID then
        local exp = ns.SafeNumber(aura.expirationTime)
        return (exp and exp > GetTime()) and exp or (GetTime() + 60)
      end
    end
  end
  return 0
end

local function ReadUnitMember(unit)
  local name, surname = UnitName(unit)
  local full = ns.FullName(name, surname)
  if not full then return nil end
  local class = select(2, UnitClass(unit))
  local isLeader = UnitIsGroupLeader(unit, LE_PARTY_CATEGORY_HOME)
  local afk = UnitIsAFK(unit)
  local online = UnitIsConnected(unit)
  local level = UnitLevel(unit)
  local isSelf = (full == ns.me)
  local cached = ns.inspectCache[full]
  local spec = isSelf and ns.GetMySpec() or (cached and cached.spec or "")
  local role = isSelf and ns.GetMyRole() or (cached and cached.role or ns.InferRole(ns.CanAccess(class) and class or nil, spec))
  local ilvl = isSelf and ns.GetMyItemLevel() or (cached and cached.ilvl or 0)
  local rank = isSelf and ns.GetMyPvPRank() or 0
  local mp = memberPings[full]
  local pingMs = isSelf and ns.WorldLatencyMs() or (mp and (GetTime() - mp.at) < MEMBER_PING_TTL and mp.ms or 0)
  return {
    name = full,
    class = ns.CanAccess(class) and class or nil,
    level = ns.SafeNumber(level) or 0,
    spec = spec,
    role = role,
    ilvl = ilvl,
    rank = rank,
    pingMs = pingMs,
    isLeader = ns.CanAccess(isLeader) and isLeader == true or false,
    afk = ns.CanAccess(afk) and afk == true or false,
    online = not ns.CanAccess(online) or online ~= false,
    deserterUntil = UnitDeserterExpiry(unit),
    ready = nil,
  }
end

local liveRoster, liveSet, liveAnswers = {}, {}, {}

ns.liveGroup = {
  Roster = function()
    wipe(liveRoster)
    wipe(liveSet)
    local n, raid, leader = GetNumGroupMembers(LE_PARTY_CATEGORY_HOME), IsInRaid(LE_PARTY_CATEGORY_HOME), nil
    if n == 0 then
      local me = ReadUnitMember("player")
      if me then
        me.isLeader = true
        liveRoster[1], liveSet[me.name], leader = me, true, me.name
      end
      return liveRoster, liveSet, leader
    end
    for i = 1, n do
      local unit = raid and ("raid" .. i) or (i == n and "player" or ("party" .. i))
      local m = ReadUnitMember(unit)
      if m then
        liveRoster[#liveRoster + 1] = m
        liveSet[m.name] = true
        if m.isLeader then leader = m.name end
      end
    end
    -- Sort so the party leader is always index 1.
    table.sort(liveRoster, function(a, b)
      if a.isLeader ~= b.isLeader then return a.isLeader end
      return a.name < b.name
    end)
    return liveRoster, liveSet, leader
  end,
  Size = function() return math.max(GetNumGroupMembers(LE_PARTY_CATEGORY_HOME), 1) end,
  InRaid = function() return IsInRaid(LE_PARTY_CATEGORY_HOME) end,
  InGroup = function() return IsInGroup(LE_PARTY_CATEGORY_HOME) end,
  IsLeader = function()
    if not IsInGroup(LE_PARTY_CATEGORY_HOME) then return true end
    local l = UnitIsGroupLeader("player", LE_PARTY_CATEGORY_HOME)
    return ns.CanAccess(l) and l == true
  end,
  Invite = function(name) C_PartyInfo.InviteUnit(name) end,
  Uninvite = function(name) C_PartyInfo.UninviteUnit(name) end,
  ReadyCheck = function() C_PartyInfo.DoReadyCheck() end,
  Answers = function()
    wipe(liveAnswers)
    for i = 0, GetNumSubgroupMembers(LE_PARTY_CATEGORY_HOME) do
      local unit = i == 0 and "player" or ("party" .. i)
      local full = ns.FullName(UnitName(unit))
      local status = GetReadyCheckStatus(unit)
      if full and ns.CanAccess(status) and status then
        liveAnswers[full] = status
      end
    end
    return liveAnswers
  end,
}

ns.group = ns.liveGroup

function ns.WorldLatencyMs()
  local _, _, home, world = GetNetStats()
  world = ns.SafeNumber(world) or 0
  home = ns.SafeNumber(home) or 0
  return world > 0 and world or home
end

-- Serialization helpers ------------------------------------------------------------------------------------------

local function CleanField(s)
  return (tostring(s or ""):gsub("[\t,;~]", " "))
end

-- Encodes up to 5 members as compact string: name~CLASS~lvl~spec~role~ilvl~rank~flags~desSec~ready~pingMs
-- flags: o=online, x=offline, a=afk
local function EncodeRoster(members, checks)
  local parts = {}
  local now = GetTime()
  for i = 1, math.min(#members, PARTY_SIZE) do
    local m = members[i]
    local flags = (not m.online and "x") or (m.afk and "a") or "o"
    local des = (m.deserterUntil and m.deserterUntil > now) and math.ceil(m.deserterUntil - now) or 0
    local rc = (checks and checks[m.name]) or m.ready or ""
    parts[#parts + 1] = table.concat({
      CleanField(m.name),
      CleanField(m.class or ""),
      tostring(m.level or 0),
      CleanField(m.spec or ""),
      CleanField(m.role or "DAMAGER"),
      tostring(m.ilvl or 0),
      tostring(m.rank or 0),
      flags,
      tostring(des),
      rc,
      tostring(m.pingMs or 0),
    }, "~")
  end
  return table.concat(parts, ";")
end

local function DecodeRoster(blob)
  local out = {}
  if not blob or blob == "" then return out end
  local now = GetTime()
  for entry in blob:gmatch("[^;]+") do
    local name, class, lvl, spec, role, ilvl, rank, flags, des, rc, pms = strsplit("~", entry)
    if name and name ~= "" then
      local desNum = tonumber(des) or 0
      out[#out + 1] = {
        name = name,
        class = class ~= "" and class or nil,
        level = tonumber(lvl) or 0,
        spec = spec or "",
        role = (role == "TANK" or role == "HEALER" or role == "DAMAGER" or role == "FC") and role or "DAMAGER",
        ilvl = tonumber(ilvl) or 0,
        rank = tonumber(rank) or 0,
        pingMs = tonumber(pms) or 0,
        online = flags ~= "x",
        afk = flags == "a",
        deserterUntil = desNum > 0 and (now + desNum) or 0,
        ready = rc ~= "" and rc or nil,
      }
    end
  end
  return out
end

local function EncodeWaitlist(list)
  local parts = {}
  local now = GetTime()
  for i = 1, math.min(#list, 12) do
    local w = list[i]
    local waited = math.max(0, math.floor(now - (w.since or now)))
    parts[#parts + 1] = table.concat({
      CleanField(w.name),
      CleanField(w.class or ""),
      tostring(w.level or 0),
      CleanField(w.spec or ""),
      CleanField(w.role or "DAMAGER"),
      tostring(w.ilvl or 0),
      tostring(w.rank or 0),
      CleanField(w.mode or "apply"),
      tostring(waited),
      CleanField((w.note or ""):sub(1, 24)),
    }, "~")
  end
  return table.concat(parts, ";")
end

local function DecodeWaitlist(blob)
  local out = {}
  if not blob or blob == "" then return out end
  local now = GetTime()
  for entry in blob:gmatch("[^;]+") do
    local name, class, lvl, spec, role, ilvl, rank, mode, waited, note = strsplit("~", entry)
    if name and name ~= "" then
      out[#out + 1] = {
        name = name,
        class = class ~= "" and class or nil,
        level = tonumber(lvl) or 0,
        spec = spec or "",
        role = (role == "TANK" or role == "HEALER" or role == "DAMAGER" or role == "FC") and role or "DAMAGER",
        ilvl = tonumber(ilvl) or 0,
        rank = tonumber(rank) or 0,
        mode = (mode == "bench" or mode == "waitlist") and "bench" or "apply",
        since = now - (tonumber(waited) or 0),
        lastSeen = now,
        note = note or "",
      }
    end
  end
  return out
end

-- Session LFM Needs & Battleground Set Helpers -------------------------------------------------------------------

local NEED_ROLE_TO_CODE = { TANK = "T", HEALER = "H", DAMAGER = "D", FC = "F", ANY = "A" }
local CODE_TO_NEED_ROLE = { T = "TANK", H = "HEALER", D = "DAMAGER", F = "FC", A = "ANY" }
local VALID_CLASS_SET = {
  WARRIOR = true, PALADIN = true, HUNTER = true, ROGUE = true, PRIEST = true,
  SHAMAN = true, MAGE = true, WARLOCK = true, DRUID = true,
}
local BG_SHORT_BY_NAME = {
  ["Warsong Gulch"] = "WSG",
  ["Arathi Basin"] = "AB",
  ["Darkspear Islands"] = "DS",
}
local BG_CODE_BY_NAME = {
  ["Warsong Gulch"] = "W",
  ["Arathi Basin"] = "A",
  ["Darkspear Islands"] = "D",
}
local BG_NAME_BY_CODE = {
  W = "Warsong Gulch",
  A = "Arathi Basin",
  D = "Darkspear Islands",
}

local function CloneNeeds(list)
  local out = {}
  for _, e in ipairs(list or {}) do
    if (e.count or 0) > 0 then
      out[#out + 1] = { role = e.role or "ANY", class = e.class or "ANY", count = math.min(15, e.count) }
    end
  end
  return out
end

function ns.EncodeNeeds(needs)
  local parts = {}
  for i = 1, math.min(#(needs or {}), 8) do
    local e = needs[i]
    if (e.count or 0) > 0 then
      local rc = NEED_ROLE_TO_CODE[e.role or "ANY"] or "A"
      local cls = (e.class and VALID_CLASS_SET[e.class]) and e.class or "ANY"
      parts[#parts + 1] = ("%s:%s:%d"):format(rc, cls, math.min(15, e.count))
    end
  end
  return table.concat(parts, ",")
end

function ns.DecodeNeeds(str)
  local out = {}
  if not str or str == "" then return out end
  for rc, cls, cnt in str:gmatch("(%u):(%u+):(%d+)") do
    local n = tonumber(cnt) or 0
    if n > 0 and #out < 8 then
      out[#out + 1] = {
        role = CODE_TO_NEED_ROLE[rc] or "ANY",
        class = VALID_CLASS_SET[cls] and cls or "ANY",
        count = math.min(15, n),
      }
    end
  end
  return out
end

local function NeedRoleLabel(role, count)
  if role == "HEALER" then return count == 1 and "Healer" or "Healers" end
  if role == "TANK" then return count == 1 and "Tank" or "Tanks" end
  if role == "FC" then return count == 1 and "Flag Carrier" or "Flag Carriers" end
  if role == "DAMAGER" then return "DPS" end
  return count == 1 and "Player" or "Players"
end

function ns.FormatNeedEntry(e, colored, withIcon)
  local count = e.count or 1
  local prefix = count > 1 and (count .. " ") or "1 "
  local icon = (withIcon and e.role and e.role ~= "ANY") and (ns.RoleIconMarkup(e.role, 16) .. " ") or ""
  if e.class and e.class ~= "ANY" then
    local clsName = ns.ClassName(e.class)
    if colored then clsName = ns.ClassColored(e.class, clsName) end
    if e.role and e.role ~= "ANY" then
      return icon .. prefix .. clsName .. " " .. NeedRoleLabel(e.role, count)
    end
    return icon .. prefix .. clsName
  end
  return icon .. prefix .. NeedRoleLabel(e.role or "ANY", count)
end

function ns.FormatNeedsText(needs, colored, withIcon, maxItems)
  if not needs or #needs == 0 then return "" end
  local parts = {}
  local limit = maxItems and math.min(#needs, maxItems) or #needs
  for i = 1, limit do
    if (needs[i].count or 0) > 0 then
      parts[#parts + 1] = ns.FormatNeedEntry(needs[i], colored, withIcon)
    end
  end
  local text = table.concat(parts, ", ")
  if maxItems and #needs > maxItems then
    text = text .. (", +%d more"):format(#needs - maxItems)
  end
  return text
end

function ns.NeedsMatch(needs, class, role)
  if not needs or #needs == 0 then return true end
  for _, e in ipairs(needs) do
    if (e.count or 0) > 0 then
      local classOk = (e.class == "ANY" or e.class == class)
      local roleOk = (e.role == "ANY" or e.role == role)
      if classOk and roleOk then return true end
    end
  end
  return false
end

local function EncodeBgSet(set)
  if not set then return "" end
  local parts = {}
  for _, bg in ipairs(ns.Battlegrounds()) do
    if set[bg] then
      parts[#parts + 1] = BG_CODE_BY_NAME[bg] or CleanField(bg)
    end
  end
  return table.concat(parts, ",")
end

local function DecodeBgSet(str)
  if not str or str == "" then return nil end
  local set, any = {}, false
  for tok in str:gmatch("[^,]+") do
    local name = BG_NAME_BY_CODE[tok] or tok
    if name ~= "" then
      set[name] = true
      any = true
    end
  end
  return any and set or nil
end

function ns.FormatBgSet(set)
  if not set or not next(set) then return "Any BG" end
  local parts = {}
  for _, bg in ipairs(ns.Battlegrounds()) do
    if set[bg] then parts[#parts + 1] = BG_SHORT_BY_NAME[bg] or bg end
  end
  if #parts == 0 then
    for bg in pairs(set) do parts[#parts + 1] = BG_SHORT_BY_NAME[bg] or bg end
    table.sort(parts)
  end
  return table.concat(parts, ", ")
end

local function BgSetMatches(set, bg)
  if not set or not next(set) or not bg or bg == "" then return true end
  return set[bg] == true
end

-- Session helpers ------------------------------------------------------------------------------------------------

local advertiseTicker, heartbeatTicker
local readyChecks = {} -- name -> "r" | "n" | "w"
local lastReadyAsk = -READY_ASK_COOLDOWN
local pendingJoinTimer = nil
local pendingKick = nil -- { from, target, at }
local pendingSuggestions = {} -- FIFO queue of { from, target, slot, at }

local function StopSessionTimers()
  if advertiseTicker then advertiseTicker:Cancel(); advertiseTicker = nil end
  if heartbeatTicker then heartbeatTicker:Cancel(); heartbeatTicker = nil end
  if pendingJoinTimer then pendingJoinTimer:Cancel(); pendingJoinTimer = nil end
end

local function SaveSessionState()
  if not ns.db or ns.testMode then return end
  local S = ns.session
  if not S then
    ns.db.savedSession = nil
    return
  end
  ns.db.savedSession = {
    id = S.id,
    bg = S.bg,
    maxParties = S.maxParties,
    private = S.private,
    lfm = S.lfm,
    needs = ns.EncodeNeeds(S.needs),
    note = S.note,
    host = S.host,
    mySlot = S.mySlot,
    savedAt = GetServerTime(),
  }
end

function ns.SessionCounts(S)
  S = S or ns.session
  if not S then return 0, 0, 0, 0, 0, 0 end
  local partyCount, playerCount, tanks, healers, dps, fcs = 0, 0, 0, 0, 0, 0
  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.leader then
      partyCount = partyCount + 1
      for _, m in ipairs(p.members or {}) do
        playerCount = playerCount + 1
        if m.role == "TANK" then tanks = tanks + 1
        elseif m.role == "HEALER" then healers = healers + 1
        elseif m.role == "FC" then fcs = fcs + 1
        else dps = dps + 1 end
      end
    end
  end
  return partyCount, playerCount, tanks, healers, dps, fcs
end

function ns.SessionSpecSummary(S)
  S = S or ns.session
  if not S then return "" end
  local counts = {}
  local order = {}
  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.members then
      for _, m in ipairs(p.members) do
        local short = ns.ShortSpec(m.spec)
        local key = short ~= "" and (short .. " " .. ns.ClassName(m.class)) or ns.ClassName(m.class)
        if key ~= "" then
          if not counts[key] then
            counts[key] = { n = 0, class = m.class, label = key }
            order[#order + 1] = key
          end
          counts[key].n = counts[key].n + 1
        end
      end
    end
  end
  table.sort(order, function(a, b)
    if counts[a].n ~= counts[b].n then return counts[a].n > counts[b].n end
    return a < b
  end)
  local parts = {}
  for i = 1, math.min(#order, 6) do
    local c = counts[order[i]]
    parts[#parts + 1] = ("%d %s"):format(c.n, ns.ClassColored(c.class, c.label))
  end
  return table.concat(parts, ", ")
end

function ns.IsSessionHost()
  return ns.session ~= nil and ns.session.host == ns.me
end

function ns.IsPartyLeaderInSession()
  local S = ns.session
  return S ~= nil and S.mySlot ~= nil and S.parties[S.mySlot] ~= nil and S.parties[S.mySlot].leader == ns.me
end

function ns.PartnerLeaders()
  local S = ns.session
  local list = {}
  if not S then return list end
  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.leader and p.leader ~= ns.me then
      list[#list + 1] = { slot = k, leader = p.leader, party = p }
    end
  end
  return list
end

function ns.AllSessionLeaders()
  local S = ns.session
  local list = {}
  if not S then return list end
  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.leader then
      list[#list + 1] = { slot = k, leader = p.leader, party = p }
    end
  end
  return list
end

function ns.FindPlayerSlot(name)
  local S = ns.session
  if not S then return nil end
  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.members then
      for i, m in ipairs(p.members) do
        if m.name == name then return k, i end
      end
    end
  end
  return nil
end

function ns.FindOpenPartySlot()
  local S = ns.session
  if not S then return nil end
  for k = 1, S.maxParties do
    if not (S.parties[k] and S.parties[k].leader) then
      return k
    end
  end
  return nil
end

function ns.FindPartyWithRoom(excludeSlot)
  local S = ns.session
  if not S then return nil end
  local bestSlot, bestFree = nil, 0
  for k = 1, S.maxParties do
    if k ~= excludeSlot then
      local p = S.parties[k]
      if p and p.leader then
        local free = PARTY_SIZE - #(p.members or {})
        if free > bestFree then
          bestFree = free
          bestSlot = k
        end
      end
    end
  end
  return bestSlot, bestFree
end

function ns.SessionBracketProblem()
  local S = ns.session
  if not S then return nil end
  local low, high
  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.members then
      for _, m in ipairs(p.members) do
        if m.level and m.level > 0 then
          if not low or m.level < low.level then low = m end
          if not high or m.level > high.level then high = m end
        end
      end
    end
  end
  if low and math.floor(low.level / 10) ~= math.floor(high.level / 10) then
    return ("%s is level %d and %s is level %d. Different level brackets never meet."):format(
      ns.Display(low.name), low.level, ns.Display(high.name), high.level)
  end
  return nil
end

function ns.SessionDeserters()
  local S = ns.session
  local names, maxLeft = {}, 0
  if not S then return names, 0 end
  local now = GetTime()
  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.members then
      for _, m in ipairs(p.members) do
        if m.deserterUntil and m.deserterUntil > now then
          names[#names + 1] = ns.Display(m.name)
          maxLeft = math.max(maxLeft, m.deserterUntil - now)
        end
      end
    end
  end
  table.sort(names)
  return names, math.ceil(maxLeft / 60)
end

function ns.SessionOfflineMembers()
  local S = ns.session
  local names = {}
  if not S then return names end
  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.members then
      for _, m in ipairs(p.members) do
        if m.online == false then
          names[#names + 1] = ("%s (P%d)"):format(ns.Display(m.name), k)
        end
      end
    end
  end
  table.sort(names)
  return names
end

-- Broadcasting state ---------------------------------------------------------------------------------------------

local function CurrentSessionStatus(S)
  if not S then return "forming" end
  if S.inBattle then return "inbg" end
  local go = ns.attempt
  if go and go.verdict == "queued" then return "queued" end
  if go and not go.fired then return "queueing" end
  return "forming"
end

local function BroadcastDirectory()
  local S = ns.session
  if not (S and ns.IsSessionHost()) or S.private then return end
  local pCnt, plyrCnt, t, h, d, fc = ns.SessionCounts(S)
  local hostParty = S.parties[S.mySlot or 1]
  local hostClass = (hostParty and hostParty.members and hostParty.members[1] and hostParty.members[1].class) or ns.class or ""
  local status = CurrentSessionStatus(S)
  local lfmFlag = S.lfm and "1" or "0"
  local needsStr = ns.EncodeNeeds(S.needs)
  ns.SendLobby("SL:" .. S.id, "SL", S.id, S.bg or "", S.maxParties, pCnt, plyrCnt, t + fc, h, d, #(S.waitlist or {}),
    S.host, hostClass, status, CleanField(S.note or ""), ns.VERSION, lfmFlag, needsStr)
  -- Mirror live session and its full parties directly into our own directory entry.
  ns.directory[S.id] = {
    id = S.id, host = S.host, hostClass = hostClass, bg = S.bg, maxParties = S.maxParties,
    partyCount = pCnt, playerCount = plyrCnt, tanks = t, healers = h, dps = d, fcs = fc,
    waitCount = #(S.waitlist or {}), status = status, note = S.note or "", version = ns.VERSION,
    lfm = S.lfm == true, needs = CloneNeeds(S.needs),
    expires = GetTime() + SESSION_EXPIRE, isSelf = true, parties = S.parties, rosterAt = GetTime(),
  }
end

-- Browser asks an ongoing session's host for its live party and member breakdown.
function ns.RequestSessionDetails(sessionId)
  local entry = sessionId and ns.directory[sessionId]
  if not entry then return end
  if ns.session and ns.session.id == sessionId then
    entry.parties = ns.session.parties
    entry.rosterAt = GetTime()
    return
  end
  if entry.rosterAt and GetTime() - entry.rosterAt < 10 then return end
  entry.rosterRequestedAt = GetTime()
  if entry.host and entry.host ~= ns.me then
    ns.WhisperLatest("SRD:" .. sessionId, entry.host, "SRD", sessionId)
  end
end

local function BroadcastSessionHeader(targetWhisper)
  local S = ns.session
  if not S then return end
  local s1 = S.parties[1] and S.parties[1].leader or ""
  local s2 = S.parties[2] and S.parties[2].leader or ""
  local s3 = S.parties[3] and S.parties[3].leader or ""
  local lfmFlag = S.lfm and "1" or "0"
  local needsStr = ns.EncodeNeeds(S.needs)
  if targetWhisper then
    ns.WhisperLatest("SS", targetWhisper, "SS", S.id, S.host, S.bg or "", S.maxParties, S.private and "1" or "0",
      CleanField(S.note or ""), s1, s2, s3, lfmFlag, needsStr)
  else
    ns.SendSession("SS", "SS", S.id, S.host, S.bg or "", S.maxParties, S.private and "1" or "0",
      CleanField(S.note or ""), s1, s2, s3, lfmFlag, needsStr)
    for _, partner in ipairs(ns.PartnerLeaders()) do
      ns.WhisperLatest("SS", partner.leader, "SS", S.id, S.host, S.bg or "", S.maxParties, S.private and "1" or "0",
        CleanField(S.note or ""), s1, s2, s3, lfmFlag, needsStr)
    end
  end
end

local function BroadcastWaitlist(targetWhisper)
  local S = ns.session
  if not S then return end
  local blob = EncodeWaitlist(S.waitlist or {})
  if targetWhisper then
    ns.WhisperLatest("WL", targetWhisper, "WL", S.id, blob)
  else
    ns.SendSession("WL", "WL", S.id, blob)
    for _, partner in ipairs(ns.PartnerLeaders()) do
      ns.WhisperLatest("WL", partner.leader, "WL", S.id, blob)
    end
  end
end

-- Tells own party members with the addon which session & channel to auto-join.
local function RelaySessionToOwnParty()
  local S = ns.session
  if not (S and ns.IsPartyLeaderInSession()) or not ns.group.InGroup() then return end
  ns.SendOwnPartyAddon("SM", S.id, S.bg or "", tostring(S.maxParties), tostring(S.mySlot), S.channel or "", S.host or "")
end

function ns.ReportOwnParty(force)
  local S = ns.session
  if not (S and ns.IsPartyLeaderInSession()) then return end
  local members = ns.group.Roster()
  local slot = S.mySlot
  local party = S.parties[slot] or { leader = ns.me }
  S.parties[slot] = party
  party.leader = ns.me
  party.members = {}
  for i = 1, math.min(#members, PARTY_SIZE) do
    local m = members[i]
    party.members[i] = {
      name = m.name, class = m.class, level = m.level, spec = m.spec, role = m.role,
      ilvl = m.ilvl, rank = m.rank, pingMs = m.pingMs or 0, online = m.online, afk = m.afk,
      deserterUntil = m.deserterUntil, ready = readyChecks[m.name],
    }
  end
  party.inRaid = ns.group.InRaid()
  local bmNpc, bmBg = ns.GetLocalBattlemaster and ns.GetLocalBattlemaster() or "", ""
  party.bmNpc = bmNpc or ""
  party.bmBg = bmBg or ""
  party.pingMs = ns.WorldLatencyMs()
  party.updatedAt = GetTime()

  -- Prune anyone from the waitlist who already joined a party in this session.
  if S.waitlist and #S.waitlist > 0 then
    local changed = false
    for i = #S.waitlist, 1, -1 do
      if ns.FindPlayerSlot(S.waitlist[i].name) then
        table.remove(S.waitlist, i)
        changed = true
      end
    end
    if changed and ns.IsSessionHost() then BroadcastWaitlist() end
  end

  local blob = EncodeRoster(party.members, readyChecks)
  local sig = table.concat({ party.inRaid and "1" or "0", party.bmNpc, party.bmBg, tostring(party.pingMs), blob }, "|")
  if not force and party._lastSig == sig then return end
  party._lastSig = sig

  ns.SendSession("PR:" .. slot, "PR", S.id, slot, ns.me, party.inRaid and "1" or "0", party.bmNpc, party.bmBg, party.pingMs, blob)
  for _, partner in ipairs(ns.PartnerLeaders()) do
    ns.WhisperLatest("PR:" .. slot, partner.leader, "PR", S.id, slot, ns.me, party.inRaid and "1" or "0", party.bmNpc, party.bmBg, party.pingMs, blob)
  end
  RelaySessionToOwnParty()
  if ns.IsSessionHost() then BroadcastDirectory() end
  SaveSessionState()
  ns.Refresh()
end

-- Share session chat instructions in party chat for teammates without the addon.
function ns.ShareChannelToParty()
  local S = ns.session
  if not (S and S.channel) then return end
  ns.SendPartyChat(("Session %s chat for all parties: type /join %s"):format(S.id, S.channel))
end

local function StartSessionLoops()
  StopSessionTimers()
  advertiseTicker = C_Timer.NewTicker(ADVERTISE_INTERVAL, function()
    if ns.session and ns.IsSessionHost() then BroadcastDirectory() end
  end)
  heartbeatTicker = C_Timer.NewTicker(HEARTBEAT_INTERVAL, function()
    if not ns.session then return end
    local now = GetTime()
    if ns.IsPartyLeaderInSession() then
      ns.ReportOwnParty(true)
      if ns.CalibratePeers then ns.CalibratePeers() end
      -- Prune waiting list entries that stopped heartbeating (offline > 3 minutes).
      if ns.IsSessionHost() and ns.session.waitlist and #ns.session.waitlist > 0 then
        local pruned = false
        for i = #ns.session.waitlist, 1, -1 do
          local w = ns.session.waitlist[i]
          if w.lastSeen and (now - w.lastSeen) > WAITLIST_OFFLINE_TTL then
            table.remove(ns.session.waitlist, i)
            pruned = true
          end
        end
        if pruned then
          BroadcastWaitlist()
          BroadcastDirectory()
          ns.Refresh()
        end
      end
    elseif ns.session.mySlot and not ns.session.inBattle then
      -- Party member reports world ping so leaders can pick the lowest-ping leader per party.
      ns.SendOwnPartyAddon("MP", ns.session.id, ns.WorldLatencyMs())
    elseif not ns.session.mySlot and ns.session.host and ns.session.host ~= ns.me then
      -- Player is on the waiting list: send lightweight heartbeat so host knows we are still online.
      ns.WhisperLatest("WHB", ns.session.host, "WHB", ns.session.id)
    end
    -- Prune expired directory entries.
    local changed = false
    for id, entry in pairs(ns.directory) do
      if not entry.isSelf and entry.expires and entry.expires < now then
        ns.directory[id] = nil
        changed = true
      end
    end
    if changed then ns.Refresh() end
  end)
end

-- Creating, Joining, and Leaving Sessions ------------------------------------------------------------------------

local function NewSessionObject(id, opts)
  opts = opts or {}
  local bgs = ns.Battlegrounds()
  local isPriv = opts.private == true
  local isLfm
  if opts.lfm ~= nil then
    isLfm = opts.lfm == true
  else
    isLfm = not isPriv
  end
  return {
    id = id,
    channel = ns.SessionChannelName(id),
    host = opts.host or ns.me,
    bg = opts.bg or ns.form.bg or bgs[1],
    maxParties = (opts.maxParties == 2) and 2 or 3,
    private = isPriv,
    lfm = isLfm,
    needs = type(opts.needs) == "string" and ns.DecodeNeeds(opts.needs) or CloneNeeds(opts.needs),
    note = opts.note or ns.form.note or "",
    parties = {},
    waitlist = {},
    mySlot = opts.mySlot,
    addTarget = 0, -- 0 = Auto, 1..3 = specific party slot
    inBattle = false,
    insideSummary = nil,
    createdAt = GetTime(),
  }
end

function ns.CreateSession(opts)
  opts = opts or {}
  if ns.lfgSelf then ns.StopLfg(true) end
  if ns.session then ns.LeaveSession(true) end
  if ns.group.InRaid() then
    UIErrorsFrame:AddExternalErrorMessage("Convert your raid to a party of 5 first.")
    return nil
  end
  if ns.group.InGroup() and not ns.group.IsLeader() then
    UIErrorsFrame:AddExternalErrorMessage("Only your party leader can create a session.")
    return nil
  end
  local id = opts.id and ns.NormalizeSessionId(opts.id) or ns.GenerateSessionId()
  local maxP = opts.parties or opts.maxParties or ns.form.maxParties or 3
  local bg = opts.bg or ns.form.bg or ns.Battlegrounds()[1]
  local priv
  if opts.private ~= nil then
    priv = opts.private == true
  else
    priv = ns.form.private == true
  end
  local lfm
  if opts.lfm ~= nil then
    lfm = opts.lfm == true
  else
    lfm = (not priv) and (ns.form.lfm ~= false)
  end
  local note = opts.note ~= nil and opts.note or ns.form.note

  local S = NewSessionObject(id, {
    host = ns.me, bg = bg, maxParties = maxP, private = priv, lfm = lfm, needs = opts.needs, note = note, mySlot = 1,
  })
  S.parties[1] = { leader = ns.me, members = {}, bmNpc = "", bmBg = "", pingMs = ns.WorldLatencyMs(), updatedAt = GetTime() }
  ns.session = S
  wipe(readyChecks)
  if ns.ResetSyncState then ns.ResetSyncState() end

  ns.JoinSessionChannel(S.id)
  ns.QueuePartyInspects()
  ns.ReportOwnParty(true)
  BroadcastSessionHeader()
  BroadcastDirectory()
  StartSessionLoops()
  SaveSessionState()

  local num = ns.GetSessionChannelNumber()
  local chanHint = num > 0 and ("/%d %s"):format(num, S.channel) or ("/join " .. S.channel)
  ns.Print(("Session %s created (%dx5 %s). Session chat: %s."):format(S.id, S.maxParties, S.bg, chanHint))
  if ns.group.InGroup() then ns.ShareChannelToParty() end
  if ns.SelectTab then ns.SelectTab(2) end
  ns.Refresh()
  return S
end

-- Joins a session by Session ID. If the user leads a party (or is solo with wantParty), claims an open party slot;
-- otherwise applies or joins the session bench.
function ns.JoinSessionById(rawId, wantParty, note, mode)
  local id = ns.NormalizeSessionId(rawId)
  if not id then
    UIErrorsFrame:AddExternalErrorMessage("Enter a valid session ID.")
    return
  end
  if ns.session and ns.session.id == id then
    if ns.SelectTab then ns.SelectTab(2) end
    return
  end
  if ns.session then ns.LeaveSession(true) end

  local dir = ns.directory[id]
  -- Default wantParty: true if user is leading a party of 2-5 or explicitly requested party slot;
  -- if solo and joining an existing directory session with open player slots, apply solo unless wantParty == true.
  if wantParty == nil then
    if ns.group.InGroup() and ns.group.IsLeader() and not ns.group.InRaid() then
      wantParty = true
    elseif dir and dir.partyCount >= dir.maxParties then
      wantParty = false
    else
      wantParty = not dir -- typing an unknown ID assumes leader-join or creating that ID
    end
  end

  if wantParty and ns.group.InRaid() then
    UIErrorsFrame:AddExternalErrorMessage("Convert your raid to a party of 5 first.")
    return
  end
  if wantParty and ns.group.InGroup() and not ns.group.IsLeader() then
    wantParty = false
  end

  local joinMode = (mode == "bench" or mode == "waitlist") and "bench" or "apply"
  if not mode and dir and (dir.playerCount or 0) >= dir.maxParties * PARTY_SIZE then
    joinMode = "bench"
  end

  local S = NewSessionObject(id, {
    host = dir and dir.host or nil,
    bg = dir and dir.bg or ns.form.bg,
    maxParties = dir and dir.maxParties or ns.form.maxParties or 3,
    private = dir == nil,
    note = dir and dir.note or "",
    mySlot = nil,
  })
  S.pendingJoin = true
  S.pendingWantParty = wantParty
  S.pendingNote = note or ""
  S.pendingMode = joinMode
  ns.session = S
  wipe(readyChecks)
  if ns.ResetSyncState then ns.ResetSyncState() end

  ns.JoinSessionChannel(S.id)
  StartSessionLoops()

  local function SendJoinPacket()
    if not (ns.session and ns.session.id == id) then return end
    local members = ns.group.Roster()
    local blob = wantParty and EncodeRoster(members, nil) or ""
    local spec, role, ilvl, rank = ns.GetMySpec(), ns.GetMyRole(), ns.GetMyItemLevel(), ns.GetMyPvPRank()
    ns.SendSession("JR", "JR", id, wantParty and "1" or "0", ns.class or "", UnitLevel("player") or 60,
      CleanField(spec), role, ilvl, rank, CleanField(note or ""), blob, joinMode)
    if dir and dir.host and dir.host ~= ns.me then
      ns.WhisperUrgent(dir.host, "JR", id, wantParty and "1" or "0", ns.class or "", UnitLevel("player") or 60,
        CleanField(spec), role, ilvl, rank, CleanField(note or ""), blob, joinMode)
    end
  end

  -- Send right away if channel is already up, and again after channel join settles.
  if ns.GetSessionChannelNumber() > 0 or (dir and dir.host) then SendJoinPacket() end
  C_Timer.After(0.8, SendJoinPacket)

  -- If no host answers a typed Session ID within 3s and user wanted to join as party, initialize this ID as Party 1.
  pendingJoinTimer = C_Timer.NewTimer(3.2, function()
    pendingJoinTimer = nil
    if ns.session and ns.session.id == id and ns.session.pendingJoin and wantParty and not dir then
      ns.session.pendingJoin = false
      ns.session.host = ns.me
      ns.session.mySlot = 1
      ns.session.parties[1] = { leader = ns.me, members = {}, bmNpc = "", bmBg = "", pingMs = ns.WorldLatencyMs(), updatedAt = GetTime() }
      ns.ReportOwnParty(true)
      BroadcastSessionHeader()
      ns.Print(("No running session %s found. Started it as Party 1. Share the ID for Party 2 and Party 3 to join."):format(id))
      ns.Refresh()
    end
  end)

  if ns.SelectTab then ns.SelectTab(2) end
  ns.Refresh()
end

function ns.ApplyToSession(sessionId, mode, note)
  if not ns.directory[sessionId] then return end
  ns.JoinSessionById(sessionId, false, note, mode)
end

-- Lets a player already viewing a session (public or private) hop onto its bench without leaving.
function ns.JoinCurrentBench(note)
  local S = ns.session
  if not S or S.mySlot then return end
  local spec, role, ilvl, rank = ns.GetMySpec(), ns.GetMyRole(), ns.GetMyItemLevel(), ns.GetMyPvPRank()
  local cleanNote = CleanField(note or "")
  ns.SendSession("JR", "JR", S.id, "0", ns.class or "", UnitLevel("player") or 60,
    CleanField(spec), role, ilvl, rank, cleanNote, "", "bench")
  if S.host and S.host ~= ns.me then
    ns.WhisperUrgent(S.host, "JR", S.id, "0", ns.class or "", UnitLevel("player") or 60,
      CleanField(spec), role, ilvl, rank, cleanNote, "", "bench")
  end
  ns.Print(("Joined the bench for %s."):format(S.id))
  ns.Refresh()
end

function ns.LeaveSession(silent)
  local S = ns.session
  if not S then return end
  StopSessionTimers()
  if ns.ResetSyncState then ns.ResetSyncState() end

  if ns.IsPartyLeaderInSession() then
    ns.SendSession(nil, "PL", S.id, S.mySlot)
    for _, partner in ipairs(ns.PartnerLeaders()) do
      ns.WhisperUrgent(partner.leader, "PL", S.id, S.mySlot)
    end
    if ns.IsSessionHost() then
      ns.SendLobby("SD:" .. S.id, "SD", S.id)
      ns.directory[S.id] = nil
    end
  else
    ns.SendSession(nil, "AW", S.id)
    if S.host and S.host ~= ns.me then
      ns.Whisper(S.host, "AW", S.id)
    end
  end

  ns.LeaveSessionChannel()
  ns.session = nil
  wipe(readyChecks)
  pendingKick = nil
  wipe(pendingSuggestions)
  SaveSessionState()
  if not silent then
    ns.Print(("Left session %s."):format(S.id))
  end
  if ns.SelectTab then ns.SelectTab(1) end
  ns.Refresh()
end

-- Session updates by host ----------------------------------------------------------------------------------------

function ns.SetSessionBG(bg)
  local S = ns.session
  if not (S and ns.IsSessionHost()) or not bg then return end
  S.bg = bg
  BroadcastSessionHeader()
  BroadcastDirectory()
  SaveSessionState()
  ns.Refresh()
end

function ns.SetSessionSetup(maxParties)
  local S = ns.session
  if not (S and ns.IsSessionHost()) then return end
  maxParties = (maxParties == 2) and 2 or 3
  if S.maxParties == maxParties then return end
  if maxParties == 2 and S.parties[3] and S.parties[3].leader then
    UIErrorsFrame:AddExternalErrorMessage("Party 3 is occupied. Wait for Party 3 to leave before switching to 2x5.")
    return
  end
  S.maxParties = maxParties
  BroadcastSessionHeader()
  BroadcastDirectory()
  SaveSessionState()
  ns.Refresh()
end

function ns.SetSessionPrivate(isPrivate)
  local S = ns.session
  if not (S and ns.IsSessionHost()) then return end
  S.private = isPrivate == true
  if S.private then
    ns.SendLobby("SD:" .. S.id, "SD", S.id)
    ns.directory[S.id] = nil
  else
    BroadcastDirectory()
  end
  BroadcastSessionHeader()
  SaveSessionState()
  ns.Refresh()
end

function ns.SetSessionLfm(enabled)
  local S = ns.session
  if not (S and ns.IsSessionHost()) then return end
  S.lfm = enabled == true
  BroadcastSessionHeader()
  if not S.private then BroadcastDirectory() end
  SaveSessionState()
  ns.Refresh()
end

function ns.ChangeSessionNeed(role, class, delta)
  local S = ns.session
  if not (S and ns.IsSessionHost()) then return end
  role = (role == "TANK" or role == "HEALER" or role == "DAMAGER" or role == "FC" or role == "ANY") and role or "ANY"
  class = (class and VALID_CLASS_SET[class]) and class or "ANY"
  delta = tonumber(delta) or 0
  if delta == 0 then return end
  S.needs = S.needs or {}
  local found, idx
  for i, e in ipairs(S.needs) do
    if e.role == role and e.class == class then found, idx = e, i; break end
  end
  if found then
    found.count = math.min(15, (found.count or 0) + delta)
    if found.count <= 0 then table.remove(S.needs, idx) end
  elseif delta > 0 then
    if #S.needs >= 8 then
      UIErrorsFrame:AddExternalErrorMessage("You can list up to 8 needed roles or classes.")
      return
    end
    S.needs[#S.needs + 1] = { role = role, class = class, count = math.min(15, delta) }
  end
  if delta > 0 and not S.lfm then S.lfm = true end
  BroadcastSessionHeader()
  if not S.private then BroadcastDirectory() end
  SaveSessionState()
  ns.Refresh()
end

function ns.ClearSessionNeeds()
  local S = ns.session
  if not (S and ns.IsSessionHost()) then return end
  S.needs = {}
  BroadcastSessionHeader()
  if not S.private then BroadcastDirectory() end
  SaveSessionState()
  ns.Refresh()
end

-- Solo LFG Board (broadcast over CPQ lobby channel) --------------------------------------------------------------

local function BroadcastSelfLfg(force)
  local selfLfg = ns.lfgSelf
  if not selfLfg then return end
  local now = GetTime()
  if not force and (now - (selfLfg.lastSent or 0)) < LFG_HEARTBEAT then return end
  local role = selfLfg.role or ns.GetMyRole()
  local spec = ns.GetMySpec()
  local level = UnitLevel("player") or 60
  local ilvl = ns.GetMyItemLevel()
  local rank = ns.GetMyPvPRank()
  local zone = ns.GetMyZone()
  local bgsStr = EncodeBgSet(selfLfg.bgs)
  local note = CleanField((selfLfg.note or ""):sub(1, 32))
  selfLfg.lastSent = now
  ns.lfg[ns.me] = {
    name = ns.me, class = ns.class, level = level, spec = spec, role = role,
    ilvl = ilvl, rank = rank, zone = zone, bgs = next(selfLfg.bgs) and selfLfg.bgs or nil,
    note = note, since = selfLfg.since, expires = now + LFG_EXPIRE, isSelf = true,
  }
  ns.SendLobby("LG:" .. ns.me, "LG", ns.class or "", level, CleanField(spec), role, ilvl, rank,
    CleanField(zone:sub(1, 28)), bgsStr, note)
end

function ns.IsLfgActive()
  return ns.lfgSelf ~= nil and (GetTime() - (ns.lfgSelf.since or 0)) < LFG_MAX_AGE
end

function ns.StartLfg(opts)
  opts = opts or {}
  if ns.group.InGroup() or (ns.session and ns.session.mySlot) then
    UIErrorsFrame:AddExternalErrorMessage("Leave your party before signing up solo in LFG.")
    return false
  end
  local role = opts.role or ns.lfgForm.role or ns.GetMyRole()
  if role ~= "TANK" and role ~= "HEALER" and role ~= "DAMAGER" and role ~= "FC" then
    role = ns.GetMyRole()
  end
  ns.lfgForm.role = role
  if role ~= ns.GetMyRole() then ns.SetMyRole(role) end
  local bgs = {}
  local srcBgs = opts.bgs or ns.lfgForm.bgs or {}
  for bg, on in pairs(srcBgs) do
    if on then bgs[bg] = true end
  end
  local note = strtrim(opts.note ~= nil and opts.note or ns.lfgForm.note or ""):sub(1, 32)
  ns.lfgForm.note = note
  ns.lfgSelf = {
    role = role, bgs = bgs, note = note,
    since = (ns.lfgSelf and ns.lfgSelf.since) or GetTime(),
    lastSent = 0,
  }
  BroadcastSelfLfg(true)
  ns.Print(("Signed up in LFG as %s (%s)."):format(ns.ROLE_NAMES[role] or role, ns.FormatBgSet(bgs)))
  ns.Refresh()
  return true
end

function ns.StopLfg(silent)
  if not ns.lfgSelf then return end
  ns.lfgSelf = nil
  ns.lfg[ns.me] = nil
  ns.SendLobby("LG:" .. ns.me, "LGX")
  if not silent then ns.Print("Removed your LFG listing.") end
  ns.Refresh()
end

function ns.InviteFromLfg(name, targetSlot)
  name = ns.Canonical(name)
  if name == "" or name == ns.me then return end
  if ns.session and ns.session.mySlot then
    if ns.IsPartyLeaderInSession() then
      ns.InviteToSlot(name, targetSlot)
    else
      ns.SuggestInvite(name, targetSlot)
    end
  elseif ns.group.IsLeader() and not ns.group.InRaid() then
    ns.group.Invite(name)
    ns.Print(("Invited %s to your party."):format(ns.Display(name)))
  else
    UIErrorsFrame:AddExternalErrorMessage("Only a party leader can invite players.")
  end
end

function ns.GetLfgPlayers()
  local out = {}
  local now = GetTime()
  local S = ns.session
  for name, entry in pairs(ns.lfg) do
    if (entry.isSelf or (entry.expires or 0) > now) and not (S and ns.FindPlayerSlot(name)) then
      local matches = false
      if S and S.lfm then
        matches = ns.NeedsMatch(S.needs, entry.class, entry.role) and BgSetMatches(entry.bgs, S.bg)
      end
      entry.matchesSession = matches
      out[#out + 1] = entry
    end
  end
  table.sort(out, function(a, b)
    if a.matchesSession ~= b.matchesSession then return a.matchesSession end
    return (a.since or 0) > (b.since or 0)
  end)
  return out
end

-- Cross-party invites, waitlist invites, overflow, and kicks -----------------------------------------------------

function ns.InviteToSlot(name, targetSlot)
  local S = ns.session
  name = ns.Canonical(name)
  if not (S and ns.IsPartyLeaderInSession()) or name == "" or name == ns.me then return end
  targetSlot = targetSlot or S.addTarget or 0

  if targetSlot == 0 then
    local myParty = S.parties[S.mySlot]
    local myCount = myParty and #(myParty.members or {}) or ns.group.Size()
    if myCount < PARTY_SIZE then
      targetSlot = S.mySlot
    else
      targetSlot = ns.FindPartyWithRoom(S.mySlot)
    end
  end

  if not targetSlot then
    UIErrorsFrame:AddExternalErrorMessage("All parties in this session are full.")
    return
  end

  local party = S.parties[targetSlot]
  if not (party and party.leader) then
    UIErrorsFrame:AddExternalErrorMessage(("Party %d has no leader yet."):format(targetSlot))
    return
  end
  if #(party.members or {}) >= PARTY_SIZE then
    local alt = ns.FindPartyWithRoom(targetSlot)
    if alt then
      targetSlot = alt
      party = S.parties[alt]
    else
      UIErrorsFrame:AddExternalErrorMessage(("Party %d is full."):format(targetSlot))
      return
    end
  end

  if targetSlot == S.mySlot then
    ns.group.Invite(name)
    ns.Print(("Invited %s to Party %d."):format(ns.Display(name), targetSlot))
  else
    ns.WhisperUrgent(party.leader, "INV", S.id, name)
    ns.Print(("Asked %s to invite %s into Party %d."):format(ns.Display(party.leader), ns.Display(name), targetSlot))
  end
end

function ns.SuggestInvite(name, targetSlot)
  local S = ns.session
  name = ns.Canonical(name)
  if not (S and S.mySlot) or name == "" or name == ns.me then return end
  if ns.IsPartyLeaderInSession() then
    ns.InviteToSlot(name, targetSlot)
    return
  end
  if ns.FindPlayerSlot(name) then
    UIErrorsFrame:AddExternalErrorMessage(("%s is already in this session."):format(ns.Display(name)))
    return
  end
  targetSlot = targetSlot or S.addTarget or 0
  if targetSlot == 0 then
    local myParty = S.parties[S.mySlot]
    if myParty and myParty.leader and #(myParty.members or {}) < PARTY_SIZE then
      targetSlot = S.mySlot
    else
      targetSlot = ns.FindPartyWithRoom(S.mySlot)
    end
  end
  if not targetSlot then
    UIErrorsFrame:AddExternalErrorMessage("All parties in this session are full.")
    return
  end
  local party = S.parties[targetSlot]
  if not (party and party.leader) then
    UIErrorsFrame:AddExternalErrorMessage(("Party %d has no leader yet."):format(targetSlot))
    return
  end
  if #(party.members or {}) >= PARTY_SIZE then
    local alt = ns.FindPartyWithRoom(targetSlot)
    if alt then
      targetSlot, party = alt, S.parties[alt]
    else
      UIErrorsFrame:AddExternalErrorMessage(("Party %d is full."):format(targetSlot))
      return
    end
  end
  ns.WhisperUrgent(party.leader, "SUG", S.id, name, targetSlot)
  ns.Print(("Suggested %s to %s for Party %d."):format(ns.Display(name), ns.Display(party.leader), targetSlot))
end

local function PruneSuggestions()
  local now = GetTime()
  for i = #pendingSuggestions, 1, -1 do
    local s = pendingSuggestions[i]
    if now - s.at > 45 or ns.FindPlayerSlot(s.target) then
      table.remove(pendingSuggestions, i)
    end
  end
end

function ns.GetPendingSuggestion()
  PruneSuggestions()
  return pendingSuggestions[1]
end

function ns.ConfirmPendingSuggestion()
  PruneSuggestions()
  local sug = table.remove(pendingSuggestions, 1)
  if not sug then return end
  ns.InviteToSlot(sug.target, sug.slot or (ns.session and ns.session.mySlot))
  ns.Refresh()
end

function ns.DismissPendingSuggestion()
  PruneSuggestions()
  table.remove(pendingSuggestions, 1)
  ns.Refresh()
end

function ns.RemoveFromWaitlist(name)
  local S = ns.session
  if not (S and ns.IsPartyLeaderInSession()) then return end
  for i = #S.waitlist, 1, -1 do
    if S.waitlist[i].name == name then
      table.remove(S.waitlist, i)
      BroadcastWaitlist()
      if ns.IsSessionHost() then BroadcastDirectory() end
      ns.Refresh()
      return
    end
  end
end

function ns.KickFromParty(name, slot)
  local S = ns.session
  if not (S and ns.IsPartyLeaderInSession()) or not name or name == ns.me then return end
  slot = slot or ns.FindPlayerSlot(name)
  if not slot then return end
  if slot == S.mySlot then
    ns.group.Uninvite(name)
  else
    local party = S.parties[slot]
    if party and party.leader then
      ns.WhisperUrgent(party.leader, "KICK", S.id, name)
      ns.Print(("Asked %s to remove %s from Party %d."):format(ns.Display(party.leader), ns.Display(name), slot))
    end
  end
end

function ns.ConfirmPendingKick()
  if not pendingKick then return end
  local target = pendingKick.target
  pendingKick = nil
  ns.group.Uninvite(target)
  ns.Refresh()
end

function ns.DismissPendingKick()
  pendingKick = nil
  ns.Refresh()
end

function ns.GetPendingKick()
  if pendingKick and GetTime() - pendingKick.at > 45 then pendingKick = nil end
  return pendingKick
end

-- Ready check & cross-party messaging ----------------------------------------------------------------------------

function ns.StartReadyCheck()
  local S = ns.session
  if not (S and ns.IsPartyLeaderInSession()) then return end
  ns.group.ReadyCheck()
  if GetTime() - lastReadyAsk > READY_ASK_COOLDOWN then
    lastReadyAsk = GetTime()
    ns.SendSession(nil, "K", S.id)
    for _, partner in ipairs(ns.PartnerLeaders()) do
      ns.WhisperUrgent(partner.leader, "K", S.id)
    end
  end
end

function ns.BroadcastPartyMessage(text)
  local S = ns.session
  text = strtrim((text or ""):gsub("\t", " "))
  if not S or text == "" then return end
  if ns.SendSessionChat(text) then return end
  ns.SendSession(nil, "A", S.id, text)
  for _, partner in ipairs(ns.PartnerLeaders()) do
    ns.Whisper(partner.leader, "A", S.id, text)
  end
  if ns.IsPartyLeaderInSession() then ns.SendPartyChat(text) end
end

-- Leader Handover ------------------------------------------------------------------------------------------------

local function CheckLeaderHandover()
  local S = ns.session
  if not S or not S.mySlot then return end
  local party = S.parties[S.mySlot]
  if not party then return end
  if party.leader ~= ns.me and ns.group.IsLeader() and ns.group.InGroup() and not ns.group.InRaid() then
    local oldLeader = party.leader
    party.leader = ns.me
    if S.host == oldLeader then S.host = ns.me end
    ns.SendSession(nil, "TAKE", S.id, S.mySlot, oldLeader or "")
    for _, partner in ipairs(ns.PartnerLeaders()) do
      ns.WhisperUrgent(partner.leader, "TAKE", S.id, S.mySlot, oldLeader or "")
    end
    ns.ReportOwnParty(true)
    if ns.IsSessionHost() then BroadcastSessionHeader() end
    if ns.CalibratePeers then ns.CalibratePeers() end
    ns.Print(("You took over Party %d lead in %s."):format(S.mySlot, S.id))
    ns.Refresh()
  end
end

-- Promote new host if the previous host leaves.
local function ElectNextHost(S)
  if not S then return end
  if S.host then
    for k = 1, S.maxParties do
      if S.parties[k] and S.parties[k].leader == S.host then return end
    end
  end
  for k = 1, S.maxParties do
    if S.parties[k] and S.parties[k].leader then
      S.host = S.parties[k].leader
      if S.host == ns.me then
        BroadcastSessionHeader()
        BroadcastDirectory()
        ns.Print(("You are now the coordinator for session %s."):format(S.id))
      end
      return
    end
  end
end

-- Incoming Addon Message Dispatcher ------------------------------------------------------------------------------

local function UpsertWaitlist(S, entry)
  if ns.FindPlayerSlot(entry.name) then return false end
  entry.lastSeen = GetTime()
  for i, w in ipairs(S.waitlist) do
    if w.name == entry.name then
      w.class, w.level, w.spec, w.role, w.ilvl, w.rank, w.mode, w.note, w.lastSeen =
        entry.class, entry.level, entry.spec, entry.role, entry.ilvl, entry.rank, entry.mode, entry.note, entry.lastSeen
      return false
    end
  end
  S.waitlist[#S.waitlist + 1] = entry
  return true
end

local function OnSessionMessage(distribution, sender, kind, a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p)
  -- Route sync-engine messages directly to Sync.lua first for minimum latency!
  if ns.OnSyncMessage and ns.OnSyncMessage(distribution, sender, kind, a, b, c, d, e, f, g) then
    return
  end

  -- Lobby messages (running sessions directory, LFG board & browser roster previews)
  if kind == "SQ" then
    if ns.session and ns.IsSessionHost() and not ns.session.private then
      C_Timer.After(0.2 + math.random() * 0.9, BroadcastDirectory)
    end
    if ns.lfgSelf then
      C_Timer.After(0.3 + math.random() * 1.1, function() BroadcastSelfLfg(true) end)
    end
    return
  elseif kind == "SL" then
    local id = ns.NormalizeSessionId(a)
    if not id then return end
    local prev = ns.directory[id]
    local isLfm = (o == "1")
    local needs = ns.DecodeNeeds(p)
    local entry = {
      id = id,
      bg = ns.Plain(b),
      maxParties = tonumber(c) == 2 and 2 or 3,
      partyCount = tonumber(d) or 1,
      playerCount = tonumber(e) or 1,
      tanks = tonumber(f) or 0,
      healers = tonumber(g) or 0,
      dps = tonumber(h) or 0,
      waitCount = tonumber(i) or 0,
      host = ns.Canonical(j ~= "" and j or sender),
      hostClass = k ~= "" and k or nil,
      status = (l == "queued" or l == "inbg" or l == "queueing") and l or "forming",
      note = ns.Plain(m),
      version = n,
      lfm = isLfm,
      needs = needs,
      expires = GetTime() + SESSION_EXPIRE,
      parties = prev and prev.parties or nil,
      rosterAt = prev and prev.rosterAt or nil,
    }
    ns.directory[id] = entry
    -- Notify solo LFG player once per 5 minutes when an LFM session matches their role and battleground.
    if ns.lfgSelf and isLfm and entry.status ~= "inbg" and entry.host ~= ns.me
      and BgSetMatches(ns.lfgSelf.bgs, entry.bg) and ns.NeedsMatch(needs, ns.class, ns.lfgSelf.role) then
      local key = "SL:" .. id
      if not matchNoticedAt[key] or (GetTime() - matchNoticedAt[key]) > MATCH_NOTICE_COOLDOWN then
        matchNoticedAt[key] = GetTime()
        local needText = ns.FormatNeedsText(needs, false, false, 3)
        ns.Print(("%s's %s session is LFM%s. Check the Sessions tab."):format(
          ns.Display(entry.host), entry.bg, needText ~= "" and (" (" .. needText .. ")") or ""))
        PlaySound(SOUND_APPLICANT)
      end
    end
    ns.CheckVersion(n)
    ns.Refresh()
    return
  elseif kind == "LG" then
    local now = GetTime()
    local role = (d == "TANK" or d == "HEALER" or d == "DAMAGER" or d == "FC") and d or "DAMAGER"
    local prev = ns.lfg[sender]
    local entry = {
      name = sender,
      class = a ~= "" and a or nil,
      level = tonumber(b) or 0,
      spec = ns.Plain(c),
      role = role,
      ilvl = tonumber(e) or 0,
      rank = tonumber(f) or 0,
      zone = ns.Plain(g),
      bgs = DecodeBgSet(h),
      note = ns.Plain(i),
      since = prev and prev.since or now,
      expires = now + LFG_EXPIRE,
    }
    ns.lfg[sender] = entry
    local S = ns.session
    if S and S.lfm and ns.IsPartyLeaderInSession() and not ns.FindPlayerSlot(sender)
      and BgSetMatches(entry.bgs, S.bg) and ns.NeedsMatch(S.needs, entry.class, entry.role) then
      local key = "LG:" .. sender
      if not matchNoticedAt[key] or (now - matchNoticedAt[key]) > MATCH_NOTICE_COOLDOWN then
        matchNoticedAt[key] = now
        local ilvlStr = entry.ilvl > 0 and (", iLvl " .. entry.ilvl) or ""
        ns.Print(("%s (%s%s) signed up in LFG and matches your session needs."):format(
          ns.Display(sender), ns.ROLE_NAMES[role] or role, ilvlStr))
        PlaySound(SOUND_APPLICANT)
      end
    end
    ns.Refresh()
    return
  elseif kind == "LGX" then
    if ns.lfg[sender] then
      ns.lfg[sender] = nil
      ns.Refresh()
    end
    return
  elseif kind == "SD" then
    local id = ns.NormalizeSessionId(a)
    if id and ns.directory[id] then
      ns.directory[id] = nil
      ns.Refresh()
    end
    return
  elseif kind == "SRD" then
    local S = ns.session
    if not (S and ns.IsSessionHost() and not S.private and ns.NormalizeSessionId(a) == S.id) then return end
    for slot = 1, S.maxParties do
      local p = S.parties[slot]
      if p and p.leader then
        ns.WhisperLatest("SDET:" .. slot, sender, "SDET", S.id, slot, p.leader, EncodeRoster(p.members or {}))
      else
        ns.WhisperLatest("SDET:" .. slot, sender, "SDET", S.id, slot, "", "")
      end
    end
    return
  elseif kind == "SDET" then
    local id = ns.NormalizeSessionId(a)
    local slot = tonumber(b)
    local entry = id and ns.directory[id]
    if not (entry and slot and slot >= 1 and slot <= 3) then return end
    entry.parties = entry.parties or {}
    if c and c ~= "" then
      entry.parties[slot] = { leader = ns.Canonical(c), members = DecodeRoster(d) }
    else
      entry.parties[slot] = nil
    end
    entry.rosterAt = GetTime()
    ns.Refresh()
    return
  elseif kind == "SM" and (distribution == "PARTY" or distribution == "RAID") then
    -- Own party leader synced us into their session automatically!
    local id = ns.NormalizeSessionId(a)
    local slot = tonumber(d)
    if not (id and slot) then return end
    if ns.session and ns.session.id == id then
      if ns.lfgSelf then ns.StopLfg(true) end
      ns.session.pendingJoin = false
      ns.session.mySlot = slot
      ns.session.bg = b ~= "" and b or ns.session.bg
      ns.session.maxParties = tonumber(c) == 2 and 2 or 3
      ns.session.host = f ~= "" and ns.Canonical(f) or ns.session.host
      ns.SendOwnPartyAddon("MP", id, ns.WorldLatencyMs())
      SaveSessionState()
      ns.Refresh()
      return
    end
    if ns.lfgSelf then ns.StopLfg(true) end
    local S = NewSessionObject(id, {
      host = f ~= "" and ns.Canonical(f) or sender,
      bg = b ~= "" and b or nil,
      maxParties = tonumber(c) == 2 and 2 or 3,
      mySlot = slot,
    })
    ns.session = S
    ns.JoinSessionChannel(id)
    StartSessionLoops()
    SaveSessionState()
    ns.SendOwnPartyAddon("MP", id, ns.WorldLatencyMs())
    ns.Print(("Joined your party's session %s. Session chat: %s."):format(id, S.channel))
    if ns.SelectTab then ns.SelectTab(2) end
    ns.Refresh()
    return
  elseif kind == "MP" and (distribution == "PARTY" or distribution == "RAID") then
    local ms = tonumber(b) or 0
    if ms > 0 then
      memberPings[sender] = { ms = ms, at = GetTime() }
      if ns.session and ns.IsPartyLeaderInSession() then ns.ReportOwnParty() end
    end
    return
  end

  local S = ns.session
  if not S or ns.NormalizeSessionId(a) ~= S.id then return end

  if kind == "SR" then
    if ns.IsSessionHost() then
      BroadcastSessionHeader(sender)
      BroadcastWaitlist(sender)
    end
    if ns.IsPartyLeaderInSession() then
      local p = S.parties[S.mySlot]
      if p then
        ns.WhisperLatest("PR:" .. S.mySlot, sender, "PR", S.id, S.mySlot, p.leader,
          p.inRaid and "1" or "0", p.bmNpc or "", p.bmBg or "", p.pingMs or 0, EncodeRoster(p.members or {}, readyChecks))
      end
    end
  elseif kind == "JR" then
    -- Only host assigns new party slots and accepts applicants; every leader responds if host is absent.
    if not ns.IsSessionHost() then return end
    local wantParty = (b == "1")
    local openSlot = wantParty and ns.FindOpenPartySlot() or nil
    if openSlot then
      local roster = DecodeRoster(j)
      if #roster == 0 then
        roster[1] = {
          name = sender, class = c ~= "" and c or nil, level = tonumber(d) or 60,
          spec = e or "", role = (f ~= "" and f or "DAMAGER"), ilvl = tonumber(g) or 0,
          rank = tonumber(h) or 0, online = true, afk = false, deserterUntil = 0,
        }
      end
      S.parties[openSlot] = {
        leader = sender, members = roster, bmNpc = "", bmBg = "", pingMs = 0, updatedAt = GetTime(),
      }
      BroadcastSessionHeader()
      for kSlot = 1, S.maxParties do
        local p = S.parties[kSlot]
        if p and p.leader then
          ns.WhisperLatest("PR:" .. kSlot, sender, "PR", S.id, kSlot, p.leader,
            p.inRaid and "1" or "0", p.bmNpc or "", p.bmBg or "", p.pingMs or 0, EncodeRoster(p.members or {}))
        end
      end
      BroadcastWaitlist(sender)
      BroadcastDirectory()
      if ns.CalibratePeers then ns.CalibratePeers() end
      ns.Print(("%s joined as Party %d leader."):format(ns.Display(sender), openSlot))
    else
      local reqMode = (k == "bench" or k == "waitlist") and "bench" or (k == "apply" and "apply")
        or (wantParty and "bench" or "apply")
      local isNew = UpsertWaitlist(S, {
        name = sender, class = c ~= "" and c or nil, level = tonumber(d) or 60,
        spec = e or "", role = (f ~= "" and f or "DAMAGER"), ilvl = tonumber(g) or 0,
        rank = tonumber(h) or 0, mode = reqMode,
        since = GetTime(), note = ns.Plain(i),
      })
      BroadcastSessionHeader(sender)
      for kSlot = 1, S.maxParties do
        local p = S.parties[kSlot]
        if p and p.leader then
          ns.WhisperLatest("PR:" .. kSlot, sender, "PR", S.id, kSlot, p.leader,
            p.inRaid and "1" or "0", p.bmNpc or "", p.bmBg or "", p.pingMs or 0, EncodeRoster(p.members or {}))
        end
      end
      BroadcastWaitlist()
      BroadcastDirectory()
      if isNew then
        local verb = reqMode == "bench" and "joined the bench" or "applied"
        ns.Print(("%s %s (%s %s)."):format(
          ns.Display(sender), verb, ns.ShortSpec(e), ns.ClassName(c)))
        PlaySound(SOUND_APPLICANT)
      end
    end
    ns.Refresh()
  elseif kind == "AP" then
    if not ns.IsSessionHost() then return end
    local isNew = UpsertWaitlist(S, {
      name = sender, class = c ~= "" and c or nil, level = tonumber(d) or 60,
      spec = e or "", role = (f ~= "" and f or "DAMAGER"), ilvl = tonumber(g) or 0,
      rank = tonumber(h) or 0, mode = (b == "bench" or b == "waitlist") and "bench" or "apply",
      since = GetTime(), note = ns.Plain(i),
    })
    BroadcastSessionHeader(sender)
    BroadcastWaitlist()
    BroadcastDirectory()
    if isNew then
      ns.Print(("%s applied to %s (%s %s)."):format(ns.Display(sender), S.id, ns.ShortSpec(e), ns.ClassName(c)))
      PlaySound(SOUND_APPLICANT)
    end
    ns.Refresh()
  elseif kind == "AW" then
    if not ns.IsSessionHost() then return end
    for idx = #S.waitlist, 1, -1 do
      if S.waitlist[idx].name == sender then
        table.remove(S.waitlist, idx)
        BroadcastWaitlist()
        BroadcastDirectory()
        ns.Refresh()
        return
      end
    end
  elseif kind == "WHB" then
    if not ns.IsSessionHost() then return end
    for _, w in ipairs(S.waitlist) do
      if w.name == sender then
        w.lastSeen = GetTime()
        return
      end
    end
  elseif kind == "SS" then
    if pendingJoinTimer then pendingJoinTimer:Cancel(); pendingJoinTimer = nil end
    S.pendingJoin = false
    S.host = ns.Canonical(b)
    S.bg = ns.Plain(c)
    S.maxParties = tonumber(d) == 2 and 2 or 3
    S.private = (e == "1")
    S.note = ns.Plain(f)
    if j ~= nil then S.lfm = (j == "1") end
    if k ~= nil then S.needs = ns.DecodeNeeds(k) end
    local leaders = { g, h, i }
    local wasMySlot = S.mySlot
    S.mySlot = nil
    for slot = 1, S.maxParties do
      local ldr = leaders[slot] and leaders[slot] ~= "" and ns.Canonical(leaders[slot]) or nil
      if ldr then
        S.parties[slot] = S.parties[slot] or { members = {} }
        S.parties[slot].leader = ldr
        if ldr == ns.me then S.mySlot = slot end
      else
        S.parties[slot] = nil
      end
    end
    if not S.mySlot then
      local foundSlot = ns.FindPlayerSlot(ns.me)
      if foundSlot then S.mySlot = foundSlot end
    end
    if S.mySlot and ns.lfgSelf then ns.StopLfg(true) end
    if S.mySlot and S.mySlot ~= wasMySlot and ns.IsPartyLeaderInSession() then
      ns.QueuePartyInspects()
      ns.ReportOwnParty(true)
      if ns.group.InGroup() then ns.ShareChannelToParty() end
      if ns.CalibratePeers then ns.CalibratePeers() end
    end
    SaveSessionState()
    ns.Refresh()
  elseif kind == "PR" then
    local slot = tonumber(b)
    if not (slot and slot >= 1 and slot <= 3) then return end
    local ldr = ns.Canonical(c)
    local prev = S.parties[slot]
    local p = prev or {}
    p.leader = ldr
    p.inRaid = (d == "1")
    p.bmNpc = e or ""
    p.bmBg = f or ""
    p.pingMs = tonumber(g) or 0
    p.members = DecodeRoster(h)
    p.updatedAt = GetTime()
    S.parties[slot] = p
    if p.bmNpc ~= "" and p.bmBg ~= "" and ns.db then
      ns.db.battlemasters[p.bmNpc] = p.bmBg
    end
    for _, mem in ipairs(p.members) do
      if mem.name == ns.me then S.mySlot = slot end
    end
    ns.Refresh()
  elseif kind == "WL" then
    S.waitlist = DecodeWaitlist(b)
    ns.Refresh()
  elseif kind == "PL" then
    local slot = tonumber(b)
    if slot and S.parties[slot] and S.parties[slot].leader == sender then
      S.parties[slot] = nil
      if S.mySlot == slot and not ns.IsPartyLeaderInSession() then
        -- Own party leader left the session: leave the session and its chat channel.
        ns.LeaveSession()
        return
      end
      ns.Print(("%s left Party %d."):format(ns.Display(sender), slot))
      ElectNextHost(S)
      if ns.IsSessionHost() then
        BroadcastSessionHeader()
        BroadcastDirectory()
      end
      ns.Refresh()
    end
  elseif kind == "TAKE" then
    local slot = tonumber(b)
    local oldLeader = ns.Canonical(c or "")
    if slot and S.parties[slot] then
      S.parties[slot].leader = sender
      if S.host == oldLeader then S.host = sender end
      if S.mySlot == slot and sender ~= ns.me and not ns.group.InGroup() then
        -- Previous party leader left the party and a teammate took over: leave the session and its chat channel.
        ns.LeaveSession()
        return
      end
      ns.Print(("%s took over Party %d lead."):format(ns.Display(sender), slot))
      if ns.CalibratePeers then ns.CalibratePeers() end
      ns.Refresh()
    end
  elseif kind == "INV" then
    if not ns.IsPartyLeaderInSession() then return end
    local target = ns.Canonical(b)
    if target ~= "" and ns.group.Size() < PARTY_SIZE then
      ns.group.Invite(target)
      ns.Print(("Invited %s into Party %d (requested by %s)."):format(ns.Display(target), S.mySlot, ns.Display(sender)))
    else
      local alt = ns.FindPartyWithRoom(S.mySlot)
      if alt and S.parties[alt] and S.parties[alt].leader ~= sender then
        ns.WhisperUrgent(S.parties[alt].leader, "INV", S.id, target)
      end
    end
  elseif kind == "SUG" then
    if not ns.IsPartyLeaderInSession() then return end
    if not ns.FindPlayerSlot(sender) then return end
    local target = ns.Canonical(b)
    local slot = tonumber(c) or S.mySlot
    if target ~= "" and target ~= ns.me and not ns.FindPlayerSlot(target) then
      PruneSuggestions()
      for _, existing in ipairs(pendingSuggestions) do
        if existing.target == target then return end
      end
      pendingSuggestions[#pendingSuggestions + 1] = { from = sender, target = target, slot = slot, at = GetTime() }
      ns.Print(("%s suggests inviting %s to Party %d. Confirm in the window."):format(
        ns.Display(sender), ns.Display(target), slot))
      PlaySound(SOUND_APPLICANT)
      ns.Refresh()
    end
  elseif kind == "KICK" then
    if not ns.IsPartyLeaderInSession() then return end
    local target = ns.Canonical(b)
    if target ~= "" then
      pendingKick = { from = sender, target = target, at = GetTime() }
      ns.Print(("%s asked to remove %s from Party %d. Confirm in the window."):format(
        ns.Display(sender), ns.Display(target), S.mySlot))
      PlaySound(SOUNDKIT.RAID_WARNING)
      ns.Refresh()
    end
  elseif kind == "K" then
    if ns.IsPartyLeaderInSession() then
      ns.Alert(("%s started a ready check. Press Ready Check for Party %d."):format(
        ns.Display(sender), S.mySlot), YELLOW_FONT_COLOR)
      PlaySound(SOUNDKIT.READY_CHECK)
    end
  elseif kind == "A" then
    if ns.IsPartyLeaderInSession() and b and b ~= "" then
      ns.SendPartyChat(("%s: %s"):format(ns.Display(sender), ns.Plain(b)))
    end
  end
end

ns.OnAddonMessage = OnSessionMessage

function ns.OnLobbyReady()
  ns.SendLobby("SQ", "SQ")
  if ns.lfgSelf then BroadcastSelfLfg(true) end
end

function ns.OnSessionChannelReady()
  if not ns.session then return end
  if ns.IsPartyLeaderInSession() then
    ns.ReportOwnParty(true)
    if ns.IsSessionHost() then
      BroadcastSessionHeader()
      BroadcastWaitlist()
    end
  else
    ns.SendSession("SR", "SR", ns.session.id)
  end
end

function ns.OnSelfProfileChanged()
  if ns.session and ns.IsPartyLeaderInSession() then
    ns.ReportOwnParty()
  end
  if ns.lfgSelf then
    ns.lfgSelf.role = ns.GetMyRole()
    ns.lfgForm.role = ns.lfgSelf.role
    BroadcastSelfLfg(true)
  end
end

function ns.OnInspectUpdated()
  if ns.session and ns.IsPartyLeaderInSession() then
    ns.ReportOwnParty()
  end
end

function ns.RestoreSavedSession()
  local saved = ns.db and ns.db.savedSession
  if not saved or not saved.id then return end
  if GetServerTime() - (saved.savedAt or 0) > RELOAD_TTL then
    ns.db.savedSession = nil
    return
  end
  if saved.mySlot and saved.host ~= ns.me and not ns.group.InGroup() then
    ns.db.savedSession = nil
    return
  end
  if saved.host == ns.me and ns.group.IsLeader() and not ns.group.InRaid() then
    ns.CreateSession({
      id = saved.id, bg = saved.bg, maxParties = saved.maxParties,
      private = saved.private, lfm = saved.lfm, needs = saved.needs, note = saved.note,
    })
  else
    ns.JoinSessionById(saved.id, ns.group.IsLeader() and not ns.group.InRaid(), saved.note)
  end
end

-- Battleground head count ----------------------------------------------------------------------------------------

local function InstanceRosterSet()
  local set = {}
  if IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
    local n = GetNumGroupMembers(LE_PARTY_CATEGORY_INSTANCE)
    local raid = IsInRaid(LE_PARTY_CATEGORY_INSTANCE)
    for i = 1, n do
      local unit = raid and ("raid" .. i) or (i == n and "player" or ("party" .. i))
      local full = ns.FullName(UnitName(unit))
      if full then set[full] = true end
    end
    return set
  end
  local _, fallback = ns.group.Roster()
  return fallback
end

local function CountInside(final)
  local S = ns.session
  if not (S and S.inBattle) or S.insideSummary then return end
  local set = InstanceRosterSet()
  local here, total = 0, 0
  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.members then
      for _, m in ipairs(p.members) do
        total = total + 1
        if set[m.name] then here = here + 1 end
      end
    end
  end
  if total == 0 then return end
  if here == total then
    S.insideSummary = ("All %d of %d players made it in."):format(here, total)
    ns.Alert(S.insideSummary, GREEN_FONT_COLOR)
    PlaySound(SOUNDKIT.READY_CHECK)
  elseif final then
    S.insideSummary = ("%d of %d players made it in. Leaving gives Deserter."):format(here, total)
    ns.Alert(S.insideSummary, YELLOW_FONT_COLOR)
    PlaySound(SOUNDKIT.RAID_WARNING)
  end
  ns.Refresh()
end

-- Overflow hook on Blizzard's InviteUnit -------------------------------------------------------------------------

local forwardingInvite = false
hooksecurefunc(C_PartyInfo, "InviteUnit", function(name)
  if forwardingInvite then return end
  local S = ns.session
  if not (S and ns.IsPartyLeaderInSession()) then return end
  if ns.group.InRaid() or ns.group.Size() < PARTY_SIZE then return end
  local target = ns.Canonical(name)
  if target == "" or target == ns.me then return end
  local alt = ns.FindPartyWithRoom(S.mySlot)
  if alt and S.parties[alt] and S.parties[alt].leader then
    forwardingInvite = true
    ns.WhisperUrgent(S.parties[alt].leader, "INV", S.id, target)
    ns.Print(("Party %d is full. Forwarded invite for %s to Party %d (%s)."):format(
      S.mySlot, ns.Display(target), alt, ns.Display(S.parties[alt].leader)))
    forwardingInvite = false
  end
end)

-- Events ---------------------------------------------------------------------------------------------------------

local function OnRosterChanged()
  if ns.lfgSelf and ns.group.InGroup() then
    ns.StopLfg(true)
  end
  local S = ns.session
  if S and S.inBattle then return CountInside(false) end
  if not S then return ns.Refresh() end
  CheckLeaderHandover()
  if ns.IsPartyLeaderInSession() then
    ns.QueuePartyInspects()
    ns.ReportOwnParty()
  elseif S.mySlot and not ns.group.InGroup() then
    -- Non-leader left or was removed from their party: leave the session and its chat channel.
    ns.LeaveSession()
    return
  end
  ns.Refresh()
end

local function OnReadyCheckEvent(event)
  local S = ns.session
  if not (S and ns.IsPartyLeaderInSession()) or S.inBattle then return end
  if event == "READY_CHECK" then wipe(readyChecks) end
  for name, status in pairs(ns.group.Answers()) do
    readyChecks[name] = status == "ready" and "r" or status == "notready" and "n" or "w"
  end
  if event == "READY_CHECK_FINISHED" then
    for name, answer in pairs(readyChecks) do
      if answer == "w" then readyChecks[name] = "n" end
    end
  end
  ns.ReportOwnParty()
  ns.Refresh()
end

ns.OnRosterChanged = OnRosterChanged
ns.OnReadyCheckEvent = OnReadyCheckEvent

local events = CreateFrame("Frame")
events:SetScript("OnEvent", function(_, event)
  if event == "GROUP_ROSTER_UPDATE" or event == "PARTY_LEADER_CHANGED" then
    OnRosterChanged()
  elseif event == "PLAYER_FLAGS_CHANGED" or event == "UNIT_AURA" or event == "UNIT_CONNECTION" then
    if ns.session and ns.IsPartyLeaderInSession() then ns.ReportOwnParty() end
  elseif event == "PLAYER_ENTERING_WORLD" then
    local S = ns.session
    if not S then return end
    local inBg = (select(2, IsInInstance()) == "pvp")
    if inBg then
      S.inBattle, S.insideSummary = true, nil
      C_Timer.After(INSIDE_CHECK_DELAY, function() CountInside(true) end)
    elseif S.inBattle then
      S.inBattle, S.insideSummary = false, nil
      if ns.ResetSyncState then ns.ResetSyncState() end
    end
    ns.Refresh()
  elseif event == "ZONE_CHANGED_NEW_AREA" then
    if ns.lfgSelf then
      BroadcastSelfLfg(true)
      ns.Refresh()
    end
  elseif event:find("^READY_CHECK") then
    OnReadyCheckEvent(event)
  end
end)

-- Right-click player menu integration (design.md Menus: MENU_UNIT_* with index 2 insert and pcall secret-name guard)
local MENU_TAGS = { "MENU_UNIT_PLAYER", "MENU_UNIT_PARTY", "MENU_UNIT_RAID_PLAYER", "MENU_UNIT_FRIEND", "MENU_UNIT_TARGET", "MENU_UNIT_FOCUS" }

local function InstallUnitMenus()
  if not (Menu and Menu.ModifyMenu) then return end
  for _, tag in ipairs(MENU_TAGS) do
    Menu.ModifyMenu(tag, function(_, rootDescription, contextData)
      if not (ns.session and ns.session.mySlot and contextData) then return end
      if contextData.unit and UnitExists(contextData.unit) then
        local isPlayer = UnitIsPlayer(contextData.unit)
        if ns.CanAccess(isPlayer) and not isPlayer then return end
      end
      local ok, full = pcall(function()
        if contextData.name and contextData.surname and contextData.surname ~= "" then
          return ns.FullName(contextData.name, contextData.surname)
        elseif contextData.name then
          return ns.Canonical(contextData.name)
        end
      end)
      if ok and (not full or full == "" or full == ns.me) then return end
      local isLeader = ns.IsPartyLeaderInSession()
      local label = isLeader and (ns.title .. ": Invite") or (ns.title .. ": Suggest Invite")
      local btn = MenuUtil.CreateButton(label, function()
        if not ok or not full then return end
        C_Timer.After(0, function()
          local target = ns.session and ns.session.addTarget or 0
          if ns.IsPartyLeaderInSession() then
            ns.InviteToSlot(full, target)
          else
            ns.SuggestInvite(full, target)
          end
        end)
      end)
      if not ok then
        btn:SetEnabled(false)
        btn:SetTooltip(function(tooltip)
          GameTooltip_SetTitle(tooltip, label)
          GameTooltip_AddErrorLine(tooltip, "Player names are hidden inside this instance.")
        end)
      else
        btn:SetTooltip(function(tooltip)
          GameTooltip_SetTitle(tooltip, label)
          GameTooltip_AddNormalLine(tooltip, isLeader
            and "Invites this player into the selected party or forwards overflow to a party with room."
            or "Suggests this player to the selected party leader or the first party with room.")
        end)
      end
      rootDescription:Insert(btn, 2)
      if not contextData.hasMainTitleDivider then
        rootDescription:Insert(MenuUtil.CreateDivider(), 3)
      end
    end)
  end
end

EventUtil.ContinueOnPlayerLogin(function()
  InstallUnitMenus()
  events:RegisterEvent("GROUP_ROSTER_UPDATE")
  events:RegisterEvent("PARTY_LEADER_CHANGED")
  events:RegisterEvent("PLAYER_FLAGS_CHANGED")
  events:RegisterEvent("PLAYER_ENTERING_WORLD")
  events:RegisterEvent("READY_CHECK")
  events:RegisterEvent("READY_CHECK_CONFIRM")
  events:RegisterEvent("READY_CHECK_FINISHED")
  events:RegisterEvent("UNIT_CONNECTION")
  events:RegisterEvent("ZONE_CHANGED_NEW_AREA")
  events:RegisterUnitEvent("UNIT_AURA", "player", "party1", "party2", "party3", "party4")
  C_Timer.NewTicker(30, function()
    local now = GetTime()
    local changed = false
    if ns.lfgSelf then
      if ns.group.InGroup() or (now - (ns.lfgSelf.since or 0)) >= LFG_MAX_AGE then
        ns.StopLfg(true)
      else
        BroadcastSelfLfg(false)
      end
    end
    for name, entry in pairs(ns.lfg) do
      if not entry.isSelf and not entry.isTest and (entry.expires or 0) < now then
        ns.lfg[name] = nil
        changed = true
      end
    end
    for id, entry in pairs(ns.directory) do
      if not entry.isSelf and not entry.isTest and entry.expires and entry.expires < now then
        ns.directory[id] = nil
        changed = true
      end
    end
    if changed then ns.Refresh() end
  end)
end)
