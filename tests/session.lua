-- Joins, reloads, sender checks, synced queueing, the community gate and tips. Run: luajit tests/session.lua
dofile("tests/sim.lua")
setParty("Ann-One","Bob-One"); setParty("Cat-Two","Dan-Two")
local ann, bob, cat, dan = newClient("Ann-One","WARRIOR"), newClient("Bob-One","PRIEST"), newClient("Cat-Two","MAGE"), newClient("Dan-Two","DRUID")
local eve, sol = newClient("Eve-Six","MAGE"), newClient("Sol-Sev","PRIEST")
run(12)
ann.ns.Open(); local W = ann.ns
check(ann.ns.member == true, "member unlocks")
W.CreateSession({ bg = "Warsong Gulch", maxParties = 3, private = false, lfm = true })
local id = W.session.id
run(5)
check(bob.ns.session and bob.ns.session.id == id and bob.ns.session.mySlot == 1, "party member follows the leader into the session")
check(cat.ns.directory[id] ~= nil, "public session is listed")
cat.ns.Open(); run(1)
cat.ns.JoinSessionById(id); run(5)
check(slots(ann) == "Ann:2 Cat:2 -", "partner takes one slot only: " .. slots(ann))
check(slots(cat) == slots(ann) and cat.ns.session.mySlot == 2, "partner sees the same slots: " .. slots(cat))
check(dan.ns.session and dan.ns.session.mySlot == 2, "partner's member follows")
eve.ns.JoinSessionById(id, true); run(4)
check(slots(ann) == "Ann:2 Cat:2 Eve:1", "solo leads party 3: " .. slots(ann))
sol.ns.JoinSessionById(id); run(4)
check(#ann.ns.session.waitlist == 1 and #cat.ns.session.waitlist == 1, "solo player lands on the list")
check(sol.ns.NextStep():find("on the list"), "applicant next step: " .. sol.ns.NextStep())
check(#ann.ns.QueueBlocker() > 0, "blocker: " .. ann.ns.NextStep())
-- host reload
ann = reload(ann); run(14)
check(slots(ann) == "Ann:2 Cat:2 Eve:1" or slots(ann) == "Ann:2 Eve:1 Cat:2", "host reload keeps partner parties: " .. slots(ann))
check(slots(cat) == slots(ann) and slots(eve) == slots(ann), "partners agree after host reload: " .. slots(cat) .. " / " .. slots(eve))
print("     bench after host reload: " .. #ann.ns.session.waitlist)
-- partner reload
cat = reload(cat); run(14)
check(select(2, slots(ann):gsub("Cat", "")) == 1 and slots(cat) == slots(ann), "partner reload keeps its slot: " .. slots(ann))
-- member reload
dan = reload(dan); run(14)
check(dan.ns.session and dan.ns.session.mySlot == cat.ns.session.mySlot, "member reload returns to the party's slot")
for _, w in ipairs(ann.ns.session.waitlist) do check(w.name ~= "Dan-Two", "member reload does not land on the bench") end
-- outsider messages
sol.env.C_ChatInfo.SendAddonMessage("CleanPvPQueue", table.concat({ "KICK", id, "Bob-One" }, "\t"), "WHISPER", "Ann-One")
sol.env.C_ChatInfo.SendAddonMessage("CleanPvPQueue", table.concat({ "PL", id, "2" }, "\t"), "WHISPER", "Ann-One")
sol.env.C_ChatInfo.SendAddonMessage("CleanPvPQueue", table.concat({ "SS", id, "Sol-Sev", "x", "2", "0", "", "", "", "" }, "\t"), "WHISPER", "Cat-Two")
run(1)
check(ann.ns.GetPendingKick() == nil and select(2, slots(ann):gsub(":", "")) == 3 and cat.ns.session.host == "Ann-One", "outsider messages are ignored")
-- queue
for _, l in ipairs{ ann, cat, eve } do gossip(l, "15350") end
run(3)
print("     next: " .. ann.ns.NextStep()); print("     member: " .. bob.ns.NextStep())
check(ann.ns.QueueBlocker() == nil, "queue unblocked: " .. tostring(ann.ns.QueueBlocker()))
ann.ns.Open(); ann.ns.SelectTab(3); eve.ns.Open()
for i, name in ipairs(bob.channels) do if name == bob.ns.sessionChannel then table.remove(bob.channels, i) end end
ann.ns.StartSyncedQueue()
run(0.5)
check(bob.ns.attempt, "a member without the session channel still gets the countdown")
for _ = 1, 1200 do run(0.01); for _, c in ipairs{ ann, bob, cat, eve } do for _, f in ipairs(c.env.frames) do if f._s.OnUpdate and f._shown then f._s.OnUpdate(f, 0.01) end end end end
check(ann.selected and cat.selected and eve.selected, "all leaders selected the queue option")
if ann.selected and cat.selected and eve.selected then
  check(math.max(ann.selected, cat.selected, eve.selected) - math.min(ann.selected, cat.selected, eve.selected) < 0.05, "within 50 ms: " .. ann.selected .. " " .. cat.selected .. " " .. eve.selected) end
-- member leaves
dan.ns.Open(); dan.ns.SelectTab(3)
local leave; for _, f in ipairs(dan.env.frames) do if f._text == "Leave Session" then leave = f end end
leave:Click(); run(40)
check(dan.ns.session == nil, "a member who leaves is not pulled back")
-- unanswered join
sol.ns.LeaveSession(true); run(2)
check(#ann.ns.session.waitlist == 0, "leaving clears the list entry")
sol.ns.JoinSessionById("CPQ-none-such-here", false); run(12)
check(sol.ns.session == nil and sol.env.UIErrorsFrame._err:find("No host answered"), "unanswered join ends")
sol.ns.JoinSessionById("CPQ-none-such-here"); run(6)
check(sol.ns.session and sol.ns.session.host == "Sol-Sev", "unanswered typed ID starts the session")
-- host leaves
ann.ns.LeaveSession(); run(4)
check(cat.ns.session.host == eve.ns.session.host and cat.ns.session.host ~= "Ann-One", "host handover: " .. tostring(cat.ns.session.host))
check(bob.ns.session == nil, "host's member leaves too")
-- gate
local out = newClient("Out-Sider","MAGE", nil, false); run(10)
check(out.ns.member == false and out.asked, "non-member is gated and the listing is requested")
out.ns.Open()
local function shown(c, t) for _, f in ipairs(c.env.frames) do if f._text == t and f:IsVisible() then return f end end end
check(shown(out, "Ask to Join") and not shown(out, "Apply") and not shown(out, "Sessions"), "no listing: Ask to Join only")
out.listing = { clubFinderGUID = "g", recruitmentFlags = 1 }; out.fire("CLUB_FINDER_RECRUITMENT_POST_RETURNED")
check(shown(out, "Apply") and not shown(out, "Ask to Join"), "listing: Apply")
out.status = 1; out.fire("CLUB_FINDER_APPLICATIONS_UPDATED")
check(not shown(out, "Apply"), "pending application hides Apply")
out.member = true; out.fire("CLUB_ADDED"); run(2)
check(out.ns.member and shown(out, "Sessions"), "joining unlocks without reload")
-- tips
local function tip(c) for _, f in ipairs(c.env.frames) do if f.info and f:IsVisible() then return f end end end
local function walk(c) local n = 0; while tip(c) and n < 20 do local f = tip(c); print("     tip " .. (f.info.buttonStyle == 5 and "next " or "gotit") .. " " .. f.info.text); assert(f.target:IsVisible()); local cb = f.info.onAcknowledgeCallback; f.info = nil; cb(); f:Hide(); run(0.1); n = n + 1 end return n end
check(walk(out) >= 3, "tips on Sessions"); out.ns.SelectTab(2); check(walk(out) >= 2, "tips on LFG")
out.ns.CreateSession({ maxParties = 2 }); run(2); check(walk(out) >= 4, "tips on Active Session"); out.ns.SelectTab(1)
check(tip(out) == nil, "seen tips stay hidden"); out.ns.ReplayTips(); check(tip(out), "Show Tips replays")
-- removal
out.ns.HandleTestCommand("3"); check(out.ns.testMode, "test mode starts"); run(3)
for _, a in ipairs{ "suggest", "kick", "ready", "solo", "3" } do out.ns.HandleTestCommand(a); run(2) end
gossip(out, "15350"); run(3); print("     test: " .. out.ns.NextStep()); out.ns.StartSyncedQueue(); run(20)
out.member = false; out.fire("CLUB_REMOVED"); run(1)
check(out.ns.member == false and not out.ns.testMode and out.ns.session == nil, "removal revokes access during test mode")
os.exit(FAILED and 1 or 0)
