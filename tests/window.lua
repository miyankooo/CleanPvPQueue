-- Full parties over the 255-byte limit and the window's buttons. Run: luajit tests/window.lua
dofile("tests/sim.lua")

local names = { "Bramblethorn-Ironhillson", "Vaelindra-Sunstriderly", "Catherinia-Moonwhisper", "Drakkonius-Stormbringer", "Elowenniel-Silverleafs" }
setParty(unpack(names)); setParty("Cat-Two", "Dan-Two")
local a, max = {}, {}
for i, n in ipairs(names) do a[i] = newClient(n, "WARRIOR") end
local cat = newClient("Cat-Two", "WARRIOR")
for _, c in ipairs{ a[1], cat } do local s = c.env.C_ChatInfo.SendAddonMessage; c.env.C_ChatInfo.SendAddonMessage = function(p, m, k, t) local kind = m:match("^[%u#]+"); max[kind] = math.max(max[kind] or 0, #m); return s(p, m, k, t) end end
run(12)
a[1].ns.CreateSession({ maxParties = 3, private = false, lfm = true, note = ("n"):rep(40) }); run(5)
cat.ns.JoinSessionById(a[1].ns.session.id); run(5)
for i = 1, 12 do a[1].ns.OnAddonMessage("WHISPER", "Waiter" .. ("x"):rep(i) .. "-Longsurname", "JR", a[1].ns.session.id, "0", "WARRIOR", "60", "Protection", "TANK", "60", "10", "a note of 24 characters", "", "apply") end
run(3)
for _, r in ipairs{ "TANK", "HEALER", "DAMAGER", "FC" } do for _, cl in ipairs{ "WARRIOR", "DRUID" } do a[1].ns.ChangeSessionNeed(r, cl, 2) end end
cat.ns.RequestSessionDetails(a[1].ns.session.id); run(5)
for k, v in pairs(max) do print(k, v, v > 255 and "TOO LONG" or "") end
-- hover every visible control on every tab
local n = 0
for _, c in ipairs{ a[1], a[2], cat } do c.ns.Open(); for tab = 1, 3 do c.ns.SelectTab(tab); for i = 1, #c.env.frames do local f = c.env.frames[i]; if f:IsVisible() and f._s.OnEnter then f._s.OnEnter(f); if f._s.OnLeave then f._s.OnLeave(f) end; n = n + 1 end end end end
print("hovered", n)
local S = cat.ns.session
check(#S.parties[1].members == 5 and S.parties[1].members[5].name == names[2], "partner sees the full party of 5")
check(#S.waitlist == 12, "partner sees all 12 bench entries: " .. #S.waitlist)
check(#cat.ns.directory[S.id].parties[1].members == 5, "browser preview shows all 5")
-- UTF-8 split round trip
a[1].ns.WhisperUrgent("Cat-Two", "WL", S.id, ("é"):rep(400)); run(2)
check(cat.ns.session.waitlist[1].name == ("é"):rep(400), "UTF-8 survives the split")
local function btn(c, t) for i = #c.env.frames, 1, -1 do local f = c.env.frames[i]; if f._text == t and f._s.OnClick and f:IsVisible() then return f end end end
local sol = newClient("Sol-Sev", "PRIEST"); run(12); sol.ns.Open(); run(2)
check(btn(sol, "Apply") and btn(sol, "Lead a Party"), "solo sees Apply and Lead a Party")
btn(sol, "Apply"):Click(); run(3); check(sol.ns.session and not sol.ns.session.pendingJoin, "Apply joins the list")
btn(sol, "Join Chat"); btn(sol, "Leave Session"):Click(); run(3)
check(sol.ns.session == nil, "Leave works")
btn(sol, "Lead a Party"):Click(); run(3); check(slots(a[1]) == "Bramblethorn:5 Cat:2 Sol:1", "Lead a Party takes the slot: " .. slots(a[1]))
btn(sol, "Find Players"):Click(); check(btn(sol, "Open Session"), "Find Players opens LFG"); btn(sol, "Open Session"):Click(); btn(sol, "Copy ID"):Click()
btn(sol, "Leave Session"):Click(); run(3); check(slots(a[1]) == "Bramblethorn:5 Cat:2 -", "leaving frees the slot")
btn(sol, "New Session"):Click(); btn(sol, "Create"):Click(); run(3); check(sol.ns.IsSessionHost(), "New Session creates")
setParty("Leo-Eig", "Moe-Nin"); local leo, moe = newClient("Leo-Eig", "MAGE"), newClient("Moe-Nin", "MAGE"); run(12); leo.ns.Open(); moe.ns.Open()
check(btn(leo, "Join with Party"):IsEnabled() and not btn(leo, "Lead a Party"), "leader sees Join with Party")
check(not btn(moe, "Join with Party"):IsEnabled(), "member's join is disabled")
btn(leo, "Join with Party"):Click(); run(4); check(moe.ns.session and moe.ns.session.id == leo.ns.session.id, "both joined")
os.exit(FAILED and 1 or 0)
