local _, ns = ...

-- Synchronized queueing engine (Forever 1.60.1, UI build 71542):
-- 1. Direct whisper NTP-style PING/PONG clock calibration using GetTimePreciseSec(), cancelling asymmetric
--    link latencies and eliminating GetServerTime() integer-second jitter and 2-hop hub relay delays.
-- 2. True 3-hop battlemaster latency compensation: Blizzard's PVPHelper.lua (lines 22-47) queues in two
--    round-trips (SelectOption -> server -> BATTLEFIELDS_SHOW -> client -> JoinBattlefield -> server = 1.5 * RTT).
--    Fires C_GossipInfo.SelectOption from OnUpdate at (localTarget - 1.5 * effectiveRtt), learning live
--    observed battlemaster RTT (SelectOption -> BATTLEFIELDS_SHOW) on every attempt, and subtracting
--    the 0.5 * RTT download leg from received queued/confirm timestamps so spreads measure true server instants.
-- 3. Explicit GOA (GO_ACK) armed handshake with automatic T-2.0s abort if any party fails to confirm ready,
--    plus deterministic simultaneous-start tie-breaking so two leaders clicking together converge on one attempt.
-- 4. Multi-leader YES/NO vote consensus (V) so every party receives the same verdict, plus dual-path relay
--    (session channel + home PARTY addon channel) and eager out-of-combat PVPReadyDialog overlays.
--
-- Direct whisper sync messages (urgent, bypassing bulk queue):
--   PING  sessionId seq t1
--   PONG  sessionId seq t1 t2
--   GO    sessionId attemptId seconds targetA offsetForPeer
--   GOL   sessionId attemptId targetA offsetForPeer   (locked offset after fresh 3-packet burst)
--   GOA   sessionId attemptId slot bmReady            (armed acknowledgment from each partner leader)
--   GOE   sessionId attemptId seconds                 (countdown notice for non-leader members)
--   ABORT sessionId attemptId reason
--   RESET sessionId attemptId
--   BM    sessionId attemptId slot deltaSec
--   Q     sessionId attemptId slot deltaSec mapName npcId
--   POP   sessionId attemptId slot deltaSec portExp
--   V     sessionId attemptId slot vote               (leader YES/NO pop vote for multi-leader consensus)
--   VER   sessionId attemptId verdict detailText      (verdict relay to non-leader members)

local COUNTDOWN = 8 -- seconds: 5-sample NTP lock + redundant GOL + GOA armed check before fire
local QUEUE_WINDOW = 0.40 -- max true server enqueue spread (seconds) before flagging REDO
local POP_WINDOW_2 = 0.45 -- max true server pop spread for 2 parties (calibrated clock)
local POP_WINDOW_3 = 0.60 -- max true server pop spread for 3 parties (calibrated clock)
local POP_WAIT = 3.5 -- seconds to wait for remaining parties after first pop
local VOTE_WAIT = 4.0 -- seconds to wait for partner leader YES votes before failing safe to NO
local NO_LATCH_TTL = 120 -- keep NO verdict latched so late-popping parties still get blocked
local QUEUE_CHECK = 3.0 -- seconds after fire before warning if queue did not register
local LATE_CHECK = 5.5 -- seconds after zero before marking a party missing
local PING_GOOD, PING_CLOSE, PING_KEEP = 40, 10, 10 -- post 12-16 leader ping thresholds (ms)
local QUEUE_ICON = 132051 -- interface/gossipframe/battlemastergossipicon.blp
local QUEUE_WORDS = { "battle", "schlacht", "bataille", "batalla", "battaglia", "batalha" }

local VERDICTS = {
  yes = { "Same battleground. Press Enter Battle.", GREEN_FONT_COLOR, SOUNDKIT.READY_CHECK },
  no = { "Different battlegrounds. Press Leave Queue.", RED_FONT_COLOR, SOUNDKIT.RAID_WARNING },
  checking = { "Match ready. Checking all parties.", YELLOW_FONT_COLOR, nil },
  redo = { "Queued too far apart. Leave queue and try again.", YELLOW_FONT_COLOR, SOUNDKIT.RAID_WARNING },
  queued = { "All parties queued together. Wait for the pop.", NORMAL_FONT_COLOR, nil },
  wrong = { "Wrong battleground. Leave queue and match one battleground.", RED_FONT_COLOR, SOUNDKIT.RAID_WARNING },
  missing = { "Not every party queued. Leave queue and try again.", RED_FONT_COLOR, SOUNDKIT.RAID_WARNING },
}

-- Peer NTP clock table: leaderName -> { offset = peerClock - myClock, rtt = sec, at = GetTimePreciseSec() }
ns.peers = {}
local pingSeq = 0
local attemptCounter = 0

-- Observed live battlemaster RTT (SelectOption -> BATTLEFIELDS_SHOW) in seconds, EWMA-smoothed across attempts.
local observedBmRtt = nil

-- Active attempt state & last completed attempt diagnostics
ns.attempt = nil
ns.lastAttempt = nil

local function EffectiveRttSec()
  local netRtt = math.max(0.01, math.min(0.50, (ns.WorldLatencyMs() or 30) / 1000))
  if observedBmRtt then
    return math.max(0.01, math.min(0.50, 0.6 * observedBmRtt + 0.4 * netRtt))
  end
  return netRtt
end

function ns.EffectiveLatencyMs()
  return math.floor(EffectiveRttSec() * 1000 + 0.5)
end

-- Battlemaster detection (including already-open gossip & text-based first-visit BG inference) -------------------

local bmNpc, bmBg, lastBmNpc, lastBmOpt

local function QueueOptionId()
  local options = C_GossipInfo and C_GossipInfo.GetOptions and C_GossipInfo.GetOptions()
  if not options or #options == 0 then return nil end
  local learned = bmNpc and ns.db and ns.db.bmOptions and ns.db.bmOptions[bmNpc]
  if learned then
    for _, opt in ipairs(options) do
      if opt.gossipOptionID == learned then return learned end
    end
  end
  for _, opt in ipairs(options) do
    if opt.icon == QUEUE_ICON then return opt.gossipOptionID end
  end
  local matched
  for _, opt in ipairs(options) do
    local lower = (opt.name or ""):lower()
    for _, word in ipairs(QUEUE_WORDS) do
      if lower:find(word, 1, true) then
        matched = matched == nil and opt.gossipOptionID or false
        break
      end
    end
  end
  return matched or nil
end

local function InferBgFromGossip()
  local npcName = ns.SafeString(UnitName("npc")) or ""
  local gossipText = C_GossipInfo and C_GossipInfo.GetText and ns.SafeString(C_GossipInfo.GetText()) or ""
  local hay = (npcName .. " " .. gossipText):lower()
  if hay == " " then return "" end
  for _, bgName in ipairs(ns.Battlegrounds()) do
    if hay:find(bgName:lower(), 1, true) then
      return bgName
    end
  end
  return ""
end

local function SyncOpenGossipState()
  if GossipFrame and GossipFrame:IsShown() and QueueOptionId() then
    if not bmNpc then
      local guid = ns.SafeString(UnitGUID("npc"))
      bmNpc = guid and select(6, strsplit("-", guid)) or "0"
      lastBmNpc = bmNpc
    end
    local known = (bmNpc ~= "0" and ns.db and ns.db.battlemasters[bmNpc]) or ""
    bmBg = known ~= "" and known or InferBgFromGossip()
    if bmNpc ~= "0" and bmBg ~= "" and ns.db and not ns.db.battlemasters[bmNpc] then
      ns.db.battlemasters[bmNpc] = bmBg
    end
  end
end

function ns.GetLocalBattlemaster()
  if ns.IsLocalQueued() then return "", "" end
  SyncOpenGossipState()
  if bmNpc then return bmNpc, bmBg or (ns.db and ns.db.battlemasters[bmNpc]) or "" end
  return "", ""
end

local function MyQueueState()
  local best, bestMap, bestIdx = "none", "", nil
  local rank = { none = 0, error = 0, queued = 1, confirm = 2, active = 3 }
  for i = 1, GetMaxBattlefieldID() do
    local status, map = GetBattlefieldStatus(i)
    if ns.CanAccess(status) and status then
      local r = rank[status] or 0
      if r > (rank[best] or 0) then
        best = status
        bestMap = ns.CanAccess(map) and map or ""
        bestIdx = i
      end
    end
  end
  return best, bestMap, bestIdx
end

function ns.IsLocalQueued()
  local st = MyQueueState()
  return st == "queued" or st == "confirm" or st == "active"
end

-- NTP Peer Clock Calibration -------------------------------------------------------------------------------------

local function SendPing(target)
  local S = ns.session
  if not (S and target and target ~= ns.me) then return end
  pingSeq = pingSeq + 1
  local t1 = GetTimePreciseSec()
  ns.WhisperUrgent(target, "PING", S.id, pingSeq, ("%.6f"):format(t1))
end

function ns.CalibratePeers(samples)
  local S = ns.session
  if not (S and ns.IsPartyLeaderInSession()) then return end
  samples = samples or 3
  for _, partner in ipairs(ns.PartnerLeaders()) do
    local entry = ns.peers[partner.leader]
    if entry then entry.burstBest = nil end
    for i = 0, samples - 1 do
      C_Timer.After(i * 0.25, function()
        if ns.session and ns.session.id == S.id then
          SendPing(partner.leader)
        end
      end)
    end
  end
end

function ns.PeerSyncLabel(leader)
  if leader == ns.me then
    return observedBmRtt and ("BM %dms"):format(ns.EffectiveLatencyMs()) or ("Ping %dms"):format(ns.WorldLatencyMs())
  end
  local peer = ns.peers[leader]
  if not peer or not peer.rtt then return "Syncing" end
  local age = GetTimePreciseSec() - (peer.at or 0)
  local halfMs = math.floor(peer.rtt * 500 + 0.5)
  if age > 90 then return ("Sync %dms (old)"):format(halfMs) end
  return ("Synced ±%dms"):format(halfMs)
end

-- PVPReadyDialog Combat-Safe Overlay (NO -> Leave Queue, Pending -> Wait) ----------------------------------------

local popWaitBtn, popLeaveSecure, popBlockBtn
local popWaitUntil = 0

local function EnsurePopOverlays()
  if popWaitBtn or InCombatLockdown() or not _G.PVPReadyDialog then return end
  local dialog = _G.PVPReadyDialog
  local enter = dialog.enterButton or _G.PVPReadyDialogEnterBattleButton
  local leave = dialog.leaveButton or _G.PVPReadyDialogLeaveQueueButton
  if not (enter and leave) then return end

  popWaitBtn = CreateFrame("Button", nil, dialog, "UIPanelButtonTemplate")
  popWaitBtn:SetAllPoints(enter)
  popWaitBtn:SetFrameLevel(enter:GetFrameLevel() + 10)
  popWaitBtn:SetText("Checking Queue")
  popWaitBtn:Disable()
  popWaitBtn:Hide()

  popLeaveSecure = CreateFrame("Button", "CleanPvPQueueLeaveOverlay", dialog, "UIPanelButtonTemplate,SecureActionButtonTemplate")
  popLeaveSecure:SetAllPoints(enter)
  popLeaveSecure:SetFrameLevel(enter:GetFrameLevel() + 11)
  popLeaveSecure:RegisterForClicks("LeftButtonUp")
  popLeaveSecure:SetAttribute("useOnKeyDown", false)
  popLeaveSecure:SetAttribute("type", "click")
  popLeaveSecure:SetAttribute("clickbutton", leave)
  popLeaveSecure:SetText(RED_FONT_COLOR:WrapTextInColorCode("No: Leave Queue"))
  popLeaveSecure:Hide()

  popBlockBtn = CreateFrame("Button", nil, dialog, "UIPanelButtonTemplate")
  popBlockBtn:SetAllPoints(enter)
  popBlockBtn:SetFrameLevel(enter:GetFrameLevel() + 12)
  popBlockBtn:SetText(RED_FONT_COLOR:WrapTextInColorCode("No: Do Not Enter"))
  popBlockBtn:SetScript("OnClick", function()
    UIErrorsFrame:AddExternalErrorMessage("Different battlegrounds. Press Leave Queue instead.")
  end)
  popBlockBtn:Hide()

  dialog:HookScript("OnShow", function()
    if ns.UpdatePopGuard then ns.UpdatePopGuard() end
  end)
end

local function IsBlockVerdict(v)
  return v == "no" or v == "wrong" or v == "missing"
end

function ns.UpdatePopGuard()
  EnsurePopOverlays()
  if not popWaitBtn then return end
  local st = MyQueueState()
  local go = ns.attempt
  local verdict = go and go.verdict or nil
  local inCombat = InCombatLockdown()

  if go and go.verdictAt and IsBlockVerdict(verdict) and (GetTimePreciseSec() - go.verdictAt) > NO_LATCH_TTL then
    verdict = nil
  end

  if st ~= "confirm" or not go then
    popWaitUntil = 0
    popWaitBtn:Hide()
    popBlockBtn:Hide()
    if not inCombat then popLeaveSecure:Hide() end
    return
  end

  if IsBlockVerdict(verdict) then
    popWaitBtn:Hide()
    if not inCombat then
      popBlockBtn:Hide()
      popLeaveSecure:Show()
    else
      popBlockBtn:Show()
    end
  elseif verdict == "yes" then
    popWaitBtn:Hide()
    popBlockBtn:Hide()
    if not inCombat then popLeaveSecure:Hide() end
  else
    local now = GetTimePreciseSec()
    if popWaitUntil == 0 then popWaitUntil = now + POP_WAIT + VOTE_WAIT + 1.0 end
    if now < popWaitUntil then
      popWaitBtn:Show()
      popBlockBtn:Hide()
      if not inCombat then popLeaveSecure:Hide() end
      C_Timer.After(math.max(0.2, popWaitUntil - now + 0.05), ns.UpdatePopGuard)
    else
      popWaitBtn:Hide()
      popBlockBtn:Hide()
      if not inCombat then popLeaveSecure:Hide() end
    end
  end
end

-- Attempt lifecycle & frame-accurate 3-hop firing ----------------------------------------------------------------

local syncFrame = CreateFrame("Frame")
syncFrame:Hide()

local function StopAttemptTimers(go)
  if not go then return end
  if go.lateTimer then go.lateTimer:Cancel(); go.lateTimer = nil end
  if go.waitTimer then go.waitTimer:Cancel(); go.waitTimer = nil end
  if go.voteTimer then go.voteTimer:Cancel(); go.voteTimer = nil end
  if go.lockTimer then go.lockTimer:Cancel(); go.lockTimer = nil end
  if go.lockTimer2 then go.lockTimer2:Cancel(); go.lockTimer2 = nil end
  if go.armCheckTimer then go.armCheckTimer:Cancel(); go.armCheckTimer = nil end
end

function ns.ResetSyncState()
  if ns.attempt and ns.attempt.verdict then
    ns.lastAttempt = {
      verdict = ns.attempt.verdict,
      text = ns.attempt.text,
      spreadQ = ns.attempt.spreadQ,
      spreadC = ns.attempt.spreadC,
    }
  end
  StopAttemptTimers(ns.attempt)
  ns.attempt = nil
  syncFrame:Hide()
  ns.UpdatePopGuard()
end

local function ActivePartyCount()
  local S = ns.session
  if not S then return 0 end
  local n = 0
  for k = 1, S.maxParties do
    if S.parties[k] and S.parties[k].leader then n = n + 1 end
  end
  return n
end

local function SpreadOf(tbl)
  local S = ns.session
  if not S then return 0, 0 end
  local count, low, high = 0, math.huge, -math.huge
  for k = 1, S.maxParties do
    if S.parties[k] and S.parties[k].leader then
      local v = tbl[k]
      if v then
        count = count + 1
        if v < low then low = v end
        if v > high then high = v end
      end
    end
  end
  return count, count > 1 and (high - low) or 0
end

local function WrongMaps(go)
  local S = ns.session
  if not S then return false end
  local first
  for k = 1, S.maxParties do
    if S.parties[k] and S.parties[k].leader then
      local m = go.maps[k]
      if not m or m == "" then return false end
      if not first then first = m elseif m ~= first then return true end
    end
  end
  return false
end

local function AdaptivePopLimit(n)
  local base = n <= 2 and POP_WINDOW_2 or POP_WINDOW_3
  local cap = n <= 2 and 0.75 or 0.90
  local maxHalfRtt = 0
  for _, partner in ipairs(ns.PartnerLeaders()) do
    local peer = ns.peers[partner.leader]
    if peer and peer.rtt and peer.rtt * 0.5 > maxHalfRtt then
      maxHalfRtt = peer.rtt * 0.5
    end
  end
  return math.min(cap, base + maxHalfRtt)
end

local BroadcastAttemptEvent
local EvaluateAttempt

local function CastVote(go, vote)
  local S = ns.session
  if not (S and go and ns.IsPartyLeaderInSession() and S.mySlot) then return end
  if go.myVote == "no" or go.myVote == vote then return end
  go.myVote = vote
  go.myVoteAt = GetTimePreciseSec()
  go.votes[S.mySlot] = vote
  BroadcastAttemptEvent("V", go.id, S.mySlot, vote)
  if vote == "yes" and not go.voteTimer then
    go.voteTimer = C_Timer.NewTimer(VOTE_WAIT, function()
      if ns.attempt == go then
        go.voteTimedOut = true
        EvaluateAttempt()
        ns.Refresh()
      end
    end)
  end
end

EvaluateAttempt = function()
  local S, go = ns.session, ns.attempt
  if not (S and go) then return end
  if go.verdict == "no" then return end

  local n = ActivePartyCount()
  if n < 2 then return end

  local pops, popSpread = SpreadOf(go.c)
  local queued, queueSpread = SpreadOf(go.q)
  go.spreadQ, go.spreadC = queueSpread, popSpread

  local popLimit = AdaptivePopLimit(n)
  local rawPop
  if pops >= n then
    rawPop = (not WrongMaps(go) and popSpread <= popLimit) and "yes" or "no"
  elseif pops > 0 and (go.verdict == "wrong" or go.verdict == "missing" or go.popTimedOut) then
    rawPop = "no"
  end

  local anyNo, allYes = false, true
  for k = 1, S.maxParties do
    if S.parties[k] and S.parties[k].leader then
      local v = go.votes[k]
      if v == "no" then anyNo = true end
      if v ~= "yes" then allYes = false end
    end
  end

  local verdict
  if anyNo or rawPop == "no" then
    CastVote(go, "no")
    verdict = "no"
  elseif rawPop == "yes" then
    if ns.IsPartyLeaderInSession() then
      CastVote(go, "yes")
      allYes = true
      for k = 1, S.maxParties do
        if S.parties[k] and S.parties[k].leader and go.votes[k] ~= "yes" then
          allYes = false
          break
        end
      end
      if allYes then
        verdict = "yes"
      elseif go.voteTimedOut then
        CastVote(go, "no")
        verdict = "no"
      else
        verdict = "checking"
      end
    else
      verdict = "yes"
    end
  elseif go.verdict == "yes" then
    return
  elseif pops > 0 then
    verdict = "checking"
  elseif queued >= n then
    verdict = WrongMaps(go) and "wrong" or (queueSpread <= QUEUE_WINDOW and "queued" or "redo")
  elseif go.late then
    verdict = "missing"
  end

  if verdict and verdict ~= go.verdict then
    local baseText, color, sound = unpack(VERDICTS[verdict])
    local detail = baseText
    if verdict == "queued" then
      detail = ("All %d parties queued within %dms. Wait for the pop."):format(n, math.floor(queueSpread * 1000 + 0.5))
    elseif verdict == "checking" then
      detail = rawPop == "yes" and "Match ready. Waiting for leader consensus." or "Match ready. Checking all parties."
    elseif verdict == "redo" then
      detail = ("Queued %.2fs apart. Leaders leave queue and try again."):format(queueSpread)
    elseif verdict == "yes" then
      detail = ("Same battleground (%.2fs pop spread). Press Enter Battle."):format(popSpread)
    elseif verdict == "no" and pops >= n and not anyNo then
      detail = ("Different battlegrounds (%.2fs pop spread). Press Leave Queue."):format(popSpread)
    elseif verdict == "no" and go.voteTimedOut then
      detail = "No consensus from every leader. Press Leave Queue."
    elseif verdict == "no" and anyNo then
      detail = "A leader reported a split. Press Leave Queue."
    elseif verdict == "no" then
      detail = "Not all parties popped together. Press Leave Queue."
    end
    go.verdict, go.text, go.verdictAt = verdict, detail, GetTimePreciseSec()
    if verdict ~= "checking" then
      ns.Alert(detail, color)
      if sound then PlaySound(sound) end
    end
    if ns.IsPartyLeaderInSession() then
      if verdict == "yes" or IsBlockVerdict(verdict) or verdict == "redo" then
        ns.SendPartyChat(detail)
      end
      ns.SendSession("VER", "VER", S.id, go.id, verdict, detail)
      ns.SendOwnPartyAddon("VER", S.id, go.id, verdict, detail)
    end
    ns.UpdatePopGuard()
    ns.Refresh()
  end
end

local function FireAutoQueue(go)
  go.fired = true
  go.firedAt = GetTimePreciseSec()
  local S = ns.session
  if not (S and ns.IsPartyLeaderInSession()) then return end

  SyncOpenGossipState()
  local opt = bmNpc and QueueOptionId()
  if not opt then
    ns.Alert("Queue now. Click the battlemaster queue option.", GREEN_FONT_COLOR, 3)
    PlaySound(SOUNDKIT.RAID_WARNING)
    return
  end

  lastBmNpc = bmNpc
  lastBmOpt = opt
  C_GossipInfo.SelectOption(opt)
  ns.Alert("Queueing.", GREEN_FONT_COLOR, 2)
  PlaySound(SOUNDKIT.READY_CHECK)

  C_Timer.After(QUEUE_CHECK, function()
    if ns.attempt == go and not go.q[S.mySlot] and not ns.IsLocalQueued() then
      ns.Alert("Queue did not register. Click the battlemaster option now.", YELLOW_FONT_COLOR, 3)
      PlaySound(SOUNDKIT.RAID_WARNING)
    end
  end)
end

syncFrame:SetScript("OnUpdate", function()
  local go = ns.attempt
  if not go then
    syncFrame:Hide()
    return
  end
  local now = GetTimePreciseSec()
  local remaining = math.ceil(go.localTarget - now)
  if remaining > 0 and remaining ~= go.lastAnnounced then
    go.lastAnnounced = remaining
    if remaining <= 5 or remaining == COUNTDOWN then
      ns.Alert(remaining == COUNTDOWN and ("Queue in %d."):format(remaining) or tostring(remaining),
        NORMAL_FONT_COLOR, 1)
      if remaining == COUNTDOWN or remaining <= 3 then
        PlaySound(remaining <= 3 and SOUNDKIT.UI_BATTLEGROUND_COUNTDOWN_TIMER or SOUNDKIT.RAID_WARNING)
      end
    end
    ns.Refresh()
  end
  if not go.fired and go.isLeader and now >= go.fireAt then
    FireAutoQueue(go)
    ns.Refresh()
  elseif not go.fired and not go.isLeader and now >= go.localTarget then
    go.fired = true
    ns.Alert("Leaders queueing now.", GREEN_FONT_COLOR, 3)
    PlaySound(SOUNDKIT.READY_CHECK)
    ns.Refresh()
  end
  if go.fired then
    syncFrame:Hide()
  end
end)

local function BeginLocalAttempt(attemptId, starter, localTarget, isLeader)
  StopAttemptTimers(ns.attempt)
  -- 3 one-way trips (1.5 * RTT): SelectOption -> BATTLEFIELDS_SHOW -> JoinBattlefield hits server at localTarget.
  local leadTime = isLeader and (1.5 * EffectiveRttSec()) or 0
  local go = {
    id = attemptId,
    starter = starter,
    localTarget = localTarget,
    fireAt = localTarget - leadTime,
    isLeader = isLeader,
    fired = false,
    lastAnnounced = nil,
    armed = {},
    votes = {},
    q = {}, bm = {}, c = {}, maps = {},
    verdict = nil, text = nil,
  }
  if isLeader and ns.session and ns.session.mySlot then
    go.armed[ns.session.mySlot] = true
  end
  ns.attempt = go
  local remaining = math.max(0.5, localTarget - GetTimePreciseSec())
  go.lateTimer = C_Timer.NewTimer(remaining + LATE_CHECK, function()
    if ns.attempt == go then
      go.late = true
      EvaluateAttempt()
      ns.Refresh()
    end
  end)
  syncFrame:Show()
  if isLeader then
    ns.SendPartyChat(("All parties queue together in %d seconds. Wait for the verdict."):format(math.ceil(remaining)))
    ns.SendOwnPartyAddon("GOE", ns.session.id, attemptId, math.ceil(remaining))
  end
  if ns.Open and not InCombatLockdown() and not (ns.session and ns.session.inBattle) then ns.Open() end
  ns.Refresh()
end

-- Leaders by Ping Advisor (post 12-16 queue change: every leader under 40 ms, within 10 ms spread) ---------------

local function PingScore(set)
  local lo, hi = math.huge, 0
  for _, c in pairs(set) do
    if c.ms < lo then lo = c.ms end
    if c.ms > hi then hi = c.ms end
  end
  local gap = hi - lo
  return { (hi >= PING_GOOD and 2 or 0) + (gap >= PING_CLOSE and 1 or 0), gap, hi }
end

local function PingBetter(a, b)
  if a[1] ~= b[1] then return a[1] < b[1] end
  if a[2] ~= b[2] then return a[2] < b[2] end
  return a[3] < b[3]
end

local function BestPingSet(groups)
  local best, pick = nil, {}
  local function Walk(i)
    if i > #groups then
      local s = PingScore(pick)
      if not best or PingBetter(s, best.s) then
        local copy = {}
        for k = 1, #groups do copy[k] = pick[k] end
        best = { s = s, set = copy }
      end
      return
    end
    for _, c in ipairs(groups[i].cands) do
      pick[i] = c
      Walk(i + 1)
    end
    pick[i] = nil
  end
  Walk(1)
  return best
end

function ns.GetLeaderPingAdvice()
  local S = ns.session
  if not S then return nil end
  local groups = {}
  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.leader then
      local cands, cur = {}, nil
      local ldrMs = (k == S.mySlot) and ns.WorldLatencyMs() or (p.pingMs or 0)
      for _, m in ipairs(p.members or {}) do
        local ms = m.pingMs or 0
        if m.name == p.leader and ms <= 0 then ms = ldrMs end
        if ms > 0 then cands[#cands + 1] = { name = m.name, ms = ms } end
        if m.name == p.leader then cur = { name = m.name, ms = ms } end
      end
      if not cur then
        cur = { name = p.leader, ms = ldrMs }
        if cur.ms > 0 then cands[#cands + 1] = cur end
      end
      if #cands > 0 then
        groups[#groups + 1] = { slot = k, cands = cands, cur = cur }
      end
    end
  end
  if #groups < 2 then return nil end

  local use, drop = groups, nil
  local best = BestPingSet(groups)
  if #groups == 3 and best.s[1] >= 2 then
    for d = 1, 3 do
      local two = {}
      for i = 1, 3 do if i ~= d then two[#two + 1] = groups[i] end end
      local b2 = BestPingSet(two)
      if b2.s[1] < 2 and (not drop or PingBetter(b2.s, drop.best.s)) then
        drop = { best = b2, two = two, out = groups[d] }
      end
    end
    if drop then use, best = drop.two, drop.best end
  end

  -- Keep the current leader while the set stays in the same tier and within PING_KEEP ms.
  for i, g in ipairs(use) do
    if g.cur and g.cur.ms > 0 and best.set[i].name ~= g.cur.name then
      local trial = {}
      for j = 1, #use do trial[j] = best.set[j] end
      trial[i] = g.cur
      local s = PingScore(trial)
      if s[1] == best.s[1] and s[2] - best.s[2] < PING_KEEP and s[3] - best.s[3] < PING_KEEP then
        best.set[i], best.s = g.cur, s
      end
    end
  end

  local swaps = {}
  for i, g in ipairs(use) do
    if best.set[i].name ~= g.cur.name then
      swaps[#swaps + 1] = {
        slot = g.slot, current = g.cur.name, currentMs = g.cur.ms,
        suggested = best.set[i].name, suggestedMs = best.set[i].ms,
      }
    end
  end

  local step, gap, hi = best.s[1], best.s[2], best.s[3]
  local ok = (not drop) and (#swaps == 0) and (step == 0)
  local label
  if drop then
    label = ("Ping: Party %d over %dms (queue 2)"):format(drop.out.slot, PING_GOOD)
  elseif #swaps > 0 then
    local sw = swaps[1]
    label = ("Swap P%d lead: %s (%dms)"):format(sw.slot, ns.Display(sw.suggested), sw.suggestedMs)
  elseif step == 0 then
    label = ("Ping: leaders %dms apart"):format(gap)
  elseif step == 1 then
    label = ("Ping: leaders %dms apart"):format(gap)
  else
    label = ("Ping: leader at %dms (40ms+ splits)"):format(hi)
  end

  return { ok = ok, step = step, gap = gap, hi = hi, swaps = swaps, dropSlot = drop and drop.out.slot or nil, label = label }
end

-- Structured Pre-Flight Readiness Checks (transparent for leaders AND party members) -----------------------------

function ns.GetReadinessChecks()
  local S = ns.session
  if not S then return nil end

  local activeN, bmReadyN, bmBgs, missingBm = 0, 0, {}, {}
  local anyRaid, anyStaleSync, worstHalfMs = false, false, 0
  local nowPrecise = GetTimePreciseSec()

  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.leader then
      activeN = activeN + 1
      if p.inRaid then anyRaid = true end
      local npc = (k == S.mySlot) and select(1, ns.GetLocalBattlemaster()) or (p.bmNpc or "")
      local bg = (k == S.mySlot) and select(2, ns.GetLocalBattlemaster()) or (p.bmBg or (npc ~= "" and ns.db.battlemasters[npc]) or "")
      if npc ~= "" then
        bmReadyN = bmReadyN + 1
        if bg ~= "" then bmBgs[bg] = true end
      else
        missingBm[#missingBm + 1] = "P" .. k
      end
      if p.leader ~= ns.me then
        local peer = ns.peers[p.leader]
        if peer and peer.rtt and (nowPrecise - (peer.at or 0)) < 90 then
          worstHalfMs = math.max(worstHalfMs, math.floor(peer.rtt * 500 + 0.5))
        elseif p.syncRttMs and p.syncRttMs > 0 then
          worstHalfMs = math.max(worstHalfMs, p.syncRttMs)
        else
          anyStaleSync = true
        end
      end
    end
  end

  local bgCount, singleBg = 0, nil
  for bg in pairs(bmBgs) do bgCount = bgCount + 1; singleBg = bg end
  local bgMismatch = bgCount > 1

  local bracket = ns.SessionBracketProblem()
  local deserters = ns.SessionDeserters()
  local offline = ns.SessionOfflineMembers()
  local pingAdvice = ns.GetLeaderPingAdvice()

  local partiesOk = activeN >= 2
  local partiesLabel = ("%d/%d parties"):format(activeN, S.maxParties)

  local clocksOk = (activeN >= 2) and (not anyStaleSync)
  local clocksLabel = activeN < 2 and "Clocks waiting"
    or anyStaleSync and "Clocks syncing"
    or ("Clocks ±%dms"):format(worstHalfMs)

  local bmOk = (activeN >= 2) and (bmReadyN == activeN) and (not bgMismatch) and (not anyRaid)
  local bmLabel
  if anyRaid then
    bmLabel = "Convert raid to party"
  elseif bgMismatch then
    bmLabel = "Different battlegrounds"
  elseif bmReadyN == activeN and activeN > 0 then
    bmLabel = singleBg and ("%d/%d at %s"):format(bmReadyN, activeN, singleBg) or ("%d/%d at battlemaster"):format(bmReadyN, activeN)
  else
    bmLabel = ("Need battlemaster: %s"):format(table.concat(missingBm, ", "))
  end

  local healthOk = (not bracket) and (#deserters == 0) and (#offline == 0)
  local healthLabel = "Clear"
  if #deserters > 0 then
    healthLabel = "Deserter: " .. deserters[1]
  elseif #offline > 0 then
    healthLabel = "Offline: " .. offline[1]
  elseif bracket then
    healthLabel = "Level bracket mismatch"
  end

  return {
    partiesOk = partiesOk, partiesLabel = partiesLabel,
    clocksOk = clocksOk, clocksLabel = clocksLabel,
    bmOk = bmOk, bmLabel = bmLabel,
    healthOk = healthOk, healthLabel = healthLabel,
    pingAdvice = pingAdvice,
    allOk = partiesOk and bmOk and healthOk,
  }
end

function ns.AllLeadersReadyForRequeue()
  local S = ns.session
  if not S or S.inBattle or ns.IsLocalQueued() then return false end
  local activeN = 0
  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.leader then
      activeN = activeN + 1
      local npc = (k == S.mySlot) and select(1, ns.GetLocalBattlemaster()) or (p.bmNpc or "")
      if npc == "" then return false end
    end
  end
  return activeN >= 2
end

function ns.QueueBlocker()
  local S = ns.session
  if not S then return "Join or create a session first." end
  if not ns.IsPartyLeaderInSession() then return "Only a party leader can start the queue." end
  if S.inBattle then return "Finish this battleground first." end
  local n = ActivePartyCount()
  if n < 2 then return "At least 2 parties are needed to sync queue." end

  local bracket = ns.SessionBracketProblem()
  if bracket then return bracket end

  local deserters, mins = ns.SessionDeserters()
  if #deserters > 0 then
    return ("%s %s Deserter (%d min)."):format(table.concat(deserters, ", "), #deserters == 1 and "has" or "have", mins)
  end

  local offline = ns.SessionOfflineMembers()
  if #offline > 0 then
    return ("Offline player blocks queue: %s."):format(table.concat(offline, ", "))
  end

  if ns.IsLocalQueued() then return "Leave your current queue first." end

  local myNpc, myBg = ns.GetLocalBattlemaster()
  if myNpc == "" then return "Open a battlemaster gossip window and do not queue yet." end

  local missing, firstBg, firstLeader = {}, nil, nil
  for k = 1, S.maxParties do
    local p = S.parties[k]
    if p and p.leader then
      if p.inRaid then
        return ("Party %d (%s) is still a raid. Convert to party first."):format(k, ns.Display(p.leader))
      end
      local npc = (k == S.mySlot) and myNpc or (p.bmNpc or "")
      local bg = (k == S.mySlot) and myBg or (p.bmBg or (npc ~= "" and ns.db.battlemasters[npc]) or "")
      if npc == "" then
        missing[#missing + 1] = ("Party %d (%s)"):format(k, ns.Display(p.leader))
      elseif bg ~= "" then
        if firstBg and bg ~= firstBg then
          return ("Battleground mismatch: %s is at %s, %s is at %s."):format(firstLeader, firstBg, ns.Display(p.leader), bg)
        elseif not firstBg then
          firstBg, firstLeader = bg, ns.Display(p.leader)
        end
      end
    end
  end
  if #missing > 0 then
    return ("Waiting for battlemaster window: %s."):format(table.concat(missing, ", "))
  end
  return nil
end

function ns.StartSyncedQueue()
  local blocker = ns.QueueBlocker()
  if blocker then
    UIErrorsFrame:AddExternalErrorMessage(blocker)
    return
  end
  local S = ns.session
  attemptCounter = attemptCounter + 1
  local attemptId = ("%s-%d"):format(ns.me:sub(1, 4), attemptCounter)
  local targetA = GetTimePreciseSec() + COUNTDOWN

  BeginLocalAttempt(attemptId, ns.me, targetA, true)

  for _, partner in ipairs(ns.PartnerLeaders()) do
    local peer = ns.peers[partner.leader]
    local off = peer and peer.offset or nil
    ns.WhisperUrgent(partner.leader, "GO", S.id, attemptId, COUNTDOWN, ("%.6f"):format(targetA), off and ("%.6f"):format(off) or "")
  end
  ns.SendSession("GOE", "GOE", S.id, attemptId, COUNTDOWN)

  -- Fresh 5-packet NTP calibration burst, then two redundant GOL locks (at 2.2s and 4.2s) using lowest-RTT sample.
  ns.CalibratePeers(5)
  local go = ns.attempt
  if go then
    local function SendLocks()
      if not (ns.attempt == go and not go.fired and ns.session and ns.session.id == S.id) then return end
      for _, partner in ipairs(ns.PartnerLeaders()) do
        local peer = ns.peers[partner.leader]
        if peer and peer.offset then
          ns.WhisperUrgent(partner.leader, "GOL", S.id, attemptId, ("%.6f"):format(targetA), ("%.6f"):format(peer.offset))
        end
      end
    end
    go.lockTimer = C_Timer.NewTimer(2.2, SendLocks)
    go.lockTimer2 = C_Timer.NewTimer(4.2, SendLocks)
    -- Armed + clock-calibrated gate at T-2.0s: never fire blind if a leader missed GO or has no clock offset!
    go.armCheckTimer = C_Timer.NewTimer(math.max(2.5, COUNTDOWN - 2.0), function()
      if not (ns.attempt == go and not go.fired and ns.session and ns.session.id == S.id) then return end
      local missing, uncalibrated = {}, {}
      for k = 1, S.maxParties do
        local p = S.parties[k]
        if p and p.leader then
          if not go.armed[k] then
            missing[#missing + 1] = ("Party %d (%s)"):format(k, ns.Display(p.leader))
          elseif p.leader ~= ns.me and not (ns.peers[p.leader] and ns.peers[p.leader].offset) then
            uncalibrated[#uncalibrated + 1] = ("Party %d (%s)"):format(k, ns.Display(p.leader))
          end
        end
      end
      if #missing > 0 then
        ns.AbortCountdown(("Aborted before zero: %s did not confirm ready."):format(table.concat(missing, ", ")))
      elseif #uncalibrated > 0 then
        ns.AbortCountdown(("Aborted before zero: clock sync missing for %s."):format(table.concat(uncalibrated, ", ")))
      end
    end)
  end
end

function ns.AbortCountdown(reason)
  local S, go = ns.session, ns.attempt
  if not (S and go) or go.fired then return end
  local id = go.id
  reason = reason or "Countdown cancelled."
  ns.ResetSyncState()
  ns.SendSession(nil, "ABORT", S.id, id, reason)
  ns.SendOwnPartyAddon("ABORT", S.id, id, reason)
  for _, partner in ipairs(ns.PartnerLeaders()) do
    ns.WhisperUrgent(partner.leader, "ABORT", S.id, id, reason)
  end
  ns.Alert(reason, YELLOW_FONT_COLOR)
  PlaySound(SOUNDKIT.RAID_WARNING)
  ns.Refresh()
end

-- Reporting BM, Q, and POP in calibrated server-time clock -------------------------------------------------------

BroadcastAttemptEvent = function(kind, ...)
  local S = ns.session
  if not S then return end
  for _, partner in ipairs(ns.PartnerLeaders()) do
    ns.WhisperUrgent(partner.leader, kind, S.id, ...)
  end
  ns.SendSession(nil, kind, S.id, ...)
end

local function RecordSyncSample(slot, kind, delta, mapName, npcId)
  local go = ns.attempt
  if not (go and slot and delta) then return end
  if mapName and mapName ~= "" and npcId and npcId ~= "" and npcId ~= "0" and ns.db then
    ns.db.battlemasters[npcId] = mapName
  end
  if kind == "BM" then
    go.bm[slot] = delta
  elseif kind == "Q" then
    go.q[slot] = delta
    if mapName and mapName ~= "" then go.maps[slot] = mapName end
  elseif kind == "POP" then
    go.c[slot] = delta
    if not go.waitTimer then
      go.waitTimer = C_Timer.NewTimer(POP_WAIT, function()
        if ns.attempt == go then
          go.popTimedOut = true
          EvaluateAttempt()
          ns.Refresh()
        end
      end)
    end
  end
  EvaluateAttempt()
  ns.Refresh()
end

-- Incoming Sync Message Handler ----------------------------------------------------------------------------------

function ns.OnSyncMessage(distribution, sender, kind, a, b, c, d, e, f)
  local S = ns.session
  if not S or ns.NormalizeSessionId(a) ~= S.id then return false end

  if kind == "PING" then
    local t2 = GetTimePreciseSec()
    ns.WhisperUrgent(sender, "PONG", S.id, b, c, ("%.6f"):format(t2))
    return true
  elseif kind == "PONG" then
    local t3 = GetTimePreciseSec()
    local t1, t2 = tonumber(c), tonumber(d)
    if t1 and t2 and t3 >= t1 then
      local rtt = t3 - t1
      local offset = t2 - (t1 + t3) * 0.5
      local peer = ns.peers[sender] or {}
      if not peer.burstBest or rtt < peer.burstBest then
        peer.burstBest = rtt
        peer.rtt = rtt
        peer.offset = offset
        peer.at = t3
        ns.peers[sender] = peer
        for k = 1, S.maxParties do
          if S.parties[k] and S.parties[k].leader == sender then
            S.parties[k].syncRttMs = math.floor(rtt * 500 + 0.5)
            S.parties[k].syncAt = t3
          end
        end
        ns.Refresh()
      end
    end
    return true
  elseif kind == "GO" then
    if not ns.IsPartyLeaderInSession() then return true end
    local attemptId, secs, targetA, offsetStr = b, tonumber(c) or COUNTDOWN, tonumber(d), e
    -- Simultaneous-start tie-breaker: keep the attempt whose starter sorts alphabetically first.
    if ns.attempt and not ns.attempt.fired and ns.attempt.starter and ns.attempt.starter < sender then
      return true
    end
    local off = tonumber(offsetStr)
    local localTarget = (targetA and off) and (targetA + off) or (GetTimePreciseSec() + secs - (0.5 * EffectiveRttSec()))
    BeginLocalAttempt(attemptId, sender, localTarget, true)
    local bmReady = (select(1, ns.GetLocalBattlemaster()) ~= "" and not ns.IsLocalQueued()) and "1" or "0"
    ns.WhisperUrgent(sender, "GOA", S.id, attemptId, S.mySlot, bmReady)
    ns.SendSession(nil, "GOA", S.id, attemptId, S.mySlot, bmReady)
    return true
  elseif kind == "GOL" then
    local go = ns.attempt
    local attemptId, targetA, off = b, tonumber(c), tonumber(d)
    if go and go.id == attemptId and not go.fired and targetA and off then
      go.localTarget = targetA + off
      go.fireAt = go.localTarget - (1.5 * EffectiveRttSec())
      go.locked = true
      local bmReady = (select(1, ns.GetLocalBattlemaster()) ~= "" and not ns.IsLocalQueued()) and "1" or "0"
      ns.WhisperUrgent(sender, "GOA", S.id, attemptId, S.mySlot, bmReady)
      ns.Refresh()
    end
    return true
  elseif kind == "GOA" then
    local go = ns.attempt
    local attemptId, slot, bmReady = b, tonumber(c), (d == "1")
    if go and go.id == attemptId and slot then
      go.armed[slot] = bmReady
      if not bmReady and go.starter == ns.me and not go.fired then
        ns.AbortCountdown(("Aborted: Party %d (%s) is not ready at a battlemaster."):format(slot, ns.Display(sender)))
      else
        ns.Refresh()
      end
    end
    return true
  elseif kind == "GOE" then
    if ns.IsPartyLeaderInSession() then return true end
    local attemptId, secs = b, tonumber(c) or COUNTDOWN
    if ns.attempt and ns.attempt.id == attemptId then return true end
    BeginLocalAttempt(attemptId, sender, GetTimePreciseSec() + secs, false)
    return true
  elseif kind == "ABORT" then
    local go = ns.attempt
    if go and go.id == b and not go.fired then
      local reason = (c and c ~= "") and ns.Plain(c) or ("Countdown cancelled by %s."):format(ns.Display(sender))
      ns.ResetSyncState()
      ns.Alert(reason, YELLOW_FONT_COLOR)
      PlaySound(SOUNDKIT.RAID_WARNING)
      ns.Refresh()
    end
    return true
  elseif kind == "RESET" then
    local go = ns.attempt
    if go and go.id == b then
      ns.ResetSyncState()
      ns.Refresh()
    end
    return true
  elseif kind == "BM" or kind == "Q" or kind == "POP" then
    local go = ns.attempt
    if go and go.id == b then
      RecordSyncSample(tonumber(c), kind, tonumber(d), e, f)
    end
    return true
  elseif kind == "V" then
    local go = ns.attempt
    local slot, vote = tonumber(c), d
    if go and go.id == b and slot and S.parties[slot] and S.parties[slot].leader == sender and (vote == "yes" or vote == "no") then
      if go.votes[slot] ~= "no" then
        go.votes[slot] = vote
        EvaluateAttempt()
        ns.Refresh()
      end
    end
    return true
  elseif kind == "VER" then
    local go = ns.attempt
    if go and go.id == b and not ns.IsPartyLeaderInSession() and VERDICTS[c] then
      local baseText, color, sound = unpack(VERDICTS[c])
      go.verdict = c
      go.text = (d and d ~= "") and ns.Plain(d) or baseText
      go.verdictAt = GetTimePreciseSec()
      if c == "yes" or IsBlockVerdict(c) then
        ns.Alert(go.text, color)
        if sound then PlaySound(sound) end
      end
      ns.UpdatePopGuard()
      ns.Refresh()
    end
    return true
  end
  return false
end

-- Events for Gossip, BATTLEFIELDS_SHOW, UPDATE_BATTLEFIELD_STATUS, Combat ----------------------------------------

local prevQueueState = "none"

local function OnGossipChange(isOpen)
  local wasOpen = bmNpc ~= nil
  bmNpc, bmBg = nil, nil
  if isOpen and QueueOptionId() then
    local guid = ns.SafeString(UnitGUID("npc"))
    bmNpc = guid and select(6, strsplit("-", guid)) or "0"
    local known = (bmNpc ~= "0" and ns.db and ns.db.battlemasters[bmNpc]) or ""
    bmBg = known ~= "" and known or InferBgFromGossip()
    if bmNpc ~= "0" and bmBg ~= "" and ns.db and not ns.db.battlemasters[bmNpc] then
      ns.db.battlemasters[bmNpc] = bmBg
    end
    lastBmNpc = bmNpc
  end
  local S = ns.session
  if not (S and ns.IsPartyLeaderInSession()) or S.inBattle then return end
  if not wasOpen and bmNpc then
    -- Freshly arrived at a battlemaster: proactively calibrate NTP clocks now.
    ns.CalibratePeers(3)
  end
  if wasOpen and not bmNpc and ns.attempt and not ns.attempt.fired then
    ns.AbortCountdown("Countdown cancelled: a leader closed the battlemaster window.")
  end
  ns.ReportOwnParty()
  ns.Refresh()
end

local function OnBattlefieldStatus()
  local st, mapName, idx = MyQueueState()
  local S, go = ns.session, ns.attempt

  if st == "queued" and lastBmNpc and lastBmNpc ~= "0" and mapName ~= "" and ns.db then
    ns.db.battlemasters[lastBmNpc] = mapName
    if lastBmOpt then ns.db.bmOptions[lastBmNpc] = lastBmOpt end
    if bmNpc == lastBmNpc then bmBg = mapName end
  end

  if st == "queued" and mapName ~= "" and S and ns.IsSessionHost() and S.bg ~= mapName then
    -- Keep the advertised battleground in sync when a session swaps to another battlemaster.
    ns.SetSessionBG(mapName)
  end

  if st == "queued" and go and go.fired and bmNpc and C_GossipInfo and C_GossipInfo.CloseGossip then
    C_GossipInfo.CloseGossip()
  end

  -- Replay the alert right when a late pop opens PVPReadyDialog so nobody enters on a split.
  if st == "confirm" and prevQueueState ~= "confirm" and go and go.verdict then
    if IsBlockVerdict(go.verdict) then
      local msg = go.text or VERDICTS.no[1]
      ns.Alert(msg, RED_FONT_COLOR)
      PlaySound(SOUNDKIT.RAID_WARNING)
      if S and ns.IsPartyLeaderInSession() then ns.SendPartyChat(msg) end
    elseif go.verdict == "yes" then
      ns.Alert(go.text or VERDICTS.yes[1], GREEN_FONT_COLOR)
      PlaySound(SOUNDKIT.READY_CHECK)
    end
  end

  if S and ns.IsPartyLeaderInSession() and not S.inBattle then
    -- NEVER broadcast RESET when leaving queue after NO/wrong/missing: keep NO latched for late-popping parties!
    if (prevQueueState == "queued" or prevQueueState == "confirm") and st == "none" and go
      and not IsBlockVerdict(go.verdict) and go.verdict ~= "yes" then
      local oldId = go.id
      ns.ResetSyncState()
      BroadcastAttemptEvent("RESET", oldId)
      ns.SendOwnPartyAddon("RESET", S.id, oldId)
      ns.ReportOwnParty()
    elseif go then
      -- Subtract the server->client download leg (0.5 * RTT) to report true server enqueue / pop instant!
      local serverDelta = (GetTimePreciseSec() - go.localTarget) - (0.5 * EffectiveRttSec())
      if st == "queued" and not go.q[S.mySlot] then
        RecordSyncSample(S.mySlot, "Q", serverDelta, mapName, lastBmNpc or "0")
        BroadcastAttemptEvent("Q", go.id, S.mySlot, ("%.4f"):format(serverDelta), mapName, lastBmNpc or "0")
      elseif st == "confirm" and not go.c[S.mySlot] then
        local exp = idx and GetBattlefieldPortExpiration and GetBattlefieldPortExpiration(idx) or 0
        RecordSyncSample(S.mySlot, "POP", serverDelta)
        BroadcastAttemptEvent("POP", go.id, S.mySlot, ("%.4f"):format(serverDelta), tostring(exp))
      end
    end
    ns.ReportOwnParty()
  end

  prevQueueState = st
  ns.UpdatePopGuard()
  ns.Refresh()
end

hooksecurefunc(C_GossipInfo, "SelectOption", function(optId)
  if bmNpc then lastBmNpc, lastBmOpt = bmNpc, optId end
end)

local syncEvents = CreateFrame("Frame")
syncEvents:SetScript("OnEvent", function(_, event)
  if event == "GOSSIP_SHOW" then
    OnGossipChange(true)
  elseif event == "GOSSIP_CLOSED" then
    OnGossipChange(false)
  elseif event == "BATTLEFIELDS_SHOW" then
    local S, go = ns.session, ns.attempt
    if S and go and ns.IsPartyLeaderInSession() then
      local now = GetTimePreciseSec()
      -- Learn live observed battlemaster RTT (SelectOption -> BATTLEFIELDS_SHOW) for future attempts!
      if go.firedAt and now > go.firedAt then
        local sample = now - go.firedAt
        if sample >= 0.01 and sample <= 0.60 then
          observedBmRtt = observedBmRtt and (0.5 * observedBmRtt + 0.5 * sample) or sample
        end
      end
      if not go.bm[S.mySlot] then
        local delta = (now - go.localTarget) - (0.5 * EffectiveRttSec())
        RecordSyncSample(S.mySlot, "BM", delta)
        BroadcastAttemptEvent("BM", go.id, S.mySlot, ("%.4f"):format(delta))
      end
    end
  elseif event == "UPDATE_BATTLEFIELD_STATUS" then
    OnBattlefieldStatus()
  elseif event == "PLAYER_REGEN_ENABLED" then
    ns.UpdatePopGuard()
  end
end)

EventUtil.ContinueOnPlayerLogin(function()
  EnsurePopOverlays()
  syncEvents:RegisterEvent("GOSSIP_SHOW")
  syncEvents:RegisterEvent("GOSSIP_CLOSED")
  syncEvents:RegisterEvent("BATTLEFIELDS_SHOW")
  syncEvents:RegisterEvent("UPDATE_BATTLEFIELD_STATUS")
  syncEvents:RegisterEvent("PLAYER_REGEN_ENABLED")
end)
