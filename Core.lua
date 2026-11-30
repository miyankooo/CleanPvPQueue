local addonName, ns = ...

-- Premade battlegrounds for the Clean PvP community. Every member with the addon joins one hidden temporary chat
-- channel, CPQ, and sends addon messages on it, so only members who run the addon see them, and nothing shows in
-- chat. Checked on 1.60.1 (71139):
-- * JoinTemporaryChannel, GetChannelName and LeaveChannelByName are in Resources/GlobalAPI.lua. A channel no chat
--   frame lists prints no notices (Blizzard_ChatFrameBase/Mainline/ChatFrameOverrides.lua:347-367).
-- * C_ChatInfo.SendAddonMessage takes "CHANNEL" with the channel's number as target (SendAddonMessageResult has
--   InvalidChannel and ChannelThrottle, ChatConstantsDocumentation.lua:161-162).
-- * C_Club reads return nothing until the clubs load (RequiresClubsInitialized), and GetSubscribedClubs and
--   CHAT_MSG_CHANNEL_NOTICE's text turn secret in a chat lockdown (SecretInChatMessagingLockdown).
-- * Access: only members of the one community, by its club ID, get the addon's groups. Anyone else gets Ask to Join,
--   which sends Y (class and level) on the channel. Members who hold the community's canGetTicket privilege see the
--   request and whisper Blizzard's invite link, as the community's own Link to Chat builds it
--   (Blizzard_Communities/CommunitiesTicketManagerDialog.lua:514-523). Joining the community starts the addon.
--
-- Listing messages are tab-separated: N (a new group), U (a group repeated or changed), D (a group delisted) and Q (a
-- member asking for every group, answered with U). N and U carry the leader's class, battleground, size, players in
-- the group, needs, note and the addon's version. Premade.lua handles the rest. Forever names are a first name and a surname, unique per
-- region: UnitName returns both, and Blizzard joins them with a hyphen where no unit is at hand
-- (UnitPopupSharedUtil.GetFullPlayerName, Blizzard_UnitPopup/Mainline/UnitPopupUtils.lua:124-131). The addon keys
-- every player by that "First-Surname" form and shows "First Surname" as the game does.

local PREFIX = "CleanPvPQueue"
local CHANNEL = "CPQ" -- one channel for every listing and every team
local REFRESH, EXPIRY = 120, 300 -- seconds: a leader repeats a group this often, others drop one not heard for EXPIRY
local REQUEST_LIFE, ASK_AGAIN = 900, 60 -- seconds an officer keeps a join request, and until a player may ask again
local SOUND = SOUNDKIT.UI_GROUP_FINDER_RECEIVE_APPLICATION -- the Group Finder's new applicant ping, SoundKit 47615

-- The community the addon serves. Its club ID is the server's identity for it, the same for every member, so another
-- community named Clean PvP never counts. Read from the addon's channel name, CPQ217005992, on 2026-11-29.
ns.COMMUNITY = "Clean PvP"
ns.CLUB_ID = "217005992"
ns.DISCORD = "discord.gg/4y4HVYP2dB"

ns.title = C_AddOns.GetAddOnMetadata(addonName, "Title")
local VERSION = C_AddOns.GetAddOnMetadata(addonName, "Version")
-- interface/icons/ui_alliance_7legionmedal.blp: the toc's IconTexture, the minimap button and the window portrait.
ns.ICON = 2565243
ns.listings = {} -- leader -> { name, class, bg, size, count, needs, note, timer, isSelf }
ns.form = { size = 10, needs = {} } -- what the player lists: bg, size, needs (token -> true), note
ns.SIZES = { 5, 10, 15 }

-- What a group can ask for: the three roles, then the classes in Blizzard's own order (FrameXMLBase/Camelot/Constants.lua).
ns.ROLES = { "TANK", "HEALER", "DAMAGER" }
ns.NEEDS = { "TANK", "HEALER", "DAMAGER", unpack(CLASS_SORT_ORDER) }
local needNames = { TANK = TANK, HEALER = HEALER, DAMAGER = DAMAGER }
local classNames = LocalizedClassList()

function ns.ClassColored(class, text)
  local color = class and classNames[class] and C_ClassColor.GetClassColor(class)
  return color and color:WrapTextInColorCode(text) or text
end

for _, class in ipairs(CLASS_SORT_ORDER) do
  needNames[class] = ns.ClassColored(class, classNames[class] or class)
end

function ns.CanAccess(value)
  if type(value) == "nil" then return true end
  local ok, accessible = pcall(canaccessvalue, value)
  return ok and accessible == true
end

function ns.Print(message)
  print(NORMAL_FONT_COLOR:WrapTextInColorCode("[" .. ns.title .. "]") .. ": " .. message)
end

function ns.NeedName(token)
  return needNames[token]
end

-- "Healer, Warrior, Mage" from "HEALER,WARRIOR,MAGE". Tokens this client doesn't know are left out.
function ns.NeedText(needs)
  local names = {}
  for token in needs:gmatch("[^,]+") do names[#names + 1] = needNames[token] end
  return table.concat(names, ", ")
end

function ns.FullName(name, surname)
  return surname and surname ~= "" and (name .. "-" .. surname) or name
end

-- "First-Surname" from any form a name arrives in: "First Surname", "First-Surname" or the first name alone.
function ns.Canonical(name)
  local first, surname = name:match("^([^%s%-]+)[%s%-]+([^%s%-]+)")
  return first and ns.FullName(first, surname) or name
end

function ns.Display(name)
  return (name:gsub("%-", " ", 1))
end

function ns.LeaderName(listing)
  return ns.ClassColored(listing.class, ns.Display(listing.name))
end

-- The player's Check PvP page: region, surname, then first name, both spelled as in game, since the site matches
-- them case-sensitively. Every byte but an ASCII letter or digit is percent-encoded. Checked in Chrome on 2026-11-28
-- with characters in all four regions, Hangul and Hanzi names among them. Forever names are unique per region, so the
-- page needs no realm or ruleset. Nil for a name without a surname or a region without Forever.
local CHECK_PVP_REGIONS = { US = "us", EU = "eu", KR = "kr", TW = "tw" }

local function Encode(part)
  return (part:gsub("[^%w]", function(char) return ("%%%02X"):format(char:byte()) end))
end

function ns.CheckPvPLink(name)
  local first, surname = name:match("^([^%-]+)%-(.+)$")
  local region = CHECK_PVP_REGIONS[GetCurrentRegionName()]
  if not (first and region) then return nil end
  return ("https://forever.check-pvp.fr/%s/%s/%s"):format(region, Encode(surname), Encode(first))
end

function ns.GroupSize()
  return ns.group.Size()
end

-- Text from another player shows as typed: escape codes such as links and textures stay plain.
local function Plain(text)
  return ((text or ""):gsub("|", "||"))
end

-- The redraw for the window, which Window.lua sets. Nothing is drawn while it is hidden.
function ns.Refresh()
  if ns.window and ns.window:IsShown() then ns.UpdateWindow() end
end

-- What a player outside the community reads at login.
function ns.JoinText()
  return ("You are not in the %s community yet. Type /cpq and press Ask to Join, or find us on Discord: %s.")
    :format(ns.COMMUNITY, ns.DISCORD)
end

-- Channel ---------------------------------------------------------------------------------------------------------

local function ChannelIndex()
  return ns.channel and (GetChannelName(ns.channel)) or 0
end

function ns.IsReady()
  return ChannelIndex() > 0 and not C_ChatInfo.InChatMessagingLockdown()
end

local function Message(...)
  return table.concat({ ... }, "\t")
end

-- Test mode sends nothing: its group exists on this client only.
function ns.Send(...)
  if ns.IsReady() and not ns.test then C_ChatInfo.SendAddonMessage(PREFIX, Message(...), "CHANNEL", tostring(ChannelIndex())) end
end

function ns.Whisper(target, ...)
  if not C_ChatInfo.InChatMessagingLockdown() and not ns.test then C_ChatInfo.SendAddonMessage(PREFIX, Message(...), "WHISPER", target) end
end

-- Listings --------------------------------------------------------------------------------------------------------

local function Drop(sender)
  local listing = ns.listings[sender]
  if not listing then return end
  if listing.timer then listing.timer:Cancel() end
  ns.listings[sender] = nil
  ns.OnDelisted(sender)
  ns.Refresh()
end

local function Store(sender, class, bg, size, count, needs, note)
  local listing = ns.listings[sender] or { name = sender }
  if listing.timer then listing.timer:Cancel() end
  listing.class, listing.bg, listing.size, listing.count, listing.needs, listing.note = class, bg, size, count, needs, note
  listing.timer = C_Timer.NewTimer(EXPIRY, function() Drop(sender) end)
  ns.listings[sender] = listing
  ns.Refresh()
  return listing
end

local function Notify(listing)
  local link = GetPlayerLink(listing.name, "[" .. ns.LeaderName(listing) .. "]")
  local line = ("%s is forming a %d player %s group."):format(link, listing.size, listing.bg)
  local needs = ns.NeedText(listing.needs)
  if needs ~= "" then line = line .. " Needs " .. needs .. "." end
  ns.Print(line)
  PlaySound(SOUND)
end

-- Says once per newer version that a member runs one, since the queue needs every leader on the same messages.
local newest = VERSION
local function CheckVersion(version)
  local mine, theirs = { strsplit(".", newest) }, { strsplit(".", version or "") }
  for i = 1, 3 do
    local have, seen = tonumber(mine[i]) or 0, tonumber(theirs[i]) or 0
    if seen ~= have then
      if seen > have then
        newest = version
        ns.Print(("Version %s is out. Update so your queue stays in sync with the group."):format(version))
      end
      return
    end
  end
end

local function OnMessage(prefix, text, _, sender)
  if C_ChatInfo.InChatMessagingLockdown() or prefix ~= PREFIX then return end
  sender = ns.Canonical(sender)
  if sender == ns.me then return end
  local kind, a, b, c, d, e, f, g = strsplit("\t", text)
  if kind == "Q" then
    if ns.mine then ns.Send("U", ns.mine) end
  elseif kind == "Y" then
    ns.OnJoinRequest(sender, a, b)
  elseif kind == "D" then
    Drop(sender)
  elseif (kind == "N" or kind == "U") and b and b ~= "" then
    local listing = Store(sender, a, Plain(b), tonumber(c) or 10, tonumber(d) or 1, e or "", Plain(f))
    if kind == "N" then Notify(listing) end
    CheckVersion(g)
  else
    ns.OnPremadeMessage(kind, sender, a, b, c, d, e, f)
  end
end

-- Lists the player's group, or sends the change when it is listed already. A ticker repeats it while listed, so
-- members who miss it, or whose copy runs out, get it again.
function ns.List()
  local form, needs = ns.form, {}
  for _, token in ipairs(ns.NEEDS) do
    if form.needs[token] then needs[#needs + 1] = token end
  end
  needs = table.concat(needs, ",")
  local note = (form.note or ""):gsub("\t", " ")
  local count = ns.GroupSize()
  local isNew = not ns.mine
  ns.mine = Message(ns.class, form.bg, form.size, count, needs, note, VERSION)
  ns.Send(isNew and "N" or "U", ns.mine)
  ns.listings[ns.me] = { name = ns.me, class = ns.class, bg = form.bg, size = form.size, count = count, needs = needs,
    note = Plain(note), isSelf = true }
  ns.ticker = ns.ticker or C_Timer.NewTicker(REFRESH, function() ns.Send("U", ns.mine) end)
  ns.Refresh()
end

-- Sends the listing again when the group's size changed, so the community sees how full it is.
function ns.UpdateCount()
  local own = ns.listings[ns.me]
  if own and own.count ~= ns.GroupSize() then ns.List() end
end

function ns.Delist()
  if not ns.mine then return end
  ns.Send("D")
  ns.ticker:Cancel()
  ns.ticker, ns.mine, ns.listings[ns.me] = nil, nil, nil
  ns.Refresh()
end

-- Community -------------------------------------------------------------------------------------------------------

-- The community's club ID, false when the player isn't in it, or nil while the clubs can't be read: in a chat lockdown
-- or before they load.
local function FindCommunity()
  if C_ChatInfo.InChatMessagingLockdown() then return nil end
  local clubs = C_Club.GetSubscribedClubs()
  if not clubs then return nil end
  for _, club in ipairs(clubs) do
    if tostring(club.clubId) == ns.CLUB_ID then return club.clubId end
  end
  return false
end

-- Whether this member may hand out the community's invite link, as its owner, leaders and moderators can.
local function CanInvite()
  return ns.clubId ~= nil and C_Club.GetClubPrivileges(ns.clubId).canGetTicket
end

local function SendAsk()
  ns.Send("Y", ns.class, UnitLevel("player"))
end

-- Asks the community's officers for an invite on the addon's channel. It repeats at every login until the player is
-- in, since officers may be offline.
function ns.AskToJoin()
  ns.db.asked, ns.askedAt = true, GetTime()
  ns.channel = CHANNEL
  if ChannelIndex() > 0 then SendAsk() else JoinTemporaryChannel(CHANNEL) end
  C_Timer.After(ASK_AGAIN, ns.Refresh)
  ns.Refresh()
end

function ns.CanAskAgain()
  return GetTime() - (ns.askedAt or -ASK_AGAIN) >= ASK_AGAIN
end

-- Requests from players outside the community, for members who can invite: name -> { class, level, timer, invited }.
ns.requests = {}
function ns.OnJoinRequest(sender, class, level)
  if ns.member ~= true or not CanInvite() then return end
  local request = ns.requests[sender]
  if request then
    request.timer:Cancel()
  else
    request = {}
    ns.requests[sender] = request
    ns.Print(("%s asks to join the %s community. Type /cpq to send the invite."):format(
      GetPlayerLink(sender, "[" .. ns.ClassColored(class, ns.Display(sender)) .. "]"), ns.COMMUNITY))
    PlaySound(SOUND)
  end
  request.class, request.level = class, tonumber(level) or 0
  request.timer = C_Timer.NewTimer(REQUEST_LIFE, function()
    ns.requests[sender] = nil
    ns.Refresh()
  end)
  ns.Refresh()
end

-- The community's first invite link, as Blizzard's Link to Chat takes it, once the server sent its links.
local function Ticket()
  return ns.clubId and C_Club.GetTickets(ns.clubId)[1]
end

function ns.HasTicket()
  return Ticket() ~= nil
end

function ns.SendInvite(name)
  local ticket = Ticket()
  if not ticket then return end
  C_ChatInfo.SendChatMessage(("Your invite to %s: %s"):format(ns.COMMUNITY,
    GetClubTicketLink(ticket.ticketId, ns.COMMUNITY, Enum.ClubType.Character)), "WHISPER", nil, name)
  ns.requests[name].invited = true
  ns.Refresh()
end

-- Joins the community's channel, or warns once per session when the player isn't a member. Runs again when the clubs
-- load and when the player joins a community, so joining it from the invite starts the addon without a /reload.
local warned = false
local function StartCommunity()
  if ns.member then return end
  local clubId = FindCommunity()
  if clubId == nil then return end
  ns.member, ns.clubId = clubId ~= false, clubId or nil
  if ns.member then
    ns.db.asked = nil
    ns.channel = CHANNEL
    -- After a /reload the channel is still joined; otherwise the join notice sends the query.
    if ChannelIndex() > 0 then ns.Send("Q") else JoinTemporaryChannel(CHANNEL) end
    if CanInvite() then C_Club.RequestTickets(clubId) end
  else
    if not warned then ns.Print(ns.JoinText()) end
    warned = true
    if ns.db.asked and not ns.channel then ns.AskToJoin() end
  end
  ns.Refresh()
end

-- Events ----------------------------------------------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:SetScript("OnEvent", function(self, event, ...)
  if event == "CHAT_MSG_ADDON" then
    OnMessage(...)
  elseif event == "CHAT_MSG_CHANNEL_NOTICE" then
    if select(9, ...) == ns.channel then
      if ChannelIndex() > 0 then
        if ns.member then ns.Send("Q") elseif ns.db.asked then SendAsk() end
      end
      ns.Refresh()
    end
  elseif event == "INITIAL_CLUBS_LOADED" or event == "CLUB_ADDED" then
    StartCommunity()
  elseif event == "CLUB_TICKETS_RECEIVED" then
    ns.Refresh()
  elseif ... == addonName then
    self:UnregisterEvent("ADDON_LOADED")
    CleanPvPQueueDB = CleanPvPQueueDB or {}
    ns.db = CleanPvPQueueDB
    ns.db.position = ns.db.position or {}
    ns.db.minimap = ns.db.minimap or {}
    ns.db.battlemasters = ns.db.battlemasters or {} -- battlemaster NPC ID -> the battleground he queues for
    ns.db.collapsed = ns.db.collapsed or {} -- list header -> true while collapsed
    C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
  end
end)

EventUtil.ContinueOnPlayerLogin(function()
  ns.me = ns.FullName(UnitName("player"))
  ns.class = select(2, UnitClass("player"))
  events:RegisterEvent("CHAT_MSG_ADDON")
  events:RegisterEvent("CHAT_MSG_CHANNEL_NOTICE")
  events:RegisterEvent("INITIAL_CLUBS_LOADED")
  events:RegisterEvent("CLUB_ADDED")
  events:RegisterEvent("CLUB_TICKETS_RECEIVED")
  ns.SetupLauncher()
  StartCommunity()
end)

-- Commands and the addon menu -------------------------------------------------------------------------------------

SLASH_CLEANPVPQUEUE1, SLASH_CLEANPVPQUEUE2 = "/cleanpvp", "/cpq"
SlashCmdList.CLEANPVPQUEUE = function(message)
  local command, rest = strtrim(message or ""):match("^(%S*)%s*(.-)$")
  command = command:lower()
  if command == "" then
    ns.Toggle()
  elseif command == "help" or command == "?" then
    ns.Print("/cpq opens the window. /cpq all <message> messages every party. /cpq test tries every step alone, /cpq test sync a party sync. "
      .. "/cpq minimap shows or hides the minimap button.")
  elseif command == "minimap" then
    ns.ToggleMinimap()
  elseif command == "test" then
    if not ns.test then
      ns.StartTest(rest:lower())
    elseif ns.premade then
      ns.Leave()
    else
      ns.StopTest()
    end
  elseif command == "all" then
    if ns.premade and ns.premade.plan then ns.Say(rest) else ns.Print("Your group has no parties to message yet.") end
  else
    ns.Print("Unknown command. Type /cpq help for the list.")
  end
end

-- One launcher for the minimap button and the Addon Compartment: LibDBIcon draws the button and adds the
-- compartment entry through AddonCompartmentFrame, so both share the click and the tooltip, and the toc has no
-- AddonCompartmentFunc keys. Its position lives in the account-wide table, so every character shares it.
local LDBIcon

local function FillTooltip(tooltip)
  local count = 0
  for _ in pairs(ns.listings) do count = count + 1 end
  GameTooltip_SetTitle(tooltip, ns.title)
  GameTooltip_AddColoredDoubleLine(tooltip, "Groups forming", count, HIGHLIGHT_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
  if ns.premade then
    GameTooltip_AddColoredDoubleLine(tooltip, "Your group", (ns.Guide()), HIGHLIGHT_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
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

-- /cpq minimap flips only the minimap button; the addon menu entry stays as the way back. Hiding says how to undo
-- it, showing needs no line, since the button itself appears.
function ns.ToggleMinimap()
  local show = ns.db.minimap.hide
  ns.db.minimap.hide = not show
  if show then
    LDBIcon:Show(ns.title)
  else
    LDBIcon:Hide(ns.title)
    ns.Print("Minimap button hidden. Type /cpq minimap to show it again.")
  end
end
