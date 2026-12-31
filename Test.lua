local _, ns = ...

-- Opt-in solo test mode (/cpq test) for verifying the full 2x5 / 3x5 session and battlemaster sync flow alone.
-- Intercepts all outbound addon/chat transport while active so zero test traffic ever reaches real channels or players.

local saved = {}
local active = false
local popOutcome = "yes" -- "yes" or "no" on real queue pop
local mockLeaders = {
  [2] = {
    leader = "Vael-Sunstrider",
    pingMs = 58,
    members = {
      { name = "Vael-Sunstrider", class = "PRIEST", level = 60, spec = "Discipline", role = "HEALER", ilvl = 64, rank = 9, pingMs = 58, online = true, afk = false, deserterUntil = 0 },
      { name = "Bram-Ironhill", class = "WARRIOR", level = 60, spec = "Arms", role = "DAMAGER", ilvl = 66, rank = 10, pingMs = 18, online = true, afk = false, deserterUntil = 0 },
      { name = "Nyla-Swiftwind", class = "HUNTER", level = 60, spec = "Marksmanship", role = "DAMAGER", ilvl = 62, rank = 7, pingMs = 26, online = true, afk = false, deserterUntil = 0 },
      { name = "Oren-Stoneguard", class = "PALADIN", level = 60, spec = "Holy", role = "HEALER", ilvl = 65, rank = 8, pingMs = 31, online = true, afk = false, deserterUntil = 0 },
    },
  },
  [3] = {
    leader = "Kor-Ironforge",
    pingMs = 24,
    members = {
      { name = "Kor-Ironforge", class = "MAGE", level = 60, spec = "Frost", role = "DAMAGER", ilvl = 65, rank = 11, pingMs = 24, online = true, afk = false, deserterUntil = 0 },
      { name = "Sera-Goldshire", class = "DRUID", level = 60, spec = "Restoration", role = "HEALER", ilvl = 63, rank = 6, pingMs = 29, online = true, afk = false, deserterUntil = 0 },
      { name = "Dax-Shadowglen", class = "ROGUE", level = 60, spec = "Subtlety", role = "DAMAGER", ilvl = 64, rank = 9, pingMs = 22, online = true, afk = false, deserterUntil = 0 },
    },
  },
}

local function CloneMembers(list)
  local out = {}
  for i, m in ipairs(list) do
    local copy = {}
    for k, v in pairs(m) do copy[k] = v end
    out[i] = copy
  end
  return out
end

local function MakeMockParty(slot, bg)
  local tpl = mockLeaders[slot]
  if not tpl then return nil end
  return {
    leader = tpl.leader,
    members = CloneMembers(tpl.members),
    inRaid = false,
    bmNpc = "99900" .. slot,
    bmBg = bg or "Warsong Gulch",
    pingMs = tpl.pingMs,
    syncRttMs = 12,
    syncAt = GetTimePreciseSec(),
    updatedAt = GetTime(),
  }
end

local function MockPartners()
  local S = ns.session
  local out = {}
  if not S then return out end
  for k = 2, S.maxParties do
    local p = S.parties[k]
    if p and p.leader and p.leader ~= ns.me then
      out[#out + 1] = { slot = k, leader = p.leader, party = p }
    end
  end
  return out
end

local function SendMockPopVotes(attemptId, myDelta, outcome)
  local S = ns.session
  if not (active and S and ns.attempt and ns.attempt.id == attemptId) then return end
  local isNo = (outcome == "no")
  for _, partner in ipairs(MockPartners()) do
    local delta = isNo and (myDelta + 1.85) or (myDelta + 0.08)
    ns.OnSyncMessage("WHISPER", partner.leader, "POP", S.id, attemptId, tostring(partner.slot), ("%.4f"):format(delta), "60")
    C_Timer.After(0.25, function()
      if active and ns.session and ns.session.id == S.id and ns.attempt and ns.attempt.id == attemptId then
        ns.OnSyncMessage("WHISPER", partner.leader, "V", S.id, attemptId, tostring(partner.slot), isNo and "no" or "yes")
      end
    end)
  end
end

local function HandleIntercepted(target, kind, ...)
  if not active then return end
  local S = ns.session
  local a, b, c, d = ...

  if kind == "PING" and target then
    local seq, t1 = b, c
    C_Timer.After(0.02, function()
      if active and ns.session then
        ns.OnSyncMessage("WHISPER", target, "PONG", a, seq, t1, ("%.6f"):format(GetTimePreciseSec()))
      end
    end)
  elseif kind == "GO" and target then
    local attemptId = b
    for _, partner in ipairs(MockPartners()) do
      if partner.leader == target then
        C_Timer.After(0.15, function()
          if active and ns.session and ns.attempt and ns.attempt.id == attemptId then
            ns.OnSyncMessage("WHISPER", target, "GOA", a, attemptId, tostring(partner.slot), "1")
          end
        end)
      end
    end
  elseif kind == "Q" and target then
    local attemptId, _, deltaStr, mapName = b, c, d, select(5, ...)
    local myDelta = tonumber(deltaStr) or 0
    for _, partner in ipairs(MockPartners()) do
      if partner.leader == target then
        C_Timer.After(0.20, function()
          if active and ns.session and ns.attempt and ns.attempt.id == attemptId then
            ns.OnSyncMessage("WHISPER", target, "Q", a, attemptId, tostring(partner.slot),
              ("%.4f"):format(myDelta + 0.04), mapName or S.bg or "Warsong Gulch", partner.party.bmNpc or "999002")
          end
        end)
      end
    end
  elseif kind == "POP" and target then
    local attemptId, _, deltaStr = b, c, d
    local myDelta = tonumber(deltaStr) or 0
    if not (ns.attempt and ns.attempt._mockPopScheduled) then
      if ns.attempt then ns.attempt._mockPopScheduled = true end
      C_Timer.After(1.4, function()
        SendMockPopVotes(attemptId, myDelta, popOutcome)
      end)
    end
  elseif kind == "K" and S then
    C_Timer.After(0.6, function()
      if not (active and ns.session == S) then return end
      for _, partner in ipairs(MockPartners()) do
        for idx, m in ipairs(partner.party.members or {}) do
          m.ready = idx == 1 and "r" or idx == 2 and "r" or idx == 3 and "w" or "n"
        end
      end
      ns.Refresh()
    end)
  elseif kind == "INV" and target and S then
    ns.Print(("Test mode: %s accepted invite request for %s."):format(ns.Display(target), ns.Display(b)))
  elseif kind == "KICK" and target and S then
    ns.Print(("Test mode: %s received remove request for %s."):format(ns.Display(target), ns.Display(b)))
  end
end

local function InstallInterceptors()
  if next(saved) then return end
  local keys = {
    "WhisperUrgent", "Whisper", "WhisperLatest", "SendLobby", "SendSession",
    "SendOwnPartyAddon", "SendPartyChat", "SendSessionChat",
    "JoinSessionChannel", "LeaveSessionChannel", "OpenOrJoinSessionChannel",
    "ReportOwnParty", "SetSessionBG", "SetSessionSetup",
  }
  for _, k in ipairs(keys) do saved[k] = ns[k] end

  ns.WhisperUrgent = function(target, ...) HandleIntercepted(target, ...) end
  ns.Whisper = function(target, ...) HandleIntercepted(target, ...) end
  ns.WhisperLatest = function(_, target, ...) HandleIntercepted(target, ...) end
  ns.SendLobby = function() end
  ns.SendSession = function(_, ...) HandleIntercepted(nil, ...) end
  ns.SendOwnPartyAddon = function() end
  ns.SendPartyChat = function() end
  ns.SendSessionChat = function(text)
    if strtrim(text or "") ~= "" then ns.Print("Test session chat: " .. strtrim(text)) end
    return true
  end
  ns.JoinSessionChannel = function(id)
    ns.sessionChannel = ns.SessionChannelName(id)
    ns.sessionChannelFull = false
    return ns.sessionChannel
  end
  ns.LeaveSessionChannel = function()
    ns.sessionChannel = nil
    ns.sessionChannelFull = false
  end
  ns.OpenOrJoinSessionChannel = function(sessionId)
    local chan = ns.SessionChannelName(sessionId or (ns.session and ns.session.id))
    if chan then ns.Print(("Test mode: joined session channel %s."):format(chan)) end
    return true
  end
  ns.ReportOwnParty = function(force)
    if active and ns.session then
      local _, openBg = ns.GetLocalBattlemaster()
      if openBg and openBg ~= "" then
        for _, partner in ipairs(MockPartners()) do partner.party.bmBg = openBg end
      end
    end
    return saved.ReportOwnParty(force)
  end
  ns.SetSessionBG = function(bg)
    saved.SetSessionBG(bg)
    if active and ns.session then
      for _, partner in ipairs(MockPartners()) do partner.party.bmBg = bg end
      ns.Refresh()
    end
  end
  ns.SetSessionSetup = function(maxParties)
    saved.SetSessionSetup(maxParties)
    if active and ns.session then
      if ns.session.maxParties == 3 and not ns.session.parties[3] then
        ns.session.parties[3] = MakeMockParty(3, ns.session.bg)
        ns.peers[mockLeaders[3].leader] = { offset = 0, rtt = 0.024, at = GetTimePreciseSec() }
      end
      ns.Refresh()
    end
  end
end

local function RestoreInterceptors()
  for k, v in pairs(saved) do
    ns[k] = v
  end
  wipe(saved)
end

local function SeedTestDirectory(bg)
  local now = GetTime()
  ns.directory["CPQ-frost-falcon-rushing"] = {
    id = "CPQ-frost-falcon-rushing",
    host = "Vael-Sunstrider",
    hostClass = "PRIEST",
    bg = bg,
    maxParties = 2,
    partyCount = 1,
    playerCount = 4,
    tanks = 0, healers = 2, dps = 2, waitCount = 1,
    status = "forming",
    lfm = true,
    needs = {
      { role = "HEALER", class = "ANY", count = 1 },
      { role = "FC", class = "DRUID", count = 1 },
      { role = "DAMAGER", class = "MAGE", count = 1 },
    },
    note = "Discord voice, chill games",
    version = ns.VERSION,
    expires = now + 600,
    parties = { [1] = MakeMockParty(2, bg) },
    rosterAt = now,
    isTest = true,
  }
  ns.directory["CPQ-iron-bear-guarding"] = {
    id = "CPQ-iron-bear-guarding",
    host = "Kor-Ironforge",
    hostClass = "MAGE",
    bg = "Arathi Basin",
    maxParties = 3,
    partyCount = 3,
    playerCount = 15,
    tanks = 1, healers = 4, dps = 10, waitCount = 3,
    status = "queued",
    lfm = false,
    needs = {},
    note = "Full premade, bench open",
    version = ns.VERSION,
    expires = now + 600,
    parties = { [1] = MakeMockParty(2, "Arathi Basin"), [2] = MakeMockParty(3, "Arathi Basin") },
    rosterAt = now,
    isTest = true,
  }
end

local function SeedTestLfg()
  local now = GetTime()
  local entries = {
    {
      name = "Talia-Moonbrook", class = "DRUID", level = 60, spec = "Feral Combat", role = "FC",
      ilvl = 65, rank = 11, zone = "Stormwind City", bgs = { ["Warsong Gulch"] = true, ["Darkspear Islands"] = true },
      note = "Experienced FC, voice ready", since = now - 90, expires = now + 600, isTest = true,
    },
    {
      name = "Aiden-Lightwell", class = "PRIEST", level = 60, spec = "Discipline", role = "HEALER",
      ilvl = 66, rank = 10, zone = "Ironforge", bgs = nil,
      note = "Dispel + PI", since = now - 240, expires = now + 600, isTest = true,
    },
    {
      name = "Garrick-Blackrock", class = "WARRIOR", level = 60, spec = "Protection", role = "TANK",
      ilvl = 64, rank = 8, zone = "Wetlands", bgs = { ["Arathi Basin"] = true },
      note = "Flag defense", since = now - 420, expires = now + 600, isTest = true,
    },
    {
      name = "Soren-Dalaran", class = "MAGE", level = 60, spec = "Frost", role = "DAMAGER",
      ilvl = 63, rank = 9, zone = "Stormwind City", bgs = { ["Warsong Gulch"] = true, ["Arathi Basin"] = true },
      note = "Sheep + peel", since = now - 30, expires = now + 600, isTest = true,
    },
  }
  for _, e in ipairs(entries) do
    ns.lfg[e.name] = e
  end
end

local function StartTest(maxParties)
  maxParties = (maxParties == 3) and 3 or 2
  active = true
  ns.testMode = true
  popOutcome = "yes"
  InstallInterceptors()

  local _, openBg = ns.GetLocalBattlemaster()
  local bg = (openBg and openBg ~= "") and openBg or ns.Battlegrounds()[1]

  SeedTestDirectory(bg)
  SeedTestLfg()
  local S = ns.CreateSession({
    id = "CPQ-test-wolf-running",
    bg = bg,
    maxParties = maxParties,
    private = false,
    lfm = true,
    needs = {
      { role = "HEALER", class = "ANY", count = 1 },
      { role = "FC", class = "DRUID", count = 1 },
    },
    note = "Solo test session",
  })
  if not S then return end

  for slot = 2, maxParties do
    S.parties[slot] = MakeMockParty(slot, bg)
    ns.peers[mockLeaders[slot].leader] = { offset = 0, rtt = 0.024, at = GetTimePreciseSec() }
  end

  local now = GetTime()
  S.waitlist = {
    { name = "Lyra-Moonwell", class = "PRIEST", level = 60, spec = "Discipline", role = "HEALER", ilvl = 65, rank = 10, mode = "apply", since = now - 120, lastSeen = now, note = "Can heal" },
    { name = "Toren-Stormwind", class = "WARRIOR", level = 60, spec = "Arms", role = "DAMAGER", ilvl = 66, rank = 11, mode = "bench", since = now - 420, lastSeen = now, note = "" },
    { name = "Mira-Duskwood", class = "DRUID", level = 60, spec = "Restoration", role = "HEALER", ilvl = 63, rank = 8, mode = "bench", since = now - 180, lastSeen = now, note = "Next game" },
  }

  ns.ReportOwnParty(true)
  ns.Open()
  ns.SelectTab(2)
  ns.Print(("Solo test mode active (%dx5 %s, zero real network traffic). Open any battlemaster and press Start Queue."):format(maxParties, bg))
  ns.Print("Test commands: /cpq test yes, /cpq test no, /cpq test solo, /cpq test suggest, /cpq test kick, /cpq test ready, /cpq test 3, /cpq test off.")
end

local function StopTest()
  if not active then
    ns.Print("Solo test mode is not active.")
    return
  end
  active = false
  ns.testMode = false
  if ns.lfgSelf then ns.StopLfg(true) end
  if ns.session then ns.LeaveSession(true) end
  for id, e in pairs(ns.directory) do
    if e.isTest then ns.directory[id] = nil end
  end
  for name, e in pairs(ns.lfg) do
    if e.isTest then ns.lfg[name] = nil end
  end
  for _, tpl in pairs(mockLeaders) do ns.peers[tpl.leader] = nil end
  RestoreInterceptors()
  if ns.db then ns.db.savedSession = nil end
  ns.Refresh()
  ns.Print("Solo test mode stopped.")
end

function ns.HandleTestCommand(arg)
  arg = strtrim((arg or ""):lower())
  if arg == "off" or arg == "stop" then
    StopTest()
    return
  end
  if not active and ns.member ~= true then
    UIErrorsFrame:AddExternalErrorMessage(("Join the %s community to use test mode."):format(ns.COMMUNITY))
    return
  end
  if arg == "3" or arg == "3x5" then
    StartTest(3)
  elseif arg == "" or arg == "on" or arg == "2" or arg == "2x5" then
    StartTest(2)
  elseif arg == "yes" or arg == "no" then
    if not active then StartTest(2) end
    popOutcome = arg
    ns.Print(("Test pop verdict set to %s."):format(arg:upper()))
    if ns.attempt and ns.session and ns.attempt.c[ns.session.mySlot or 1] then
      SendMockPopVotes(ns.attempt.id, ns.attempt.c[ns.session.mySlot or 1], popOutcome)
    end
  elseif arg == "solo" then
    if not active then StartTest(2) end
    if ns.session then ns.LeaveSession(true) end
    if ns.SelectTab then ns.SelectTab(3) end
    ns.Print("Test mode switched to solo LFG view (zero real network traffic).")
  elseif arg == "suggest" then
    if not active then StartTest(2) end
    if ns.session then
      ns.OnAddonMessage("WHISPER", "Bram-Ironhill", "SUG", ns.session.id, "Kael-Silvermoon", "1")
    end
  elseif arg == "kick" then
    if not active then StartTest(2) end
    if ns.session then
      ns.OnAddonMessage("WHISPER", "Vael-Sunstrider", "KICK", ns.session.id, "Bram-Ironhill")
    end
  elseif arg == "ready" then
    if not active then StartTest(2) end
    if ns.session then
      HandleIntercepted(nil, "K")
      ns.Print("Simulated ready-check responses on partner parties.")
    end
  else
    ns.Print("Usage: /cpq test [2|3|solo|yes|no|suggest|kick|ready|off].")
  end
end
