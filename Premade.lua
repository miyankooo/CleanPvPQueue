local _, ns = ...

-- A premade: the raid that forms from one listing, followed by everyone in it who runs the addon. Four steps:
-- 1. Fill: the host invites who asks to join, until the group holds the listed 5, 10 or 15 players.
-- 2. Lead: the raid leader leads party 1 and volunteers take the other parties. The lead moves with Blizzard's own
--    Promote to Leader, and whoever leads the raid splits it.
-- 3. Split: the raid leader posts the parties of 5. The other parties leave the raid and their leaders invite them,
--    then party 1 turns back into a party.
-- 4. Queue: every party leader opens a battlemaster's window, one presses Start Queue, and at the countdown's zero
--    every leader's addon picks the battlemaster's queue option. The battleground pops tell everyone whether all
--    parties landed in the same one, and inside the addon counts who made it.
-- A group of 5 is one party already: it queues as a group after step 1.
-- A party sync skips steps 1 to 3, as Sakarnet Sync pairs its leaders: a party leader adds the other leaders by name,
-- each accepts in the window, and every party stays as it is. Only the leaders need the addon. Players in the parties
-- who run it follow on their own once a plan names them.
--
-- The queue follows Sakarnet Sync's ideas: parties that queue in the same instant land in the same battleground, so
-- their pops arrive together, within POP_WINDOW of each other. Addons can't queue (C_PvP.JoinBattlefield
-- HasRestrictions, PvpInfoDocumentation.lua:1154), but picking the battlemaster's gossip option is unrestricted
-- (GossipInfoDocumentation.lua:197): the server answers with BATTLEFIELDS_SHOW and Blizzard's own PVPHelper queues
-- (Blizzard_LFGUtil/Mainline/PVPHelper.lua:22-47). The option is the one with the battlemaster icon, file 132051
-- (interface/gossipframe/battlemastergossipicon.blp), in every language. Every client starts the countdown when its
-- message arrives, so a leader's queue request would reach the server one round trip after the sender's: each
-- leader but the sender fires that much early, by GetNetStats' world latency. Each leader times its queue and pop from
-- its own zero. Deserter (spell 26013, SpellName on wago.tools for 71139) blocks a party's queue, so every player
-- reports their own: C_UnitAuras.GetPlayerAuraBySpellID turns secret only while auras are restricted.
--
-- Channel messages carry the host's name after their kind:
-- * V: offers to lead, 1 or 0. P: the parties, one comma list each of name:CLASS:level, leader first, none when a party
--   sync ends. F: a player who left the raid, ready for the party leader's invite, sent by them or by the raid leader,
--   so players without the addon are invited too. M: a party sync leader's own party, as P lists it, empty when they
--   leave; the host merges them into P.
-- * R: a party leader's report, 1 while it is still a raid, the NPC ID of the battlemaster it waits at without a queue,
--   then one character per planned player (+ in the party, a AFK, - missing) and one per ready check answer (r, n, w,
--   ? for none).
-- * G: countdown seconds, 0 stops it. S: a party leader's queue Q or pop C, in seconds after zero, then the queue's
--   battleground and its battlemaster's NPC ID, the GUID's sixth part. Every queue teaches each client which
--   battleground that battlemaster serves (CleanPvPQueueDB.battlemasters), so leaders at battlemasters of different
--   battlegrounds are caught before they queue.
-- * X: a player's own Deserter seconds and equipped item level. K: a leader started a ready check. A: a message for
--   every party, which each party leader posts in its party chat.
-- J (asks to join, with the class), W (withdrawn or declined) and I (a party sync invite) go as whispers.
-- Blizzard's ready check runs per party and only from a click (C_PartyInfo.DoReadyCheck HasRestrictions), so the
-- other leaders are asked to press theirs. Party leaders also post YES and NO in party chat for players without the
-- addon, as Sakarnet Sync does, outside chat lockdown.
-- Checked on 1.60.1 (71139): C_PartyInfo.InviteUnit and LeaveParty carry no restriction tag, and InviteUnit asks the
-- inviter to turn a full party into a raid (PartyInfoDocumentation.lua:357-367, 484-493). ConvertToParty and
-- C_ChatInfo.SendChatMessage are tagged HasRestrictions, so they run only from a click.

local PARTY, COUNTDOWN = 5, 10
local POP_WINDOW, QUEUE_WINDOW, POP_WAIT = 1.5, 1.0, 3 -- seconds, as Sakarnet Sync judges them
-- Seconds after zero until a leader hears its queue is missing and everyone that a party didn't queue, and seconds
-- after entering until the head count is final.
local QUEUE_CHECK, LATE, INSIDE_CHECK = 2.5, 5, 45
local ASKED = 30 -- seconds a leader's ready check counts as the answer to another leader's
local MARKS = { r = READY_CHECK_READY_TEXTURE, n = READY_CHECK_NOT_READY_TEXTURE, w = READY_CHECK_WAITING_TEXTURE }
local QUEUE_ICON, DESERTER = 132051, 26013
local PARTIES, INVITE_LIFE = 3, 60 -- parties in a sync, and seconds an invite waits for its answer

local VERDICTS = {
  yes = { "YES: same battleground. Press Enter Battle.", GREEN_FONT_COLOR, SOUNDKIT.READY_CHECK },
  no = { "NO: different battlegrounds. Press Leave Queue. Leaders queue again.", RED_FONT_COLOR, SOUNDKIT.RAID_WARNING },
  redo = { "Queued too far apart. Leaders leave the queue and try again.", YELLOW_FONT_COLOR, SOUNDKIT.RAID_WARNING },
  queued = { "All parties queued together. Wait for the battleground.", NORMAL_FONT_COLOR },
  wrong = { "Wrong battleground. Leaders leave the queue and pick one battleground.", RED_FONT_COLOR,
    SOUNDKIT.RAID_WARNING },
  missing = { "Not every party queued. Leaders leave the queue and try again.", YELLOW_FONT_COLOR,
    SOUNDKIT.RAID_WARNING },
}

local P -- the premade the player follows, or nil
ns.quit = {} -- hosts this player left, so their plans don't pull them back in

local function Stop(go)
  if go and go.ticker then go.ticker:Cancel() end
  if go and go.timer then go.timer:Cancel() end
end

local function SetPremade(premade)
  if P then Stop(P.go) end
  P, ns.premade = premade, premade
end

local function NewPremade(id, size, bg)
  return { id = id, size = size, bg = bg, applicants = {}, leaders = {}, counts = {}, raids = {}, npcs = {}, states = {},
    readies = {}, classes = {}, levels = {}, deserters = {}, ilvl = {}, seen = {}, left = {}, invited = {} }
end

-- Big text in the middle of the screen, as a raid warning shows.
local function Notice(text, color, seconds, sound)
  RaidWarningUtil.AddMessage(text, color, seconds)
  if sound then PlaySound(sound) end
end

-- Group -----------------------------------------------------------------------------------------------------------

local roster, inGroup = {}, {}

-- The player's group as { name, class, isLeader, afk, level }, a set of its names and the name of its leader. Names
-- that are secret here are left out.
local function Member(unit)
  local name, realm = UnitName(unit)
  if not name or not ns.CanAccess(name) or not ns.CanAccess(realm) then return nil end
  name = ns.FullName(name, realm) -- realm holds the surname on Forever
  local class, leader, afk, level = select(2, UnitClass(unit)), UnitIsGroupLeader(unit), UnitIsAFK(unit), UnitLevel(unit)
  return { name = name, class = ns.CanAccess(class) and class or nil, isLeader = ns.CanAccess(leader) and leader,
    afk = ns.CanAccess(afk) and afk, level = ns.CanAccess(level) and level or 0 }
end

-- The group the premade reads and changes: Blizzard's, or Test.lua's simulated one while testing.
local answers = {}
ns.liveGroup = {
  Roster = function()
    wipe(roster)
    wipe(inGroup)
    local n, raid, leader = GetNumGroupMembers(), IsInRaid(), nil
    for i = 1, math.max(n, 1) do
      local member = Member(n == 0 and "player" or raid and ("raid" .. i) or (i == n and "player" or ("party" .. i)))
      if member then
        roster[#roster + 1], inGroup[member.name] = member, true
        if member.isLeader then leader = member.name end
      end
    end
    return roster, inGroup, leader
  end,
  Size = function() return math.max(GetNumGroupMembers(), 1) end,
  InRaid = function() return IsInRaid() end,
  InGroup = function() return IsInGroup() end,
  IsLeader = function()
    local leader = UnitIsGroupLeader("player")
    return ns.CanAccess(leader) and leader == true
  end,
  Invite = C_PartyInfo.InviteUnit,
  Leave = C_PartyInfo.LeaveParty,
  ToParty = C_PartyInfo.ConvertToParty,
  ReadyCheck = C_PartyInfo.DoReadyCheck,
  -- The party's ready check answers: name -> "ready", "notready" or "waiting".
  Answers = function()
    wipe(answers)
    for i = 0, GetNumSubgroupMembers() do
      local unit = i == 0 and "player" or "party" .. i
      local member, status = Member(unit), GetReadyCheckStatus(unit)
      if member and ns.CanAccess(status) and status then answers[member.name] = status end
    end
    return answers
  end,
  Chat = function(text, chatType, target) C_ChatInfo.SendChatMessage(text, chatType, nil, target) end,
}
ns.group = ns.liveGroup

function ns.Roster()
  return ns.group.Roster()
end

local function IsRaidLeader()
  return ns.group.IsLeader()
end

local function PartyLeader(k)
  return P.plan and P.plan[k] and P.plan[k][1]
end

local function LeadsParty()
  return P and P.mine and PartyLeader(P.mine) == ns.me
end

-- Offers to lead from players in the group, the raid leader left out: they lead party 1.
local function Volunteers()
  local members, _, leader = ns.Roster()
  local names = {}
  for _, member in ipairs(members) do
    if P.leaders[member.name] and member.name ~= leader then names[#names + 1] = member.name end
  end
  table.sort(names)
  return names
end

local applicants = {}
function ns.Applicants()
  wipe(applicants)
  for name in pairs(P.applicants) do applicants[#applicants + 1] = name end
  table.sort(applicants)
  return applicants
end

-- Battlemaster and queue -----------------------------------------------------------------------------------------

-- The NPC ID of the battlemaster whose window is open, "0" when it can't be read, or nil. The last one stays known for
-- the queue it starts.
local battlemaster, lastBattlemaster

-- The battlemaster this leader stands at. Test mode stands in for one when no real window is open.
local function Battlemaster()
  return battlemaster or ns.test and "0" or nil
end

-- The battlemaster's queue option in the open gossip window: the one with his icon, else the only one that says
-- "battle".
local function QueueOption()
  local byName
  for _, option in ipairs(C_GossipInfo.GetOptions()) do
    if option.icon == QUEUE_ICON then return option.gossipOptionID end
    if option.name:lower():find("battle", 1, true) then byName = byName == nil and option.gossipOptionID or false end
  end
  return byName or nil
end

local function Queued()
  for i = 1, GetMaxBattlefieldID() do
    local status = GetBattlefieldStatus(i)
    if ns.CanAccess(status) and status ~= "none" and status ~= "error" then return true end
  end
  return false
end

local function InBattleground()
  return select(2, IsInInstance()) == "pvp"
end

local function Latency()
  local _, _, home, world = GetNetStats()
  return (world > 0 and world or home) / 1000
end

-- The battleground a party leader's battlemaster serves, once anyone queued at him.
local function BattlegroundOf(npc)
  return npc and ns.db.battlemasters[npc]
end

-- "Ana Smith is level 45 and Bo Lee level 52..." when the group spans level brackets, which never share a battleground.
local function BracketProblem()
  local low, high
  for _, member in ipairs((ns.Roster())) do
    if member.level > 0 then
      if not low or member.level < low.level then low = member end
      if not high or member.level > high.level then high = member end
    end
  end
  if low and math.floor(low.level / 10) ~= math.floor(high.level / 10) then
    return ("%s is level %d and %s level %d. Different level brackets never meet."):format(ns.Display(low.name),
      low.level, ns.Display(high.name), high.level)
  end
end

-- Players with Deserter by display name, and the minutes until the last one's runs out.
local deserters = {}
local function Deserters()
  wipe(deserters)
  local now, last = GetTime(), 0
  for name, expires in pairs(P.deserters) do
    if expires > now then deserters[#deserters + 1], last = ns.Display(name), math.max(last, expires) end
  end
  table.sort(deserters)
  return deserters, math.ceil((last - now) / 60)
end

-- Messages --------------------------------------------------------------------------------------------------------

local Handle

-- Sends a premade message on the channel and applies it here too, since the channel doesn't echo it.
local function Share(kind, ...)
  ns.Send(kind, P.id, ...)
  Handle(kind, ns.me, ...)
end

-- The player's group as a plan field: name:CLASS:level per player, the player first.
local entries = {}
local function PartyEntries()
  wipe(entries)
  for _, member in ipairs((ns.Roster())) do
    local entry = ("%s:%s:%d"):format(member.name, member.class or "", member.level or 0)
    if member.name == ns.me then table.insert(entries, 1, entry) else entries[#entries + 1] = entry end
  end
  return table.concat(entries, ",")
end

-- Only a party's leader, or a player alone, can bring the party into a sync.
local function SyncProblem()
  if ns.group.InRaid() then return "Turn your raid into a party first." end
  if ns.group.InGroup() and not ns.group.IsLeader() then return "Only your party's leader can sync it." end
end

-- The host sends every synced party as one plan.
local function SendSession()
  local fields = {}
  for i, leader in ipairs(P.order) do fields[i] = P.parties[leader] end
  Share("P", unpack(fields))
end

-- The raid leader reports the other parties' players who left the raid, so their leaders invite them, addon or not.
local function ReportLeavers(set)
  for k = 2, #P.plan do
    for _, name in ipairs(P.plan[k]) do
      if set[name] then
        P.seen[name] = true
      elseif P.seen[name] then
        P.seen[name] = nil
        Share("F", name)
      end
    end
  end
end

-- A party leader out of the raid invites its players who left it.
local function InviteLeft()
  if not LeadsParty() or P.mine == 1 or ns.group.InRaid() then return end
  local _, set = ns.Roster()
  for name in pairs(P.left) do
    if not set[name] then ns.group.Invite(name) end
    P.left[name] = nil
  end
end

-- A party leader tells everyone whether it is still a raid, which battlemaster it waits at without a queue, and each
-- planned player's presence and ready check answer.
local checks, here, states, readies = {}, {}, {}, {} -- checks: name -> this leader's last ready check answer
local function ReportParty()
  if not LeadsParty() then return end
  wipe(here)
  for _, member in ipairs((ns.Roster())) do here[member.name] = member.afk and "a" or "+" end
  local party = P.plan[P.mine]
  for i, name in ipairs(party) do states[i], readies[i] = here[name] or "-", checks[name] or "?" end
  local state, ready = table.concat(states, "", 1, #party), table.concat(readies, "", 1, #party)
  local raid, npc = ns.group.InRaid(), not Queued() and Battlemaster() or ""
  if raid ~= P.raids[P.mine] or npc ~= P.npcs[P.mine] or state ~= P.states[P.mine] or ready ~= P.readies[P.mine] then
    Share("R", P.mine, raid and "1" or "0", npc, state, ready)
  end
end

-- Posts in this party leader's own party chat, for players without the addon.
local function PartyChat(text)
  if LeadsParty() and not C_ChatInfo.InChatMessagingLockdown() then
    ns.group.Chat(text, ns.group.InRaid() and "RAID" or "PARTY")
  end
end

-- Every player in the plan tells everyone their Deserter time and item level, and again when Deserter runs out.
local deserterTimer
local function ReportSelf()
  if deserterTimer then deserterTimer:Cancel() end
  if not (P and P.mine) then return end
  local aura = C_UnitAuras.GetPlayerAuraBySpellID(DESERTER)
  local expires = aura and aura.expirationTime
  local left = expires and ns.CanAccess(expires) and math.max(0, math.ceil(expires - GetTime())) or 0
  if left > 0 then deserterTimer = C_Timer.NewTimer(left + 1, ReportSelf) end
  local _, equipped = GetAverageItemLevel()
  Share("X", left, math.floor(ns.CanAccess(equipped) and equipped or 0))
end

local function ApplyPlan(sender, ...)
  Stop(P.go)
  P.plan, P.mine, P.counts, P.raids, P.npcs, P.states, P.readies, P.go = {}, nil, {}, {}, {}, {}, {}, nil
  wipe(checks)
  for k, field in ipairs({ ... }) do
    P.plan[k] = {}
    for entry in field:gmatch("[^,]+") do
      local name, class, level = strsplit(":", entry)
      P.plan[k][#P.plan[k] + 1], P.classes[name], P.levels[name] = name, class ~= "" and class or nil, tonumber(level)
      if name == ns.me then P.mine = k end
    end
  end
  if #P.plan == 0 or ((P.session or P.adopted) and not P.mine) then
    if sender ~= ns.me then ns.Print(("%s ended the party sync."):format(ns.Display(sender))) end
    return SetPremade(nil)
  end
  local _, set = ns.Roster()
  for k = 2, #P.plan do
    for _, name in ipairs(P.plan[k]) do P.seen[name] = set[name] end
  end
  ReportParty()
  ReportSelf()
  if P.mine then ns.Open() end
end

local function Spread(times, n)
  local count, low, high = 0, math.huge, -math.huge
  for k = 1, n do
    local t = times[k]
    if t then count, low, high = count + 1, math.min(low, t), math.max(high, t) end
  end
  return count, high - low
end

-- Whether the parties queued for different battlegrounds. Each party row names its own.
local function WrongMaps(go, n)
  local differ = false
  for k = 1, n do
    if (go.maps[k] or "") == "" then return false end
    differ = differ or go.maps[k] ~= go.maps[1]
  end
  return differ
end

-- Judges the current attempt from the leaders' reports: every pop in, a pop waiting longer than POP_WAIT for the
-- others, or every queue in.
local function Evaluate()
  local go, n = P.go, #P.plan
  if go.verdict == "yes" or go.verdict == "no" then return end
  local pops, popSpread = Spread(go.c, n)
  local queued, queueSpread = Spread(go.q, n)
  local verdict
  if pops == n then
    verdict = popSpread <= POP_WINDOW and "yes" or "no"
  elseif pops > 0 then
    verdict = go.timedOut and "no" or nil
  elseif queued == n then
    verdict = WrongMaps(go, n) and "wrong" or queueSpread <= QUEUE_WINDOW and "queued" or "redo"
  elseif go.late then
    verdict = "missing"
  end
  if verdict and verdict ~= go.verdict then
    local text, color, sound = unpack(VERDICTS[verdict])
    go.verdict, go.text = verdict, text
    Notice(go.text, color, nil, sound)
    if verdict == "yes" or verdict == "no" then PartyChat(go.text) end
    ns.Open()
  end
end

local function Record(k, kind, delay, map, npc)
  if (map or "") ~= "" and (npc or "0") ~= "0" then ns.db.battlemasters[npc] = map end
  local go = P.go
  if not (go and k and delay) then return end
  if kind == "C" then
    go.c[k] = delay
    go.waiting = go.waiting or C_Timer.NewTimer(POP_WAIT, function()
      go.timedOut = true
      if P and P.go == go then
        Evaluate()
        ns.Refresh()
      end
    end)
  else
    go.q[k], go.maps[k] = delay, map
  end
  Evaluate()
end

-- Picks the battlemaster's queue option for a party leader, and says so when the queue doesn't show up.
local function AutoQueue(go)
  go.fired = true
  local option = battlemaster and QueueOption()
  if not option and ns.test then
    Notice("Queueing", GREEN_FONT_COLOR, 3, SOUNDKIT.READY_CHECK)
    return ns.TestQueue(go)
  elseif not option then
    Notice("Queue now: click the battlemaster's queue option.", GREEN_FONT_COLOR, 3, SOUNDKIT.RAID_WARNING)
    return
  end
  C_GossipInfo.SelectOption(option)
  Notice("Queueing", GREEN_FONT_COLOR, 3, SOUNDKIT.READY_CHECK)
  C_Timer.After(QUEUE_CHECK, function()
    if P and P.go == go and not go.q[P.mine] then
      Notice("Your queue didn't go through. Click the battlemaster's queue option.", YELLOW_FONT_COLOR, 3,
        SOUNDKIT.RAID_WARNING)
    end
  end)
end

-- Every client counts down from the moment the message arrives. A leader who received it fires one round trip early,
-- so its queue reaches the server together with the sender's.
local function StartCountdown(seconds, own)
  Stop(P.go)
  local go, leads, remaining = { zero = GetTime() + seconds, q = {}, c = {}, maps = {} }, LeadsParty(), seconds
  P.go = go
  if leads then
    go.timer = C_Timer.NewTimer(math.max(0, seconds - (own and 0 or Latency())), function() AutoQueue(go) end)
    PartyChat(("All parties queue together in %d seconds. Wait for YES or NO."):format(seconds))
  end
  C_Timer.After(seconds + LATE, function()
    go.late = true
    if P and P.go == go then
      Evaluate()
      ns.Refresh()
    end
  end)
  Notice(("Queue in %d"):format(remaining), NORMAL_FONT_COLOR, 1, SOUNDKIT.RAID_WARNING)
  go.ticker = C_Timer.NewTicker(1, function()
    remaining = remaining - 1
    if remaining > 0 then
      Notice(tostring(remaining), NORMAL_FONT_COLOR, 1)
    else
      go.ticker = nil
      if not leads then Notice("Leaders queue now", GREEN_FONT_COLOR, 3, SOUNDKIT.READY_CHECK) end
    end
    ns.Refresh()
  end, seconds)
  ns.Open()
end

-- Counts the planned players in this battleground: at once when all are in, else after INSIDE_CHECK.
local function CountInside(final)
  if not (P and P.plan and P.inBattle) or P.inside then return end
  local _, set = ns.Roster()
  local here, total = 0, 0
  for _, party in ipairs(P.plan) do
    for _, name in ipairs(party) do
      total = total + 1
      if set[name] then here = here + 1 end
    end
  end
  if here == total then
    P.inside = ("All %d of you made it in."):format(total)
    Notice(P.inside, GREEN_FONT_COLOR, nil, SOUNDKIT.READY_CHECK)
  elseif final then
    P.inside = ("%d of %d of you made it in. Leaving gives Deserter."):format(here, total)
    Notice(P.inside, YELLOW_FONT_COLOR, nil, SOUNDKIT.RAID_WARNING)
  end
  ns.Refresh()
end

Handle = function(kind, sender, b, c, d, e, f)
  local k = tonumber(b)
  if kind == "V" then
    P.leaders[sender] = b == "1" or nil
  elseif kind == "P" then
    ApplyPlan(sender, b, c, d)
    if not P then return ns.Refresh() end
  elseif kind == "M" and P.id == ns.me and P.session then
    -- A synced leader's party changed, joined or left: the host sends the plan again.
    if (b or "") == "" then
      P.parties[sender] = nil
      tDeleteItem(P.order, sender)
    elseif P.parties[sender] or #P.order < PARTIES then
      if not P.parties[sender] then P.order[#P.order + 1] = sender end
      P.parties[sender], P.invited[sender] = b, nil
    else
      return ns.Whisper(sender, "W")
    end
    return SendSession()
  elseif not P.plan then
    return
  elseif kind == "F" then
    -- A player of this party left the raid: invite them once this leader is out of the raid too.
    local name = b or sender
    if LeadsParty() and P.mine > 1 and tContains(P.plan[P.mine], name) then
      P.left[name] = true
      InviteLeft()
    end
  elseif kind == "R" and k then
    P.raids[k], P.npcs[k], P.states[k], P.readies[k] = c == "1", d or "", e or "", f or ""
    P.counts[k] = select(2, P.states[k]:gsub("[+a]", ""))
  elseif kind == "G" and k == 0 then
    Stop(P.go)
    P.go = nil
    Notice(("Countdown stopped: %s left the battlemaster."):format(ns.Display(sender)), YELLOW_FONT_COLOR, nil,
      SOUNDKIT.RAID_WARNING)
  elseif kind == "G" then
    StartCountdown(k or COUNTDOWN, sender == ns.me)
  elseif kind == "S" then
    Record(k, c, tonumber(d), e, f)
  elseif kind == "X" then
    P.deserters[sender], P.ilvl[sender] = (k or 0) > 0 and GetTime() + k or nil, tonumber(c)
  elseif kind == "K" then
    P.asked = GetTime()
    if sender ~= ns.me and LeadsParty() then
      Notice(("%s started a ready check. Press Ready Check for your party."):format(ns.Display(sender)),
        YELLOW_FONT_COLOR, nil, SOUNDKIT.READY_CHECK)
    end
  elseif kind == "A" and b then
    PartyChat(sender == ns.me and b or ("%s: %s"):format(ns.Display(sender), b))
  end
  ns.Refresh()
end

function ns.OnPremadeMessage(kind, sender, a, b, c, d, e, f)
  if kind == "I" then
    local problem = P and "They are in another group's steps already." or SyncProblem()
    if problem then return ns.Whisper(sender, "W") end
    ns.invite = sender
    C_Timer.After(INVITE_LIFE, function()
      if ns.invite == sender then
        ns.invite = nil
        ns.Refresh()
      end
    end)
    ns.Print(("%s invites your party to queue together. Accept in the window."):format(ns.Display(sender)))
    PlaySound(SOUNDKIT.READY_CHECK)
    return ns.Open()
  elseif kind == "P" and not P and b and not ns.quit[a]
    and ("," .. strjoin(",", b, c or "", d or "")):find("," .. ns.me .. ":", 1, true) then
    -- A plan that names this player: their party leader synced the party, or the raid split without them pressing Join.
    SetPremade(NewPremade(a))
    P.adopted = true
  end
  if not P then return end
  if kind == "J" and P.id == ns.me then
    P.applicants[sender] = a
    if not ns.test then -- the test's fourteen at once would flood the chat
      ns.Print(("%s asks to join your group."):format(GetPlayerLink(sender, "[" .. ns.ClassColored(a, ns.Display(sender)) .. "]")))
      PlaySound(SOUNDKIT.UI_GROUP_FINDER_RECEIVE_APPLICATION)
    end
    ns.Refresh()
  elseif kind == "W" and P.id == ns.me then
    if P.invited[sender] then ns.Print(("%s can't join the party sync now."):format(ns.Display(sender))) end
    P.applicants[sender], P.invited[sender] = nil, nil
    ns.Refresh()
  elseif a == P.id then
    Handle(kind, sender, b, c, d, e, f)
  end
end

-- The host delisted or went quiet. A player still waiting for an invite stops following the group.
function ns.OnDelisted(sender)
  if P and P.id == sender and not P.plan and not select(2, ns.Roster())[sender] then
    SetPremade(nil)
    ns.Print(("%s closed the group."):format(ns.Display(sender)))
  end
end

-- Actions ---------------------------------------------------------------------------------------------------------

function ns.Host()
  SetPremade(NewPremade(ns.me, ns.form.size, ns.form.bg))
  ns.List()
end

function ns.Follow(listing)
  ns.quit[listing.name] = nil
  SetPremade(NewPremade(listing.name, listing.size, listing.bg))
  if not select(2, ns.Roster())[listing.name] then ns.Whisper(listing.name, "J", ns.class) end
  ns.Refresh()
end

-- Stops following the premade: the host delists it, a player waiting for an invite withdraws. The group stays.
function ns.Leave()
  if P.session and P.id == ns.me then
    Share("P") -- ends the sync for every party
  elseif P.session and P.sent then
    Share("M", "")
  elseif P.id == ns.me then
    ns.Delist()
  elseif not P.plan and not select(2, ns.Roster())[P.id] then
    ns.Whisper(P.id, "W")
  end
  if P then ns.quit[P.id] = P.id ~= ns.me or nil end
  SetPremade(nil)
  ns.Refresh()
end

-- A party sync: this leader starts one on the first name, and each name gets an invite whispered.
function ns.AddLeader(name)
  name = ns.Canonical(strtrim(name or ""))
  if name == "" or name == ns.me then return end
  if P and not (P.session and P.id == ns.me) then return end
  local problem = not P and SyncProblem()
  if problem then return UIErrorsFrame:AddExternalErrorMessage(problem) end
  if not P then
    SetPremade(NewPremade(ns.me))
    P.session, P.order, P.parties, P.sent = true, { ns.me }, {}, PartyEntries()
    P.parties[ns.me] = P.sent
    SendSession()
  end
  P.invited[name] = GetTime()
  ns.Whisper(name, "I")
  C_Timer.After(INVITE_LIFE, function()
    if P and P.invited[name] and GetTime() - P.invited[name] >= INVITE_LIFE then
      P.invited[name] = nil
      ns.Refresh()
    end
  end)
  ns.Refresh()
end

function ns.CanAddLeader()
  if not P then return true end
  local pending = 0
  for _ in pairs(P.invited) do pending = pending + 1 end
  return P.session and P.id == ns.me and not P.go and #P.order + pending < PARTIES
end

function ns.AcceptSync()
  local host, problem = ns.invite, SyncProblem()
  ns.invite = nil
  if problem then
    UIErrorsFrame:AddExternalErrorMessage(problem)
    return ns.Whisper(host, "W")
  end
  SetPremade(NewPremade(host))
  P.session, P.sent = true, PartyEntries()
  Share("M", P.sent)
  ns.Refresh()
end

function ns.DeclineSync()
  ns.Whisper(ns.invite, "W")
  ns.invite = nil
  ns.Refresh()
end

function ns.Invite(name)
  ns.group.Invite(name)
end

function ns.InviteAll()
  local room = P.size - ns.GroupSize()
  for _, name in ipairs(ns.Applicants()) do
    if room <= 0 then return end
    ns.group.Invite(name)
    room = room - 1
  end
end

function ns.Volunteer()
  Share("V", P.leaders[ns.me] and "0" or "1")
end

-- Parties of 5: the raid leader and the volunteers by name lead them, the others fill them in raid order. Raid chat
-- tells players without the addon where they go.
function ns.Split()
  local members = ns.Roster()
  local volunteers, plan, placed = Volunteers(), {}, {}
  for k = 1, P.size / PARTY do
    local leader = k == 1 and ns.me or volunteers[k - 1]
    plan[k], placed[leader] = { leader }, true
  end
  local k = 1
  for _, member in ipairs(members) do
    if not placed[member.name] then
      while #plan[k] == PARTY do k = k + 1 end
      plan[k][#plan[k] + 1] = member.name
    end
  end
  local fields, byName = {}, {}
  for _, member in ipairs(members) do byName[member.name] = member end
  for i, party in ipairs(plan) do
    local list = {}
    for j, name in ipairs(party) do
      local member = byName[name]
      list[j] = ("%s:%s:%d"):format(name, member.class or "", member.level or 0)
    end
    fields[i] = table.concat(list, ",")
  end
  Share("P", unpack(fields))
  for i = 2, #plan do
    local names = {}
    for j, name in ipairs(plan[i]) do names[j] = ns.Display(name) end
    ns.group.Chat(("Party %d: %s leads %s. Leave the raid and %s invites you."):format(i, names[1],
      table.concat(names, ", ", 2), names[1]), "RAID")
  end
end

function ns.LeaveRaid()
  ns.group.Leave()
end

function ns.InviteParty()
  local set = select(2, ns.Roster())
  for _, name in ipairs(P.plan[P.mine]) do
    if not set[name] then ns.group.Invite(name) end
  end
end

function ns.ConvertToParty()
  ns.group.ToParty()
end

function ns.StartQueue()
  Share("G", COUNTDOWN)
end

-- Blizzard's ready check in this leader's party. The first one in ASKED seconds asks the other leaders for theirs.
function ns.ReadyCheck()
  ns.group.ReadyCheck()
  if GetTime() - (P.asked or -ASKED) > ASKED then Share("K") end
end

-- A message for every party, posted in each party's chat by its leader.
function ns.Say(text)
  text = strtrim((text:gsub("\t", " ")))
  if text ~= "" and P and P.plan then Share("A", text) end
end

-- Steps -----------------------------------------------------------------------------------------------------------

local function AllReady()
  for k = 1, #P.plan do
    if P.counts[k] ~= #P.plan[k] or P.raids[k] then return false end
  end
  return true
end

function ns.Step()
  if P.plan then return AllReady() and "queue" or "split" end
  if P.id ~= ns.me and not select(2, ns.Roster())[P.id] then return "wait" end
  if ns.GroupSize() < P.size then return "fill" end
  return P.size == PARTY and "ready" or "lead"
end

-- A party row's short status, shown in its right column.
function ns.PartyStatus(k)
  local go, now = P.go, GetTime()
  if go and go.c[k] then return "Battle ready" end
  if go and go.q[k] then return (go.maps[k] or "") ~= "" and ("Queued: %s"):format(go.maps[k]) or "Queued" end
  if not P.counts[k] then return "Forming" end
  if P.counts[k] < #P.plan[k] then return ("%d of %d"):format(P.counts[k], #P.plan[k]) end
  if P.raids[k] then return "Still a raid" end
  for _, name in ipairs(P.plan[k]) do
    if (P.deserters[name] or 0) > now then return "Deserter" end
  end
  local afk = (P.states[k] or ""):find("a", 1, true)
  if afk then return ("AFK: %s"):format(ns.Display(P.plan[k][afk])) end
  if (P.npcs[k] or "") == "" then return "Not at a battlemaster" end
  local bg = BattlegroundOf(P.npcs[k])
  return bg and ("At a %s battlemaster"):format(bg) or "At a battlemaster"
end

-- A planned player's row: their name, class, ready check mark or nil, a short state, and whether they are in the party.
function ns.PartyMember(k, i)
  local name = P.plan[k][i]
  local state, ready = (P.states[k] or ""):sub(i, i), (P.readies[k] or ""):sub(i, i)
  local note = state == "-" and "Not in the party" or (P.deserters[name] or 0) > GetTime() and "Deserter"
    or state == "a" and "Away" or i == 1 and "Party leader" or ""
  return name, P.classes[name], MARKS[ready], note, state ~= "-"
end

-- "Level 60, iLvl 62" for a player's tooltip, as far as their addon reported it.
function ns.PlayerFacts(name, level)
  level = level or P and P.levels[name] or 0
  local ilvl = P and P.ilvl[name] or 0
  local facts = level > 0 and ("%s %d"):format(LEVEL, level) or nil
  if ilvl > 0 then facts = (facts and facts .. ", " or "") .. ("%s %d"):format(ITEM_LEVEL_ABBR, ilvl) end
  return facts
end

-- The pending party sync invites, by name.
function ns.Invited()
  local names = {}
  for name in pairs(P and P.invited or {}) do names[#names + 1] = name end
  table.sort(names)
  return names
end

-- Why this party leader can't start the queue yet, or nil.
local function QueueBlocker()
  if #P.plan < 2 then return "Add another party leader first." end
  local names, minutes = Deserters()
  if #names > 0 then
    return ("%s %s Deserter for %d |4minute:minutes;. Queue when it runs out."):format(table.concat(names, " and "),
      #names == 1 and "has" or "have", minutes)
  end
  if Queued() then return "Leave the queue, then talk to the battlemaster again." end
  local mine = Battlemaster()
  if not mine then return "Talk to a battlemaster and keep his window open. Don't queue." end
  local missing, first, firstLeader = {}, nil, nil
  for k = 1, #P.plan do
    local npc, leader = k == P.mine and mine or P.npcs[k] or "", ns.Display(PartyLeader(k))
    local bg = npc ~= "" and BattlegroundOf(npc)
    if npc == "" then
      missing[#missing + 1] = leader
    elseif bg and first and bg ~= first then
      return ("%s is at a %s battlemaster, %s at %s. Pick one battleground."):format(firstLeader, first, leader, bg)
    elseif bg and not first then
      first, firstLeader = bg, leader
    end
  end
  if #missing > 0 then return ("Waiting for %s to reach a battlemaster."):format(table.concat(missing, " and ")) end
end

-- The step's heading, what this player does now, and the main button: { label, run, enabled, reason, tip }.
function ns.Guide()
  if P.session and not P.plan then
    return "Party sync", ("Joining %s's party sync."):format(ns.Display(P.id))
  end
  if P.plan and P.inBattle then
    return "In the battleground", (P.inside or "Counting who made it in.") .. " After the match, queue again the same way."
  end
  local step, count = ns.Step(), ns.GroupSize()
  local total = P.size == PARTY and 2 or 4
  if step == "wait" then
    return "Waiting for an invite", ("Accept %s's invite when it comes."):format(ns.Display(P.id))
  elseif step == "fill" then
    local heading = ("Step 1 of %d: Fill the group"):format(total)
    if P.id ~= ns.me then return heading, ("%d of %d players. Waiting for the rest."):format(count, P.size) end
    return heading, BracketProblem() or ("%d of %d players. Invite who asks to join."):format(count, P.size), {
      label = "Invite All", run = ns.InviteAll, enabled = #ns.Applicants() > 0,
      reason = "Nobody has asked to join yet.", tip = "Invites everyone who asked, up to the group size.",
    }
  elseif step == "ready" then
    return "Step 2 of 2: Queue", "The group is full. Its leader queues it at a battlemaster."
  elseif step == "lead" then
    local heading, need, have = "Step 2 of 4: Pick party leaders", P.size / PARTY - 1, #Volunteers()
    local found = ("%d of %d party leaders."):format(math.min(have, need) + 1, need + 1)
    if IsRaidLeader() then
      return heading, BracketProblem() or ("You lead party 1. " .. found .. " To hand over, promote someone."), {
        label = "Split Raid", run = ns.Split, enabled = have >= need and count == P.size,
        reason = count ~= P.size and ("The raid needs exactly %d players."):format(P.size)
          or "Wait until enough players press I'll Lead.",
        tip = "Splits the raid into parties of 5 and posts them in raid chat.",
      }
    end
    local offered = P.leaders[ns.me]
    return heading, found .. (offered and " You offered to lead one." or " Press I'll Lead to lead one."), {
      label = offered and "Step Back" or "I'll Lead", run = ns.Volunteer, enabled = true,
      tip = offered and "Takes back your offer to lead a party."
        or "You invite your party's players and queue it at a battlemaster.",
    }
  elseif step == "split" then
    local heading = "Step 3 of 4: Split into parties"
    if not P.mine then return heading, "You're in no party. Ask the raid leader." end
    local leader = PartyLeader(P.mine)
    local leaderName = ns.Display(leader)
    if P.mine == 1 then
      if leader ~= ns.me then return heading, ("You stay in party 1 with %s. Press nothing."):format(leaderName) end
      if count > PARTY then return heading, "Wait for the other parties to leave the raid." end
      if ns.group.InRaid() then
        return heading, "The others left. Convert your raid to a party.", {
          label = "Convert to Party", run = ns.ConvertToParty, enabled = true,
          tip = "Turns your raid back into a party, so it can queue.",
        }
      end
      return heading, "Your party is ready. Waiting for the others."
    end
    if ns.group.InRaid() then
      local body = leader == ns.me and ("You lead party %d. Leave the raid, then invite your party."):format(P.mine)
        or ("You're in party %d. Leave the raid, and %s invites you."):format(P.mine, leaderName)
      return heading, body, {
        label = "Leave Raid", run = ns.LeaveRaid, enabled = true, tip = "Leaves the raid, so your party can form.",
      }
    end
    if leader == ns.me then
      if P.counts[P.mine] == PARTY then return heading, "Your party is ready. Waiting for the others." end
      return heading, "Invite your party. Anyone who leaves the raid later is invited on their own.", {
        label = "Invite Party", run = ns.InviteParty, enabled = true,
        tip = "Invites your party's players who aren't in it yet.",
      }
    end
    if not ns.group.InGroup() then return heading, ("Accept %s's invite."):format(leaderName) end
    return heading, ("You're in party %d. Waiting for the others."):format(P.mine)
  end
  local heading = P.session and "Party sync" or P.adopted and "Queue together" or "Step 4 of 4: Queue together"
  local go, leads = P.go, LeadsParty()
  if P.session and #P.plan < 2 then
    return heading, P.id == ns.me and "Add the other party leaders below. They need Clean PvP Queue."
      or "Waiting for more parties."
  end
  if go and go.ticker then
    local left = math.max(1, math.ceil(go.zero - GetTime()))
    return heading, leads and ("Queueing in %d. Keep the battlemaster open."):format(left)
      or ("Leaders queue in %d. Press nothing."):format(left)
  end
  local status = go and (go.text or Spread(go.c, #P.plan) > 0 and "Some parties got a battleground. Wait for YES or NO."
    or "Queueing. Wait for YES or NO.")
  if not leads then return heading, status or "Your party leader queues. Wait for the countdown." end
  -- An attempt that runs or worked shows no button. A failed one keeps its verdict until this leader left the queue.
  local failed = go and go.verdict and go.verdict ~= "queued" and go.verdict ~= "yes"
  if go and not failed then return heading, status end
  local blocker = QueueBlocker()
  local action = {
    label = "Start Queue", run = ns.StartQueue, enabled = not blocker, reason = blocker,
    tip = "Counts down 10 seconds on every screen, then queues every party at once. Closing the battlemaster cancels it.",
  }
  local check = {
    label = READY_CHECK, run = ns.ReadyCheck, enabled = true,
    tip = "Starts a ready check in your party and asks the other party leaders to start theirs.",
  }
  if failed and Queued() then return heading, status, action, check end
  return heading, blocker or "All leaders are at a battlemaster. Press Start Queue.", action, check
end

-- Events ----------------------------------------------------------------------------------------------------------

local function OnRoster()
  if P and P.inBattle then return CountInside() end
  if ns.invite and SyncProblem() then ns.Refresh() end
  ns.UpdateCount()
  if not P then return end
  local _, set = ns.Roster()
  for name in pairs(P.applicants) do
    if set[name] then P.applicants[name] = nil end
  end
  if P.session and P.sent then
    local now = PartyEntries()
    if now ~= P.sent then
      P.sent = now
      Share("M", now)
    end
  end
  if P and P.plan and P.mine then
    if LeadsParty() then
      ReportParty()
      if P.mine == 1 and not P.session then ReportLeavers(set) end
      InviteLeft()
    elseif P.mine > 1 and not ns.group.InGroup() then
      Share("F")
    end
  end
  ns.Refresh()
end

-- A party leader's queue, with its battleground, and pop, timed from the countdown's zero.
local function OnBattlefieldStatus()
  if not (P and P.plan and LeadsParty()) or P.inBattle then return end
  local go = P.go
  if go then
    local delay = ("%.2f"):format(GetTime() - go.zero)
    for i = 1, GetMaxBattlefieldID() do
      local status, map = GetBattlefieldStatus(i)
      if ns.CanAccess(status) then
        if status == "queued" and not go.q[P.mine] then
          Share("S", P.mine, "Q", delay, ns.CanAccess(map) and map or "", lastBattlemaster or "0")
        elseif status == "confirm" and not go.c[P.mine] then
          Share("S", P.mine, "C", delay)
        end
      end
    end
  end
  ReportParty()
end

-- A party leader at a battlemaster is ready to queue. Leaving him before zero stops the countdown everywhere.
local function OnGossip(open)
  local was = battlemaster
  battlemaster = nil
  if open and QueueOption() then
    local guid = UnitGUID("npc")
    battlemaster = ns.CanAccess(guid) and guid and select(6, strsplit("-", guid)) or "0"
    lastBattlemaster = battlemaster
  end
  if not (P and P.plan and LeadsParty()) or P.inBattle then return end
  if was and not battlemaster and P.go and P.go.ticker and not P.go.fired then Share("G", 0) end
  ReportParty()
  ns.Refresh()
end

-- A party leader tells the others when someone in its party goes AFK or comes back.
local function OnFlags()
  if not (P and P.plan and LeadsParty()) or P.inBattle then return end
  ReportParty()
  ns.Refresh()
end

-- A party leader keeps its party's ready check answers for the party rows. An answer still missing at the end is no.
local function OnReadyCheck(event)
  if not (P and P.plan and LeadsParty()) or P.inBattle then return end
  if event == "READY_CHECK" then wipe(checks) end
  for name, status in pairs(ns.group.Answers()) do
    checks[name] = status == "ready" and "r" or status == "notready" and "n" or "w"
  end
  if event == "READY_CHECK_FINISHED" then
    for name, answer in pairs(checks) do
      if answer == "w" then checks[name] = "n" end
    end
  end
  ReportParty()
  ns.Refresh()
end

ns.GroupChanged, ns.ReadyCheckChanged = OnRoster, OnReadyCheck

-- Entering a battleground starts the head count, leaving it ends the attempt.
local function OnEnteringWorld()
  if not (P and P.plan) then return end
  if InBattleground() then
    P.inBattle, P.inside = true, nil
    C_Timer.After(INSIDE_CHECK, function() CountInside(true) end)
  elseif P.inBattle then
    Stop(P.go)
    P.inBattle, P.inside, P.go = nil, nil, nil
  end
  ReportSelf()
  ns.Refresh()
end

local events = CreateFrame("Frame")
events:SetScript("OnEvent", function(_, event)
  if event == "GROUP_ROSTER_UPDATE" then
    OnRoster()
  elseif event == "UPDATE_BATTLEFIELD_STATUS" then
    OnBattlefieldStatus()
  elseif event == "PLAYER_ENTERING_WORLD" then
    OnEnteringWorld()
  elseif event == "PLAYER_FLAGS_CHANGED" then
    OnFlags()
  elseif event:find("^READY_CHECK") then
    OnReadyCheck(event)
  else
    OnGossip(event == "GOSSIP_SHOW")
  end
end)

EventUtil.ContinueOnPlayerLogin(function()
  events:RegisterEvent("GROUP_ROSTER_UPDATE")
  events:RegisterEvent("UPDATE_BATTLEFIELD_STATUS")
  events:RegisterEvent("PLAYER_ENTERING_WORLD")
  events:RegisterEvent("GOSSIP_SHOW")
  events:RegisterEvent("GOSSIP_CLOSED")
  events:RegisterEvent("PLAYER_FLAGS_CHANGED")
  events:RegisterEvent("READY_CHECK")
  events:RegisterEvent("READY_CHECK_CONFIRM")
  events:RegisterEvent("READY_CHECK_FINISHED")
end)
