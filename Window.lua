local _, ns = ...

-- One window with four views. Browse: the community's groups, each with Join, the form to list your own in the button
-- bar, and Party Sync for leaders who bring their own parties. Premade: the current step in the attic, its parties and
-- players in the inset under list headers, and one main button that always does the next thing. Invite: another
-- leader's party sync invite to accept or decline. Join: a player outside the community gets Ask to Join and the
-- Discord.

local GAP, PADDING, ROW, GUTTER = 8, 16, 24, 24
local BAR_BORDER = 4
local BAR_H = BAR_BORDER + GAP + ROW + GAP
-- The content's padded edges: PANEL_INSET_LEFT_OFFSET 4 plus PADDING, PANEL_INSET_RIGHT_OFFSET -6 less PADDING.
local LEFT, RIGHT = 20, -22
-- The attic's middle, between the 24 px title bar (PANEL_INSET_TOP_OFFSET) and the inset's top at 60
-- (PANEL_INSET_ATTIC_OFFSET, Mainline/SharedUIPanelTemplates.lua:8-9). Its two help lines sit a gap either side.
local ATTIC_H, ATTIC_MIDDLE, TITLE_LEFT = 60, -42, 58
local CONTENT_W = 768
local ITEM_H = 40 -- a listed group: its first line 6 from the top, its detail line 4 under it, 6 from the bottom
-- Three whole parties without scrolling: 4 from the top, 3 headers of 26 and 15 rows of 24, 3 apart, onto the grid.
local LIST_H = 496
local WIDTH = CONTENT_W + 42 -- the inset's sides 4 and 6, and its padding
local HEIGHT = ATTIC_H + PADDING + LIST_H + PADDING + BAR_H
local DROPDOWN_W, SIZE_W, BUTTON_W, ROW_BUTTON_W, BOX_W = 160, 96, 128, 96, 160
local BAR_MIDDLE = BAR_BORDER + GAP + ROW / 2 -- the button bar's centre line
local NOTE_MAX = 40
-- A message's bytes: it travels after "A", the host's name and two tabs in a 255 byte addon message, and is posted after
-- the sender's name in a 255 byte chat line.
local SAY_MAX = 200
local BACKGROUND_CORNERS = { "BGCornerTopLeft", "BGCornerTopRight", "BGCornerBottomLeft", "BGCornerBottomRight" }

local IS_MAC = IsMacClient()
local isCopyModifierDown = IS_MAC and IsMetaKeyDown or IsControlKeyDown
local COPY_KEY = IS_MAC and CMD_KEY_TEXT or CTRL_KEY_TEXT
local DIALOG_W, DIALOG_SIDE, DIALOG_TOP = 480, 24, 40
local CLOSE_DELAY = 0.2 -- long enough for the client to finish the copy before the box goes away

local window, scroll, empty, heading, body, join, copy
local bar = {} -- bg, size, needs, note, leave, say, extra, main
local rows = {} -- this layout's rows: { kind = "header", "entry", "item", "add" or "note", ... }
local action, extra -- what the main button and the one left of it do now

-- Components ------------------------------------------------------------------------------------------------------

local function CreateText(parent, fontObject, layer)
  local text = parent:CreateFontString(nil, layer or "ARTWORK")
  text:SetFontObject(fontObject or GameFontHighlight)
  text:SetJustifyH("LEFT")
  return text
end

-- A tooltip on a frame whose template may set OnEnter and OnLeave: hooked, so the template keeps its own.
local function HookTooltip(frame, fill, anchor)
  frame:HookScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, anchor or "ANCHOR_RIGHT")
    fill(GameTooltip, self)
    GameTooltip:Show()
  end)
  frame:HookScript("OnLeave", GameTooltip_Hide)
end

local function RestorePosition(frame, position)
  frame:ClearAllPoints()
  if position and position.point then
    frame:SetPoint(position.point, UIParent, position.relPoint or position.point, position.x or 0, position.y or 0)
  else
    frame:SetPoint("CENTER")
  end
end

-- Toplevel, clamped, dragged with the left button, closed by Escape through UISpecialFrames, never UIPanelWindows.
local function MakeMovable(frame, name, strata, position)
  frame:SetFrameStrata(strata)
  frame:SetToplevel(true)
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint(1)
    position.point, position.relPoint, position.x, position.y = point, relPoint, x, y
  end)
  RestorePosition(frame, position)
  frame:Hide()
  tinsert(UISpecialFrames, name)
end

-- A tool window on ButtonFrameTemplate with the wardrobe's brown panel over the inset. The close button hides it
-- through onCloseCallback, so it also works in combat, where HideUIPanel refuses insecure callers.
local function CreateWindow(name, title, icon, width, height, position)
  local frame = CreateFrame("Frame", name, UIParent, "ButtonFrameTemplate")
  frame:SetSize(width, height)
  FrameTemplate_SetButtonBarHeight(frame, BAR_H)
  frame.Inset.Bg:Hide()
  frame.Inset.NineSlice:Hide()
  local background = CreateFrame("Frame", nil, frame, "CollectionsBackgroundTemplate")
  background:ClearAllPoints()
  background:SetAllPoints(frame.Inset)
  for _, corner in ipairs(BACKGROUND_CORNERS) do background[corner]:Hide() end
  frame:SetTitle(title)
  frame:SetPortraitToAsset(icon)
  frame.onCloseCallback = function()
    frame:Hide()
    return false
  end
  MakeMovable(frame, name, "HIGH", position)
  return frame
end

local function CreateButton(parent, label, width)
  local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  button:SetText(label)
  button:SetSize(width, ROW)
  return button
end

-- Blizzard's menu dropdown. Its frame sits on the column edge, its art hanging 8 past each side.
local function CreateDropdown(parent, width)
  local dropdown = CreateFrame("DropdownButton", nil, parent, "WowStyle1DropdownTemplate")
  dropdown:SetWidth(width)
  return dropdown
end

-- InputBoxTemplate draws its left cap 5 outside the box (InputBoxTemplates.xml:49), so the caller indents it by 5.
local function CreateEditBox(parent, width)
  local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
  box:SetSize(width, 20)
  box:SetAutoFocus(false)
  box:SetFontObject(GameFontHighlight)
  return box
end

-- InputBoxInstructionsTemplate: the same box with Blizzard's grey hint, moved to the muted font.
local function CreateHintBox(parent, hint)
  local box = CreateFrame("EditBox", nil, parent, "InputBoxInstructionsTemplate")
  box:SetHeight(20)
  box:SetAutoFocus(false)
  box:SetFontObject(GameFontHighlight)
  local r, g, b = box.Instructions:GetTextColor()
  box.Instructions:SetFontObject(GameFontDisable)
  box.Instructions:SetTextColor(r, g, b)
  box.Instructions:ClearAllPoints()
  box.Instructions:SetAllPoints()
  box.Instructions:SetText(hint)
  return box
end

-- Rows ------------------------------------------------------------------------------------------------------------

-- The rounded line Blizzard's lists draw behind a hovered entry (StatisticsEntryTemplate's atlases), stretched to the
-- row: 6 wide at each end, the right one mirrored, the middle between, white at 0.10 alpha on hover.
local function CreateHoverLine(row)
  local line = CreateFrame("Frame", nil, row)
  line:SetAllPoints()
  line:SetAlpha(0)
  local left = line:CreateTexture(nil, "BACKGROUND")
  left:SetAtlas("charactercreate-customize-dropdown-linemouseover-side")
  left:SetWidth(6)
  left:SetPoint("TOPLEFT")
  left:SetPoint("BOTTOMLEFT")
  local right = line:CreateTexture(nil, "BACKGROUND")
  right:SetAtlas("charactercreate-customize-dropdown-linemouseover-side")
  right:SetTexCoord(1, 0, 0, 1)
  right:SetWidth(6)
  right:SetPoint("TOPRIGHT")
  right:SetPoint("BOTTOMRIGHT")
  local middle = line:CreateTexture(nil, "BACKGROUND")
  middle:SetAtlas("charactercreate-customize-dropdown-linemouseover-middle")
  middle:SetPoint("TOPLEFT", left, "TOPRIGHT")
  middle:SetPoint("BOTTOMRIGHT", right, "BOTTOMLEFT")
  return line
end

local ShowCheckPvP

-- The list lays out as Blizzard's Statistics list does (Blizzard_Statistics/Camelot/StatisticsFrame.xml): rows 3
-- apart, the first 4 below the top, headers 26 tall across the width on the dark list bar, and everything under a
-- header 20 in. These are that list's metrics, off the grid as design.md's Lists allows.
local SPACING, TOP, INDENT, HEADER_H, ENTRY_H, ICON = 3, 4, 20, 26, 24, 16
local pools, used = { header = {}, entry = {}, item = {}, add = {}, note = {} }, {}

local function ClassIcon(class)
  return class and ("classicon-" .. class:lower()) or nil
end

-- A row's button: its label, state and action come from the row's data on every layout.
local function CreateRowButton(row)
  local button = CreateButton(row, "", ROW_BUTTON_W)
  button:SetPoint("RIGHT")
  button:SetMotionScriptsWhileDisabled(true)
  button:SetScript("OnClick", function(self) self.spec.run(self.spec.data) end)
  HookTooltip(button, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, self.spec.label)
    GameTooltip_AddNormalLine(tooltip, self.spec.tip)
    if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, self.spec.reason) end
  end)
  return button
end

local function SetRowButton(button, spec)
  button.spec = spec
  button:SetShown(spec ~= nil)
  if spec then
    button:SetText(spec.label)
    button:SetEnabled(spec.enabled)
  end
end

-- A player's row is a button for their Check PvP link, with the rounded hover line.
local function MakePlayerRow(row)
  row.line = CreateHoverLine(row)
  row:SetScript("OnClick", function(self)
    if self.player then ShowCheckPvP(self.player) end
  end)
  row:SetScript("OnEnter", function(self)
    self.line:SetAlpha(0.10)
    if not self.player then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip_SetTitle(GameTooltip, ns.Display(self.player))
    if self.facts then GameTooltip_AddNormalLine(GameTooltip, self.facts) end
    GameTooltip_AddInstructionLine(GameTooltip, "Click to copy their Check PvP link.")
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", function(self)
    self.line:SetAlpha(0)
    GameTooltip_Hide()
  end)
end

local CREATE = {
  -- The Statistics header (StatisticsHeaderTemplate, StatisticsHeaderMixin): the dark list bar, lit in ADD at 0.3 on
  -- hover, its name in gold 10 in and pressed 1 down-right on mouse down, the plus or minus 8 from the right and 1 down,
  -- and a muted count or state before it. A click collapses or opens what is under it.
  header = function()
    local row = CreateFrame("Button", nil, scroll.content)
    row:SetHeight(HEADER_H)
    local background = row:CreateTexture(nil, "BACKGROUND")
    background:SetAtlas("common-button-list-collapseExpand")
    background:SetAllPoints()
    local highlight = row:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAtlas("common-button-list-collapseExpand")
    highlight:SetAllPoints()
    highlight:SetBlendMode("ADD")
    highlight:SetAlpha(0.3)
    row.state = row:CreateTexture(nil, "BORDER")
    row.state:SetPoint("RIGHT", -8, -1)
    row.name = CreateText(row, GameFontNormal)
    row.name:SetPoint("LEFT", 10, 0)
    row.right = CreateText(row, GameFontDisable)
    row.right:SetPoint("RIGHT", row.state, "LEFT", -GAP, 1)
    row.right:SetJustifyH("RIGHT")
    row:SetScript("OnMouseDown", function(self) self.name:AdjustPointsOffset(1, -1) end)
    row:SetScript("OnMouseUp", function(self) self.name:AdjustPointsOffset(-1, 1) end)
    row:SetScript("OnClick", function(self)
      ns.db.collapsed[self.key] = not ns.db.collapsed[self.key] or nil
      ns.UpdateWindow()
    end)
    return row
  end,
  -- A player: a 16 px class icon or ready check mark 2 in, the name 4 after it, a muted state in the column left of
  -- the row button, and the button.
  entry = function()
    local row = CreateFrame("Button", nil, scroll.content)
    row:SetHeight(ENTRY_H)
    MakePlayerRow(row)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ICON, ICON)
    row.icon:SetPoint("LEFT", 2, 0)
    row.button = CreateRowButton(row)
    row.right = CreateText(row, GameFontDisable)
    row.right:SetPoint("RIGHT", -(ROW_BUTTON_W + GAP), 0)
    row.right:SetJustifyH("RIGHT")
    row.name = CreateText(row)
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 4, 0)
    row.name:SetPoint("RIGHT", row.right, "LEFT", -GAP, 0)
    row.name:SetWordWrap(false)
    return row
  end,
  -- A listed group: the battleground in gold and its leader in white, a muted detail line 4 under them.
  item = function()
    local row = CreateFrame("Button", nil, scroll.content)
    row:SetHeight(ITEM_H)
    MakePlayerRow(row)
    row.button = CreateRowButton(row)
    local right = -(ROW_BUTTON_W + GAP)
    row.right = CreateText(row)
    row.right:SetPoint("TOPRIGHT", right, -6)
    row.title = CreateText(row, GameFontNormal)
    row.title:SetPoint("TOPLEFT", 2, -6)
    row.title:SetPoint("TOPRIGHT", row.right, "TOPLEFT", -GAP, 0)
    row.title:SetWordWrap(false)
    row.detail = CreateText(row, GameFontDisable)
    row.detail:SetPoint("TOPLEFT", 2, -22) -- 6, the 12 px first line and the tight 4
    row.detail:SetPoint("TOPRIGHT", right, -22)
    row.detail:SetWordWrap(false)
    return row
  end,
  -- The editable list's add row: a hint box, indented 5 for its cap, and Add in the button column.
  add = function()
    local row = CreateFrame("Frame", nil, scroll.content)
    row:SetHeight(ENTRY_H)
    local add = CreateButton(row, ADD, ROW_BUTTON_W)
    add:SetPoint("RIGHT")
    add:SetMotionScriptsWhileDisabled(true)
    add:Disable()
    local box = CreateHintBox(row, "Party leader's name")
    box:SetPoint("LEFT", 5, 0)
    box:SetPoint("RIGHT", add, "LEFT", -GAP, 0)
    box:HookScript("OnTextChanged", function(self) add:SetEnabled(strtrim(self:GetText()) ~= "") end)
    local function Submit()
      ns.AddLeader(box:GetText())
      box:SetText("")
      box:ClearFocus()
    end
    add:SetScript("OnClick", Submit)
    box:SetScript("OnEnterPressed", Submit)
    HookTooltip(add, function(tooltip, self)
      GameTooltip_SetTitle(tooltip, "Add Party Leader")
      GameTooltip_AddNormalLine(tooltip, "Invites them to queue their party together with yours. They accept in "
        .. "their window and need " .. ns.title .. ". Their party stays as it is.")
      if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, "Type a party leader's name first.") end
    end)
    return row
  end,
  note = function()
    local row = CreateFrame("Frame", nil, scroll.content)
    row:SetHeight(ENTRY_H)
    row.text = CreateText(row, GameFontDisable)
    row.text:SetPoint("LEFT", 2, 0)
    row.text:SetPoint("RIGHT")
    row.text:SetWordWrap(false)
    return row
  end,
}

local FILL = {
  header = function(row, data)
    row.key = data.key
    row.name:SetText(data.title)
    row.right:SetText(data.right or "")
    row.state:SetAtlas(ns.db.collapsed[data.key] and "common-button-list-plus" or "common-button-list-minus",
      TextureKitConstants.UseAtlasSize)
  end,
  entry = function(row, data)
    row.player, row.facts = data.player, data.facts
    row.icon:SetShown(data.icon ~= nil)
    if data.icon then row.icon:SetAtlas(data.icon) end
    row.name:SetText(data.text)
    row.right:SetText(data.right or "")
    SetRowButton(row.button, data.button)
  end,
  item = function(row, data)
    row.player = data.player
    row.title:SetText(data.title)
    row.right:SetText(data.right)
    row.detail:SetText(data.detail)
    SetRowButton(row.button, data.button)
  end,
  add = function() end,
  note = function(row, data) row.text:SetText(data.text) end,
}

local HEIGHTS = { header = HEADER_H, entry = ENTRY_H, item = ITEM_H, add = ENTRY_H, note = ENTRY_H }

-- A header's key keeps its collapsed state when its title changes, as a party's does with its leader.
local function Header(title, right, key)
  rows[#rows + 1] = { kind = "header", title = title, right = right, key = key or title }
end

local function Note(text)
  rows[#rows + 1] = { kind = "note", text = text }
end

-- A player's entry: class coloured with their class icon, or grey when they are missing. A leader gets the Group
-- Finder's crown after the name, as its member list shows one (Blizzard_GroupFinder/Mainline/LFGList.lua:4502-4508).
local LEADER = " " .. CreateAtlasMarkup("groupfinder-icon-leader", 14, 9, 0, 0)
local function Entry(player, class, right, button, icon, facts, missing, leads)
  local text = ns.Display(player)
  text = missing and GRAY_FONT_COLOR:WrapTextInColorCode(text) or ns.ClassColored(class, text)
  rows[#rows + 1] = { kind = "entry", player = player, right = right, button = button, facts = facts,
    icon = icon or not missing and ClassIcon(class) or nil, text = leads and text .. LEADER or text }
end

-- The test's made-up players, each with the button that brings them in.
local function TestRows()
  local players = ns.TestPlayers and ns.TestPlayers()
  if not players then return end
  Header("Test Players", #players)
  for _, player in ipairs(players) do
    Entry(player.name, player.class, player.note, player.button, nil, nil, nil, player.leads)
  end
end

local function ShowRows()
  for kind in pairs(pools) do used[kind] = 0 end
  local y, collapsed = -TOP, false
  for _, data in ipairs(rows) do
    local kind = data.kind
    if kind == "header" then collapsed = ns.db.collapsed[data.key] end
    if kind == "header" or not collapsed then
      used[kind] = used[kind] + 1
      local row = pools[kind][used[kind]]
      if not row then
        row = CREATE[kind]()
        pools[kind][used[kind]] = row
      end
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", kind == "header" and 0 or INDENT, y)
      row:SetPoint("TOPRIGHT", 0, y)
      FILL[kind](row, data)
      row:Show()
      y = y - HEIGHTS[kind] - SPACING
    end
  end
  for kind, pool in pairs(pools) do
    for i = used[kind] + 1, #pool do pool[i]:Hide() end
  end
  scroll.content:SetHeight(math.max(1, -y))
end

local function Detail(listing)
  local text = ("%d of %d players."):format(listing.count, listing.size)
  local needs = ns.NeedText(listing.needs)
  if needs ~= "" then text = text .. " Needs " .. needs .. "." end
  return listing.note == "" and text or (text .. " " .. listing.note)
end

local function ByName(a, b)
  return a.name < b.name
end

-- Join requests, for members who can invite: sorted by name, above the groups.
local function RequestRows()
  local names = {}
  for name in pairs(ns.requests) do names[#names + 1] = name end
  if #names == 0 then return end
  table.sort(names)
  Header("Join Requests", #names)
  for _, name in ipairs(names) do
    local request = ns.requests[name]
    Entry(name, request.class, ("%s %d"):format(LEVEL, request.level), {
      label = request.invited and "Invited" or "Invite", run = ns.SendInvite, data = name,
      enabled = not request.invited and ns.HasTicket(),
      reason = request.invited and "The invite was whispered."
        or "Create an invite link in the community's Invite Members window first.",
      tip = "Whispers them the community's invite link.",
    })
  end
end

local function BrowseRows()
  RequestRows()
  local listings = {}
  for _, listing in pairs(ns.listings) do listings[#listings + 1] = listing end
  table.sort(listings, ByName)
  Header("Groups Forming", #listings > 0 and #listings or nil)
  if #listings == 0 then
    Note(ns.channel and "No groups yet. List yours below to start one." or ("Connecting to the %s community."):format(ns.COMMUNITY))
  end
  for _, listing in ipairs(listings) do
    rows[#rows + 1] = { kind = "item", player = listing.name, title = listing.bg, right = ns.LeaderName(listing),
      detail = Detail(listing), button = {
        label = "Join", run = ns.Follow, data = listing, enabled = listing.count < listing.size,
        reason = "The group is full.", tip = "Asks the leader for an invite. This window then guides you.",
      } }
  end
  if not ns.channel then return end
  local members, _, leader = ns.Roster()
  if ns.group.InGroup() then
    Header(ns.group.InRaid() and "Your Raid" or "Your Party", #members)
    for _, member in ipairs(members) do
      Entry(member.name, member.class, member.name == leader and "Group leader" or nil, nil, nil,
        ns.PlayerFacts(member.name, member.level), nil, member.name == leader)
    end
  end
  Header("Party Sync")
  Note("Already lead a party? Add the other party leaders, and your parties queue together.")
  rows[#rows + 1] = { kind = "add" }
  TestRows()
end

local function PremadeRows(step)
  local premade = ns.premade
  if premade.plan then
    for k, party in ipairs(premade.plan) do
      Header(("Party %d: %s"):format(k, ns.Display(party[1])), ns.PartyStatus(k), "Party " .. k)
      for i = 1, #party do
        local name, class, mark, note, present = ns.PartyMember(k, i)
        Entry(name, class, note, nil, mark, ns.PlayerFacts(name), not present, i == 1)
      end
    end
    local invited = premade.session and premade.id == ns.me and ns.Invited() or {}
    if #invited > 0 or ns.CanAddLeader() then
      Header("Invite a Party")
      for _, name in ipairs(invited) do Entry(name, nil, "Invited, waiting") end
      if ns.CanAddLeader() then rows[#rows + 1] = { kind = "add" } end
    end
    return TestRows()
  end
  if step == "wait" then return end
  local applicants = premade.id == ns.me and step == "fill" and ns.Applicants() or {}
  if #applicants > 0 then
    Header("Asking to Join", #applicants)
    for _, name in ipairs(applicants) do
      Entry(name, premade.applicants[name], nil, {
        label = "Invite", run = ns.Invite, data = name, enabled = true, tip = "Invites this player into your group.",
      })
    end
  end
  local members, _, leader = ns.Roster()
  Header(step == "lead" and "Raid" or "Group", ("%d/%d"):format(#members, premade.size))
  for _, member in ipairs(members) do
    Entry(member.name, member.class, member.name == leader and "Group leader"
      or premade.leaders[member.name] and "Will lead a party" or nil, nil, nil, ns.PlayerFacts(member.name, member.level),
      nil, member.name == leader)
  end
end

-- Views -----------------------------------------------------------------------------------------------------------

local function ListAction()
  return {
    label = LIST_GROUP, run = ns.Host, enabled = ns.form.bg ~= nil and ns.IsReady(),
    reason = not ns.channel and "Connecting to the community." or not ns.IsReady() and "Chat is restricted here."
      or "Pick a battleground first.",
    tip = "Posts your group to the " .. ns.COMMUNITY .. " community. This window then guides you step by step.",
  }
end

-- The bar holds the listing form while browsing. The host keeps needs and note while the group fills, and every
-- player gets the message box once the parties queue.
local function LayoutBar(mode, editing, talking)
  bar.say:SetShown(talking)
  bar.say:SetEnabled(talking and ns.IsReady())
  bar.extra:SetShown(extra ~= nil)
  if extra then
    bar.extra:SetText(extra.label)
    bar.extra:SetEnabled(extra.enabled)
  end
  bar.say:SetPoint("RIGHT", extra and bar.extra or bar.main, "LEFT", -GAP, 0)
  bar.bg:SetShown(mode == "browse")
  bar.size:SetShown(mode == "browse")
  bar.leave:SetShown(mode == "premade" or mode == "invite")
  bar.needs:SetShown(mode == "browse" or editing)
  bar.note:SetShown(mode == "browse" or editing)
  bar.needs:ClearAllPoints()
  if mode == "browse" then
    bar.needs:SetPoint("LEFT", bar.size, "RIGHT", GAP, 0)
  else
    bar.needs:SetPoint("LEFT", bar.leave, "RIGHT", GAP, 0)
  end
end

function ns.UpdateWindow()
  wipe(rows)
  local premade, title, text, mode, editing, talking = ns.premade, nil, nil, "browse", false, false
  window:SetTitle(ns.test and (ns.title .. ": Test Mode") or ns.title)
  if ns.member == false and not ns.test then
    title, mode, extra = "Join the " .. ns.COMMUNITY .. " community", "join", nil
    text = ns.db.asked and "Request sent. An officer whispers you an invite when they're online."
      or "Press Ask to Join to get an invite."
    action = {
      label = "Ask to Join", run = ns.AskToJoin, enabled = ns.CanAskAgain(),
      reason = "Request sent. You can ask again in a minute.",
      tip = "Asks the community's officers for an invite. It repeats at every login until you are in.",
    }
  elseif ns.invite and not premade then
    title, text, mode, extra = "Party Sync Invite", ("%s invites your party to queue together."):format(ns.Display(ns.invite)),
      "invite", nil
    action = {
      label = ACCEPT, run = ns.AcceptSync, enabled = true,
      tip = "Joins their party sync. Your party stays as it is, and you queue together on the countdown.",
    }
    Header(ns.Display(ns.invite))
    Note("Accept to queue your party together with theirs. Only party leaders need the addon.")
  elseif premade then
    local step = ns.Step()
    title, text, action, extra = ns.Guide()
    mode, editing, talking = "premade", step == "fill" and premade.id == ns.me, step == "queue" and not premade.inBattle
    PremadeRows(step)
  else
    title, text, action, extra = "Premade battlegrounds", "Join a group, or pick a battleground and size and press List Group.",
      ListAction(), nil
    BrowseRows()
  end
  heading:SetText(title)
  body:SetText(text)
  ShowRows()
  join:SetShown(mode == "join")
  empty:SetShown(mode == "premade" and #rows == 0)
  empty:SetText("Waiting for the invite.")
  LayoutBar(mode, editing, talking)
  if mode == "invite" then
    bar.leave:SetText(DECLINE)
  elseif premade then
    bar.leave:SetText(ns.test and "End Test" or premade.session and premade.id == ns.me and "End Sync"
      or premade.id == ns.me and "Delist" or ns.Step() == "wait" and CANCEL or LEAVE)
  end
  bar.main:SetShown(action ~= nil)
  if action then
    bar.main:SetText(action.label)
    bar.main:SetEnabled(action.enabled)
  end
end

-- A listed group's change goes out at once; otherwise it waits for List Group.
local function FormChanged()
  if ns.mine then ns.List() else ns.UpdateWindow() end
end

local function IsNeeded(token)
  return ns.form.needs[token] == true
end

local function ToggleNeed(token)
  ns.form.needs[token] = not ns.form.needs[token] or nil
  FormChanged()
end

-- Check PvP -------------------------------------------------------------------------------------------------------

-- Blizzard's dialog chrome around one link to copy: the player's name as its subject line, the link fully selected,
-- and the copy key closing it. The link reverts any edit, so it always holds the whole address. CopyToClipboard is
-- restricted, so the copy is the player's own keypress.
local function BuildCopy()
  local dialog = CreateFrame("Frame", "CleanPvPQueueCopy", UIParent)
  CreateFrame("Frame", nil, dialog, "DialogBorderTemplate")
  local header = CreateFrame("Frame", nil, dialog, "DialogHeaderTemplate")
  header:Setup("Check PvP")
  -- UIPanelCloseButton 2 in from the corner (Blizzard_Channels/Mainline/CreateChannelPopup.xml:73-75), hiding the
  -- dialog itself, since HideUIPanel refuses insecure callers in combat.
  local close = CreateFrame("Button", nil, dialog, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -2, -2)
  close:SetScript("OnClick", function() dialog:Hide() end)
  dialog.name = CreateText(dialog, GameFontNormalLarge)
  dialog.name:SetPoint("TOPLEFT", DIALOG_SIDE, -DIALOG_TOP)
  dialog.name:SetPoint("TOPRIGHT", -DIALOG_SIDE, -DIALOG_TOP)
  local box = CreateEditBox(dialog, DIALOG_W - 2 * DIALOG_SIDE - 5)
  box:SetPoint("TOPLEFT", DIALOG_SIDE + 5, -(DIALOG_TOP + 16 + GAP)) -- 5 for the box's left cap, under the 16 px name
  box:SetScript("OnEscapePressed", function() dialog:Hide() end)
  box:SetScript("OnMouseUp", EditBox_HighlightText)
  box:SetScript("OnTextChanged", function(self, userInput)
    if userInput and self:GetText() ~= dialog.url then
      self:SetText(dialog.url)
      self:HighlightText()
    end
  end)
  box:SetScript("OnKeyDown", function(self, key)
    if key ~= "C" or not isCopyModifierDown() then return end
    self:HighlightText()
    C_Timer.After(CLOSE_DELAY, function()
      dialog:Hide()
      UIErrorsFrame:AddMessage("Check PvP link copied.", GREEN_FONT_COLOR:GetRGBA())
    end)
  end)
  dialog.box = box
  local hint = CreateText(dialog, GameFontDisable)
  hint:SetPoint("TOPLEFT", box, "BOTTOMLEFT", -5, -4)
  hint:SetText(("Press %s-C to copy and close."):format(COPY_KEY))
  -- 40 top, the name, a gap, the box, the tight 4, the hint and 24 bottom, rounded up to the grid.
  dialog:SetSize(DIALOG_W, math.ceil((DIALOG_TOP + 16 + GAP + 20 + 4 + 12 + DIALOG_SIDE) / 8) * 8)
  MakeMovable(dialog, "CleanPvPQueueCopy", "DIALOG", { point = "CENTER", y = 140 })
  return dialog
end

ShowCheckPvP = function(name)
  local url = ns.CheckPvPLink(name)
  if not url then return UIErrorsFrame:AddExternalErrorMessage("This player has no Check PvP page.") end
  copy = copy or BuildCopy()
  copy.url = url
  copy.name:SetText(ns.Display(name))
  copy.box:SetText(url)
  copy:Show()
  copy.box:SetFocus()
  copy.box:HighlightText()
end

-- Window ----------------------------------------------------------------------------------------------------------

-- The battlegrounds the client knows, in its own words, random ones left out as Blizzard's list does
-- (Blizzard_PVPUI/Mainline/Blizzard_PVPUI.lua:889-891). Blizzard's list also keeps only canEnter, which Forever leaves
-- false: it queues at battlemasters and has no PvP window (Blizzard_PVPUI ExcludeLoadGameType camelot). Should the
-- client report none, the three that Forever's battlemasters queue for, as Sakarnet Sync lists them, stand in
-- (BattlemasterList IDs 2, 3 and 1157, build 71139).
local CLASSIC_BATTLEGROUNDS = { "Warsong Gulch", "Arathi Basin", "Darkspear Islands" }

local function Battlegrounds()
  local names = {}
  for index = 1, GetNumBattlegroundTypes() do
    local info = C_PvP.GetBattlegroundInfo(index)
    if info and info.name and not info.isRandom then names[#names + 1] = info.name end
  end
  return #names > 0 and names or CLASSIC_BATTLEGROUNDS
end

-- The join view: why the window is empty, how to get in, and the Discord to copy.
local function BuildJoin()
  join = CreateFrame("Frame", nil, window.Inset)
  join:SetPoint("TOPLEFT", PADDING, -PADDING)
  join:SetPoint("BOTTOMRIGHT", -PADDING, PADDING)
  local text = CreateText(join)
  text:SetPoint("BOTTOMLEFT", join, "LEFT", 0, 2 * ROW)
  text:SetPoint("BOTTOMRIGHT", join, "RIGHT", 0, 2 * ROW)
  text:SetJustifyH("CENTER")
  text:SetSpacing(4)
  text:SetText(("%s is for members of the %s community. Press Ask to Join, and an officer whispers you an invite.")
    :format(ns.title, ns.COMMUNITY))
  local discord = CreateEditBox(join, BOX_W)
  discord:SetPoint("TOP", text, "BOTTOM", 0, -PADDING)
  discord:SetText(ns.DISCORD)
  discord:SetCursorPosition(0)
  discord:SetScript("OnTextChanged", function(self, userInput)
    if not userInput then return end
    self:SetText(ns.DISCORD)
    self:HighlightText()
  end)
  discord:SetScript("OnEnterPressed", EditBox_ClearFocus)
  local hint = CreateText(join, GameFontDisable)
  hint:SetPoint("TOP", discord, "BOTTOM", 0, -4)
  hint:SetText(("Discord. Click it, then press %s-C to copy."):format(COPY_KEY))
end

local function BuildBar()
  bar.bg = CreateDropdown(window, DROPDOWN_W)
  bar.bg:SetPoint("LEFT", window, "BOTTOMLEFT", LEFT, BAR_MIDDLE)
  bar.bg:SetDefaultText(BATTLEGROUND)
  bar.bg:SetupMenu(function(_, root)
    for _, name in ipairs(Battlegrounds()) do
      root:CreateRadio(name, function() return ns.form.bg == name end, function()
        ns.form.bg = name
        FormChanged()
      end)
    end
  end)
  HookTooltip(bar.bg, function(tooltip)
    GameTooltip_SetTitle(tooltip, BATTLEGROUND)
    GameTooltip_AddNormalLine(tooltip, "The battleground your group wants to play.")
  end)

  bar.size = CreateDropdown(window, SIZE_W)
  bar.size:SetPoint("LEFT", bar.bg, "RIGHT", GAP, 0)
  bar.size:SetupMenu(function(_, root)
    for _, size in ipairs(ns.SIZES) do
      root:CreateRadio(("%d Players"):format(size), function() return ns.form.size == size end, function()
        ns.form.size = size
        FormChanged()
      end)
    end
  end)
  HookTooltip(bar.size, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Group Size")
    GameTooltip_AddNormalLine(tooltip, "Players the group needs before it splits into parties of 5.")
  end)

  bar.leave = CreateButton(window, LEAVE, BUTTON_W)
  bar.leave:SetPoint("BOTTOMLEFT", LEFT, BAR_BORDER + GAP)
  bar.leave:SetScript("OnClick", function()
    if ns.premade then ns.Leave() else ns.DeclineSync() end
  end)
  HookTooltip(bar.leave, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, self:GetText())
    if not ns.premade then return GameTooltip_AddNormalLine(tooltip, "Turns down their party sync.") end
    GameTooltip_AddNormalLine(tooltip, ns.test and "Ends the test. Nothing was sent to anyone."
      or ns.premade.session and ns.premade.id == ns.me and "Ends the party sync for every party. The parties stay."
      or ns.premade.session and "Takes your party out of the party sync. Your party stays."
      or ns.premade.id == ns.me and "Takes your group off the list. Your raid stays."
      or ns.Step() == "wait" and "Withdraws your request to join." or "Stops showing this group's steps. Your group stays.")
  end)

  bar.needs = CreateDropdown(window, DROPDOWN_W)
  bar.needs:SetDefaultText(("%s: %s"):format(NEED, NONE))
  bar.needs:SetupMenu(function(_, root)
    root:CreateTitle(ROLE)
    for _, token in ipairs(ns.ROLES) do root:CreateCheckbox(ns.NeedName(token), IsNeeded, ToggleNeed, token) end
    root:CreateDivider()
    root:CreateTitle(CLASS)
    for _, token in ipairs(CLASS_SORT_ORDER) do root:CreateCheckbox(ns.NeedName(token), IsNeeded, ToggleNeed, token) end
  end)
  bar.needs:SetSelectionText(function()
    local count, last = 0, nil
    for _, token in ipairs(ns.NEEDS) do
      if ns.form.needs[token] then count, last = count + 1, token end
    end
    return ("%s: %s"):format(NEED, count == 0 and NONE or count == 1 and ns.NeedName(last) or count)
  end)
  HookTooltip(bar.needs, function(tooltip)
    GameTooltip_SetTitle(tooltip, NEED)
    GameTooltip_AddNormalLine(tooltip, "The roles and classes your group still needs.")
  end)

  bar.main = CreateButton(window, LIST_GROUP, BUTTON_W)
  bar.main:SetPoint("BOTTOMRIGHT", RIGHT, BAR_BORDER + GAP)
  bar.main:SetMotionScriptsWhileDisabled(true)
  bar.main:SetScript("OnClick", function() action.run() end)
  HookTooltip(bar.main, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, action.label)
    GameTooltip_AddNormalLine(tooltip, action.tip)
    if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, action.reason) end
  end)

  bar.extra = CreateButton(window, "", BUTTON_W)
  bar.extra:SetPoint("RIGHT", bar.main, "LEFT", -GAP, 0)
  bar.extra:SetMotionScriptsWhileDisabled(true)
  bar.extra:SetScript("OnClick", function() extra.run() end)
  HookTooltip(bar.extra, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, extra.label)
    GameTooltip_AddNormalLine(tooltip, extra.tip)
    if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, extra.reason) end
  end)

  -- After Leave, its art starting 5 right of Leave for the cap (InputBoxTemplates.xml:49). Its right end follows the
  -- buttons shown, in LayoutBar.
  bar.say = CreateHintBox(window, "Message all parties")
  bar.say:SetPoint("LEFT", bar.leave, "RIGHT", GAP + 5, 0)
  bar.say:SetMaxBytes(SAY_MAX)
  bar.say:SetScript("OnEnterPressed", function(self)
    ns.Say(self:GetText())
    self:SetText("")
    self:ClearFocus()
  end)
  HookTooltip(bar.say, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Message All Parties")
    GameTooltip_AddNormalLine(tooltip, "Each party leader posts it in their party chat, so every player sees it.")
    GameTooltip_AddInstructionLine(tooltip, "Press Enter to send.")
  end)

  -- Between the needs and the main button, its art starting 5 left of the box for the cap (InputBoxTemplates.xml:49).
  bar.note = CreateHintBox(window, "Note, such as your voice chat")
  bar.note:SetPoint("LEFT", bar.needs, "RIGHT", GAP + 5, 0)
  bar.note:SetPoint("RIGHT", bar.main, "LEFT", -GAP, 0)
  bar.note:SetMaxLetters(NOTE_MAX)
  bar.note:SetScript("OnEnterPressed", EditBox_ClearFocus)
  bar.note:HookScript("OnEditFocusLost", function(self)
    if self:GetText() == (ns.form.note or "") then return end
    ns.form.note = self:GetText()
    FormChanged()
  end)
  HookTooltip(bar.note, function(tooltip)
    GameTooltip_SetTitle(tooltip, LABEL_NOTE)
    GameTooltip_AddNormalLine(tooltip, "One line the community sees with your group.")
  end)
end

local function Build()
  window = CreateWindow("CleanPvPQueueFrame", ns.title, ns.ICON, WIDTH, HEIGHT, ns.db.position)
  ns.window = window

  heading = CreateText(window, GameFontNormal)
  heading:SetPoint("LEFT", window, "TOPLEFT", TITLE_LEFT, ATTIC_MIDDLE + GAP)
  heading:SetPoint("RIGHT", window, "TOPRIGHT", RIGHT, ATTIC_MIDDLE + GAP)
  heading:SetWordWrap(false)
  body = CreateText(window)
  body:SetPoint("LEFT", window, "TOPLEFT", TITLE_LEFT, ATTIC_MIDDLE - GAP)
  body:SetPoint("RIGHT", window, "TOPRIGHT", RIGHT, ATTIC_MIDDLE - GAP)
  body:SetWordWrap(false)

  scroll = CreateFrame("ScrollFrame", nil, window.Inset, "ScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", PADDING, -PADDING)
  scroll:SetPoint("BOTTOMRIGHT", -(PADDING + GUTTER), PADDING)
  scroll.ScrollBar:SetHideIfUnscrollable(true)
  scroll.content = CreateFrame("Frame", nil, scroll)
  scroll.content:SetSize(CONTENT_W - GUTTER, 1)
  scroll:SetScrollChild(scroll.content)

  empty = CreateText(window.Inset, GameFontDisable)
  empty:SetPoint("LEFT", PADDING, 0)
  empty:SetPoint("RIGHT", -PADDING, 0)
  empty:SetJustifyH("CENTER")

  BuildJoin()
  BuildBar()
  bar.size:GenerateMenu() -- shows the preselected size before the menu first opens
  window:SetScript("OnShow", ns.UpdateWindow)
end

function ns.Toggle()
  if not window then Build() end
  window:SetShown(not window:IsShown())
end

-- Brings the window up at a step that needs the player: the parties, the countdown and the verdict.
function ns.Open()
  if not window then Build() end
  window:Show()
end
