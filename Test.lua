local _, ns = ...

-- Test mode, to try every step alone with made-up players.
-- * /cpq test: a 15 player premade. Fourteen players ask to join, accept invites, offer to lead, leave the raid for
--   their parties, wait at a battlemaster, answer ready checks and queue on the countdown. /cpq test no makes the
--   last party pop too late, so the attempt ends in NO.
-- * /cpq test sync: a party sync from scratch. The player starts alone. The window's Test Players list offers four
--   players to invite into the player's party and two leaders of ready parties of 5 to add to the sync, and any other
--   name added under Party Sync accepts with a party of its own.
-- Nothing reaches anyone: ns.Send and ns.Whisper stay silent while ns.test is set, chat lines print here, and invites
-- and converting change only the simulated group (Premade.lua's ns.group). With a real battlemaster's window open,
-- the player's own queue is real and the others follow its queue and pop. Without one it is simulated too.

local NAMES = { "Ana", "Bo", "Cyra", "Dax", "Eli", "Fen", "Gwen", "Hal", "Ivy", "Jax", "Kira", "Lux", "Mira", "Nox" }
local SIZE, PARTY = 15, 5
local QUEUE_AFTER, POP_AFTER = 0.3, 5 -- seconds a simulated queue and its pop take

local test -- the running test: { outcome, sync, raid, ticker, next }, or nil
local members, inGroup, pool, answers = {}, {}, {}, {}
local parties = {} -- made-up party leader -> { states, npc, ready }
-- The sync test's players: four alone, then two leaders, each with the four players of their ready party.
local SOLOS = { "Ana", "Bo", "Cyra", "Dax" }
local LEADERS = { Eli = { "Gwen", "Hal", "Ivy", "Jax" }, Fen = { "Kira", "Lux", "Mira", "Nox" } }
local LEADER_ORDER = { "Eli", "Fen" }

local function Name(first, surname)
  return first .. "-" .. (surname or "Test")
end

local function Class(i)
  return CLASS_SORT_ORDER[(i - 1) % #CLASS_SORT_ORDER + 1]
end

-- Runs later, unless the test ended or restarted in between.
local function Later(seconds, run)
  local current = test
  C_Timer.After(seconds, function()
    if test == current then run() end
  end)
end

-- A made-up player's message on the premade's channel.
local function From(name, kind, ...)
  ns.OnPremadeMessage(kind, name, ns.premade and ns.premade.id or ns.me, ...)
end

-- A made-up party leader's report, as ReportParty sends it.
local function Report(leader)
  local premade, party = ns.premade, parties[leader]
  if not (premade and premade.plan and party) then return end
  for k, planned in ipairs(premade.plan) do
    if planned[1] == leader then
      return From(leader, "R", k, "0", party.npc, table.concat(party.states), party.ready)
    end
  end
end

-- A made-up party reaches a battlemaster a few seconds after it is complete.
local function ToBattlemaster(leader, seconds)
  Later(seconds, function()
    parties[leader].npc = "0"
    Report(leader)
  end)
end

local function Remove(name)
  for i, member in ipairs(members) do
    if member.name == name then return table.remove(members, i) end
  end
end

-- The simulated group: the player leads it, and invites are accepted half a second later.
local group = {
  Roster = function()
    wipe(inGroup)
    for _, member in ipairs(members) do inGroup[member.name] = true end
    return members, inGroup, ns.me
  end,
  Size = function() return #members end,
  InRaid = function() return test.raid end,
  InGroup = function() return #members > 1 end,
  IsLeader = function() return true end,
  Invite = function(name)
    Later(0.5, function()
      if not pool[name] or inGroup[name] then return end
      members[#members + 1], inGroup[name] = pool[name], true
      test.raid = test.raid or #members > PARTY
      ns.GroupChanged()
      ns.Refresh()
      if #members == SIZE then
        Later(1.5, function() From(members[7].name, "V", "1") end)
        Later(3, function() From(members[12].name, "V", "1") end)
      end
    end)
  end,
  Leave = function() end,
  ToParty = function()
    test.raid = false
    ns.GroupChanged()
  end,
  -- Every player answers ready within a few seconds, and the other leaders answer the ask with their own checks.
  ReadyCheck = function()
    wipe(answers)
    for _, member in ipairs(members) do answers[member.name] = member.name == ns.me and "ready" or "waiting" end
    ns.ReadyCheckChanged("READY_CHECK")
    for i, member in ipairs(members) do
      Later(0.5 * i, function()
        answers[member.name] = "ready"
        ns.ReadyCheckChanged("READY_CHECK_CONFIRM")
      end)
    end
    Later(0.5 * #members + 1, function() ns.ReadyCheckChanged("READY_CHECK_FINISHED") end)
    Later(2, function()
      for leader, party in pairs(parties) do
        party.ready = ("r"):rep(#party.states)
        Report(leader)
      end
    end)
  end,
  Answers = function() return answers end,
  Chat = function(text, chatType) ns.Print(("%s chat: %s"):format(chatType == "RAID" and RAID or PARTY, text)) end,
}

-- After the split, each other party's players leave the raid one by one and join their leader, who then reports
-- from a battlemaster. Every made-up player also reports an item level.
local function OnSplit()
  local plan = ns.premade.plan
  for k = 2, #plan do
    local leader = plan[k][1]
    parties[leader] = { states = { "+", "-", "-", "-", "-" }, npc = "", ready = ("?"):rep(PARTY) }
    Report(leader)
    for i, name in ipairs(plan[k]) do
      From(name, "X", 0, 58 + (i + k) % 6)
      local leaves = 1 + 0.6 * ((k - 2) * PARTY + i)
      Later(leaves, function()
        Remove(name)
        ns.GroupChanged()
      end)
      Later(leaves + 0.5, function()
        parties[leader].states[i] = "+"
        Report(leader)
      end)
    end
    ToBattlemaster(leader, 1 + 0.6 * (k - 1) * PARTY + 3)
  end
  for i = 2, #plan[1] do From(plan[1][i], "X", 0, 60 + i) end
end

-- A party sync invite: the leader accepts with a party of five a moment later, the test's own leaders with their
-- listed players, any other name with made-up ones.
local function OnAddLeader(name)
  name = ns.Canonical(strtrim(name or ""))
  if not (test.sync and ns.premade and ns.premade.invited[name]) then return end
  Later(1.5, function()
    local own = LEADERS[name:match("^(.-)%-Test$") or ""]
    local list = { ("%s:%s:60"):format(name, Class(test.next)) }
    for i = 1, PARTY - 1 do
      test.next = test.next % #NAMES + 1
      local member = own and Name(own[i]) or Name(NAMES[test.next], "Sync")
      list[#list + 1] = ("%s:%s:60"):format(member, Class(test.next))
    end
    parties[name] = { states = { "+", "+", "+", "+", "+" }, npc = "", ready = ("?"):rep(PARTY) }
    From(name, "M", table.concat(list, ","))
    for i, entry in ipairs(list) do From(entry:match("^[^:]+"), "X", 0, 58 + i) end
    Report(name)
    ToBattlemaster(name, 3)
  end)
end

-- The sync test's players as the window lists them, each with the button a real player would use instead: Blizzard's
-- invite for a player alone, the Party Sync box for a party leader.
local listed = {}
function ns.TestPlayers()
  if not (test and test.sync) then return nil end
  wipe(listed)
  local premade = ns.premade
  local _, set = group.Roster()
  for i, first in ipairs(SOLOS) do
    local name = Name(first)
    listed[#listed + 1] = { name = name, class = pool[name].class, note = set[name] and "In your party" or "Alone",
      button = {
        label = "Invite", run = ns.Invite, data = name, enabled = not set[name] and #members < PARTY,
        reason = set[name] and "They are in your party." or "Your party is full.",
        tip = "Invites them into your party, as Blizzard's invite does. Here they accept at once.",
      } }
  end
  for i, first in ipairs(LEADER_ORDER) do
    local name = Name(first)
    local synced = premade and premade.parties and premade.parties[name]
    local invited = premade and premade.invited[name]
    listed[#listed + 1] = { name = name, class = Class(PARTY + i), leads = true,
      note = synced and "In your party sync" or invited and "Invited" or "Leads a party of 5", button = {
        label = "Add Party", run = ns.AddLeader, data = name, enabled = not (synced or invited) and ns.CanAddLeader(),
        reason = (synced or invited) and "Their party is in your party sync." or "Your party sync is full or queueing.",
        tip = "Adds their party to your party sync, as typing their name under Party Sync does.",
      } }
  end
  return listed
end

-- The others follow the player's queue within a fraction of a second, and its pop the same way, but for NO the last
-- party pops after POP_WAIT has run out.
local followed, followedGo = {}, nil -- party -> "queued" or "popped" in the attempt followedGo
local function Tick()
  local premade = ns.premade
  local go, mine = premade and premade.go, premade and premade.mine
  if not (go and mine) then return end
  if go ~= followedGo then
    wipe(followed)
    followedGo = go
  end
  for k = 1, #premade.plan do
    local leader = premade.plan[k][1]
    if k ~= mine and go.q[mine] and not followed[k] then
      followed[k] = "queued"
      Later(0.1 * k, function()
        if premade.go ~= go then return end
        From(leader, "S", k, "Q", ("%.2f"):format(go.q[mine] + 0.1 * k), go.maps[mine] or premade.bg or "", "0")
      end)
    end
    if k ~= mine and go.c[mine] and followed[k] == "queued" then
      followed[k] = "popped"
      local late = test.outcome == "no" and k == #premade.plan and 6 or 0.2 * k
      Later(late, function()
        if premade.go == go then From(leader, "S", k, "C", ("%.2f"):format(go.c[mine] + late)) end
      end)
    end
  end
end

-- The player's own queue and pop, when no real battlemaster's window is open.
function ns.TestQueue(go)
  local premade = ns.premade
  Later(QUEUE_AFTER, function()
    if premade.go ~= go then return end
    From(ns.me, "S", premade.mine, "Q", ("%.2f"):format(GetTime() - go.zero), premade.bg or "", "0")
    Later(POP_AFTER, function()
      if premade.go == go then From(ns.me, "S", premade.mine, "C", ("%.2f"):format(GetTime() - go.zero)) end
    end)
  end)
end

function ns.StartTest(mode)
  if ns.premade then return ns.Print("Leave your group in the window first, then start the test.") end
  test = { outcome = mode == "no" and "no" or "yes", sync = mode == "sync", raid = false, next = PARTY }
  ns.test = test
  wipe(members)
  wipe(pool)
  wipe(parties)
  members[1] = { name = ns.me, class = ns.class, level = UnitLevel("player"), isLeader = true }
  for i, first in ipairs(NAMES) do
    pool[Name(first)] = { name = Name(first), class = Class(i), level = 60 }
  end
  ns.group = group
  test.ticker = C_Timer.NewTicker(0.25, Tick)
  if test.sync then
    ns.Open()
    return ns.Print("Test mode: you start alone. Invite players and add party leaders from Test Players, then queue "
      .. "together. Nothing is sent to anyone. /cpq test stops it.")
  end
  ns.form.size, ns.form.bg = SIZE, ns.form.bg or "Warsong Gulch"
  ns.Host()
  for i, first in ipairs(NAMES) do
    Later(0.3 * i, function() ns.OnPremadeMessage("J", Name(first), pool[Name(first)].class) end)
  end
  ns.Open()
  ns.Print("Test mode: 14 made-up players fill a 15 player group. Nothing is sent to anyone. End Test stops it.")
end

-- Ends a test that runs without a group of its own: a party sync before the first name is added.
function ns.StopTest()
  test.ticker:Cancel()
  test, ns.test, ns.group = nil, nil, ns.liveGroup
  ns.Print("Test mode ended.")
  ns.Refresh()
end

hooksecurefunc(ns, "Split", function()
  if test and ns.premade and ns.premade.plan then OnSplit() end
end)

hooksecurefunc(ns, "AddLeader", function(name)
  if test then OnAddLeader(name) end
end)

-- Leaving the test's group ends the test and gives the addon its real group back.
hooksecurefunc(ns, "Leave", function()
  if test then ns.StopTest() end
end)
