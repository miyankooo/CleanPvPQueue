local _, ns = ...

-- Blizzard-native window (no custom themes) on the 4 px / 8 px grid (wow-forever-dev/references/design.md):
-- ButtonFrameTemplate + CollectionsBackgroundTemplate brown panel, PanelTopTabButtonTemplate tabs,
-- native fonts (GameFontNormal, GameFontHighlight, GameFontDisable, GameFontNormalLarge) and Blizzard color objects only.
--
-- Width: PANEL_INSET_LEFT_OFFSET (4) + INSET_W (904) - PANEL_INSET_RIGHT_OFFSET (-6) = 914.
--   3x5 mode: 3 columns of 296 with two 8 px gaps (3 * 296 + 16 = 904), vertical divider centered in each gap.
--   2x5 mode: 2 columns of 448 with one 8 px gap (2 * 448 + 8 = 904), vertical divider centered in the gap.
-- Height: ATTIC_H (60) + INSET_H (472) + BAR_H (44) = 576.

local GAP, PADDING, ROW, GUTTER = 8, 16, 24, 24
local BAR_BORDER = 4
local BAR_H = BAR_BORDER + GAP + ROW + GAP -- 44
local BAR_MIDDLE = BAR_BORDER + GAP + ROW / 2 -- 24
local LEFT_EDGE, RIGHT_EDGE = 20, -22 -- inset sides 4/-6 plus 16 padding
local ATTIC_H = 60 -- PANEL_INSET_ATTIC_OFFSET (Mainline/SharedUIPanelTemplates.lua:8-9)
local INSET_W = 904
local INSET_H = 472
local WIDTH = 4 + INSET_W + 6 -- 914
local HEIGHT = ATTIC_H + INSET_H + BAR_H -- 576
local CONTENT_W = INSET_W - 2 * PADDING -- 872

local COL_W_3 = 296 -- 3 * 296 + 2 * 8 = 904
local COL_W_2 = 448 -- 2 * 448 + 1 * 8 = 904
local PARTY_TOP = -76
local PARTY_H = 196
local HEADER_H = 26
local PLAYER_H = 24
local PLAYER_GAP = 3 -- Blizzard Statistics list native spacing (design.md Lists)
local SESSION_ROW_H = 44
local ROW_SPACING = 3

local DIALOG_W, DIALOG_SIDE, DIALOG_TOP = 480, 24, 40
local IS_MAC = IsMacClient()
local isCopyModifierDown = IS_MAC and IsMetaKeyDown or IsControlKeyDown
local COPY_KEY = IS_MAC and CMD_KEY_TEXT or CTRL_KEY_TEXT
local BACKGROUND_CORNERS = { "BGCornerTopLeft", "BGCornerTopRight", "BGCornerBottomLeft", "BGCornerBottomRight" }
local LEADER_CROWN = " " .. CreateAtlasMarkup("groupfinder-icon-leader", 14, 9, 0, 0)
local OK_MARK = CreateAtlasMarkup("common-icon-checkmark", 12, 12)
local BAD_MARK = CreateAtlasMarkup("UI-LFG-DeclineMark", 12, 12)
local READY_MARKS = { r = "UI-LFG-ReadyMark", n = "UI-LFG-DeclineMark", w = "UI-LFG-PendingMark" }

local window, atticStatus, tab1, tab2, activeTab
local sessionsPane, activePane, joinPane
local copyDialog

-- Helpers --------------------------------------------------------------------------------------------------------

local function CreateText(parent, fontObject, layer)
  local fs = parent:CreateFontString(nil, layer or "ARTWORK")
  fs:SetFontObject(fontObject or GameFontHighlight)
  fs:SetJustifyH("LEFT")
  return fs
end

local function HookTooltip(frame, fill, anchor)
  frame:HookScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, anchor or "ANCHOR_RIGHT")
    fill(GameTooltip, self)
    GameTooltip:Show()
  end)
  frame:HookScript("OnLeave", GameTooltip_Hide)
end

local function CreateButton(parent, label, width, height)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetText(label or "")
  b:SetSize(width or 128, height or ROW)
  b:SetMotionScriptsWhileDisabled(true)
  return b
end

local function CreateDropdown(parent, width)
  local dd = CreateFrame("DropdownButton", nil, parent, "WowStyle1DropdownTemplate")
  dd:SetWidth(width or 160)
  return dd
end

local function CreateEditBox(parent, width)
  local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
  box:SetSize(width or 160, 20) -- native InputBoxTemplate height (InputBoxTemplates.xml:47)
  box:SetAutoFocus(false)
  box:SetFontObject(GameFontHighlight)
  return box
end

local function CreateHintBox(parent, hint, width)
  local box = CreateFrame("EditBox", nil, parent, "InputBoxInstructionsTemplate")
  if width then box:SetWidth(width) end
  box:SetHeight(20)
  box:SetAutoFocus(false)
  box:SetFontObject(GameFontHighlight)
  local r, g, b = box.Instructions:GetTextColor()
  box.Instructions:SetFontObject(GameFontDisable)
  box.Instructions:SetTextColor(r, g, b)
  box.Instructions:ClearAllPoints()
  box.Instructions:SetAllPoints()
  box.Instructions:SetText(hint or "")
  return box
end

local function CreateHorizontalDivider(parent)
  local tex = parent:CreateTexture(nil, "ARTWORK")
  tex:SetAtlas("Options_HorizontalDivider", TextureKitConstants.IgnoreAtlasSize)
  tex:SetHeight(2)
  return tex
end

local function CreateVerticalDivider(parent)
  local tex = parent:CreateTexture(nil, "ARTWORK")
  tex:SetAtlas("Options_HorizontalDivider", TextureKitConstants.UseAtlasSize)
  SetClampedTextureRotation(tex, 90)
  tex:SetWidth(2)
  return tex
end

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
  local mid = line:CreateTexture(nil, "BACKGROUND")
  mid:SetAtlas("charactercreate-customize-dropdown-linemouseover-middle")
  mid:SetPoint("TOPLEFT", left, "TOPRIGHT")
  mid:SetPoint("BOTTOMRIGHT", right, "BOTTOMLEFT")
  return line
end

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
    if position then
      position.point, position.relPoint, position.x, position.y = point, relPoint, x, y
    end
  end)
  frame:ClearAllPoints()
  if position and position.point then
    frame:SetPoint(position.point, UIParent, position.relPoint or position.point, position.x or 0, position.y or 0)
  else
    frame:SetPoint("CENTER")
  end
  frame:Hide()
  tinsert(UISpecialFrames, name)
end

-- Copy Dialog (Check PvP or Session ID) --------------------------------------------------------------------------

local function BuildCopyDialog()
  local dialog = CreateFrame("Frame", "CleanPvPQueueCopyDialog", UIParent)
  CreateFrame("Frame", nil, dialog, "DialogBorderTemplate")
  local header = CreateFrame("Frame", nil, dialog, "DialogHeaderTemplate")
  dialog.header = header
  -- UIPanelCloseButton 2 in from corner (Blizzard_Channels/Mainline/CreateChannelPopup.xml:73-75).
  local close = CreateFrame("Button", nil, dialog, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -2, -2)
  close:SetScript("OnClick", function() dialog:Hide() end)

  dialog.subject = CreateText(dialog, GameFontNormalLarge)
  dialog.subject:SetPoint("TOPLEFT", DIALOG_SIDE, -DIALOG_TOP)
  dialog.subject:SetPoint("TOPRIGHT", -DIALOG_SIDE, -DIALOG_TOP)

  local box = CreateEditBox(dialog, DIALOG_W - 2 * DIALOG_SIDE - 5)
  box:SetPoint("TOPLEFT", DIALOG_SIDE + 5, -(DIALOG_TOP + 16 + GAP)) -- 5 px left cap
  box:SetScript("OnEscapePressed", function() dialog:Hide() end)
  box:SetScript("OnMouseUp", EditBox_HighlightText)
  box:SetScript("OnTextChanged", function(self, userInput)
    if userInput and dialog.value and self:GetText() ~= dialog.value then
      self:SetText(dialog.value)
      self:HighlightText()
    end
  end)
  box:SetScript("OnKeyDown", function(self, key)
    if key ~= "C" or not isCopyModifierDown() then return end
    self:HighlightText()
    C_Timer.After(0.2, function()
      dialog:Hide()
      UIErrorsFrame:AddMessage(dialog.copiedMsg or "Copied.", GREEN_FONT_COLOR:GetRGBA())
    end)
  end)
  dialog.box = box

  dialog.hint = CreateText(dialog, GameFontDisable)
  dialog.hint:SetPoint("TOPLEFT", box, "BOTTOMLEFT", -5, -4)
  dialog.hint:SetPoint("TOPRIGHT", -DIALOG_SIDE, 0)

  dialog:SetSize(DIALOG_W, math.ceil((DIALOG_TOP + 16 + GAP + 20 + 4 + 16 + DIALOG_SIDE) / 8) * 8)
  MakeMovable(dialog, "CleanPvPQueueCopyDialog", "DIALOG", { point = "CENTER", y = 120 })
  return dialog
end

local function ShowCopyDialog(title, subject, value, hint, copiedMsg)
  copyDialog = copyDialog or BuildCopyDialog()
  copyDialog.header:Setup(title)
  copyDialog.subject:SetText(subject)
  copyDialog.value = value
  copyDialog.copiedMsg = copiedMsg
  copyDialog.box:SetText(value)
  copyDialog.hint:SetText(hint or ("Press %s-C to copy and close."):format(COPY_KEY))
  copyDialog:Show()
  copyDialog.box:SetFocus()
  copyDialog.box:HighlightText()
end

local function ShowCheckPvP(name)
  local url = ns.CheckPvPLink(name)
  if not url then return UIErrorsFrame:AddExternalErrorMessage("This player has no Check PvP page.") end
  ShowCopyDialog("Check PvP", ns.Display(name), url, ("Press %s-C to copy and close."):format(COPY_KEY), "Check PvP link copied.")
end

local function ShowCopySessionId()
  local S = ns.session
  if not S then return end
  ShowCopyDialog("Session ID", S.id, S.id,
    ("Press %s-C to copy. Session chat channel: /join %s."):format(COPY_KEY, S.channel or ""),
    "Session ID copied.")
end

-- Role Dropdown Helper -------------------------------------------------------------------------------------------

local function SetupRoleDropdown(dropdown)
  dropdown:SetupMenu(function(_, root)
    root:CreateTitle(ROLE)
    for _, role in ipairs(ns.ROLES) do
      local label = ns.RoleIconMarkup(role, 14) .. " " .. ns.ROLE_NAMES[role]
      root:CreateRadio(label, function() return ns.GetMyRole() == role end, function()
        ns.SetMyRole(role)
      end)
    end
  end)
  dropdown:SetSelectionText(function()
    local r = ns.GetMyRole()
    return ns.RoleIconMarkup(r, 14) .. " " .. ns.ROLE_NAMES[r]
  end)
end

-- Tab 1: Sessions Pane (Session ID Join + Two-Column Ongoing Session Browser & Member Inspector) -----------------

local BROWSER_LIST_W = 360 -- 360 + 8 gap + 536 detail = 904 (INSET_W)
local BROWSER_DETAIL_X = 368
local BROWSER_DETAIL_W = 536
local BROWSER_COL_TOP = -56
local BROWSER_COL_H = 400 -- 56 + 400 + 16 bottom padding = 472 (INSET_H)

local sessionRows = {}
local detailPools = { header = {}, member = {}, note = {} }
local detailUsed = { header = 0, member = 0, note = 0 }
local selectedSessionId = nil
local lobbyBar = {}

local function StatusLabel(status)
  if status == "inbg" then return GRAY_FONT_COLOR:WrapTextInColorCode("In Battleground") end
  if status == "queued" then return NORMAL_FONT_COLOR:WrapTextInColorCode("In Queue") end
  if status == "queueing" then return YELLOW_FONT_COLOR:WrapTextInColorCode("Queueing") end
  return GREEN_FONT_COLOR:WrapTextInColorCode("Forming")
end

local function BuildSessionsPane(win, parent)
  local pane = CreateFrame("Frame", nil, parent)
  pane:SetAllPoints()

  -- Top strip: Session ID quick join + My Role selector (y = -16, height 24)
  local joinLabel = CreateText(pane, GameFontNormal)
  joinLabel:SetPoint("TOPLEFT", PADDING, -PADDING - 6)
  joinLabel:SetText("Session ID")

  local roleDD = CreateDropdown(pane, 112)
  roleDD:SetPoint("TOPRIGHT", -PADDING, -PADDING)
  SetupRoleDropdown(roleDD)
  HookTooltip(roleDD, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Your Role")
    GameTooltip_AddNormalLine(tooltip, "Sets your role when joining, applying, or waiting for a session.")
  end)
  pane.roleDD = roleDD

  local joinBtn = CreateButton(pane, "Join Session", 128)
  joinBtn:SetPoint("RIGHT", roleDD, "LEFT", -GAP, 0)
  joinBtn:Disable()

  local joinBox = CreateHintBox(pane, "Enter session ID, for example CPQ-wild-rabbit-howling")
  joinBox:SetPoint("LEFT", joinLabel, "RIGHT", GAP + 5, 0) -- 5 px for InputBox left cap
  joinBox:SetPoint("RIGHT", joinBtn, "LEFT", -GAP, 0)
  joinBox:HookScript("OnTextChanged", function(self)
    joinBtn:SetEnabled(ns.NormalizeSessionId(self:GetText()) ~= nil)
  end)
  local function DoJoinById()
    local id = ns.NormalizeSessionId(joinBox:GetText())
    if not id then return end
    ns.JoinSessionById(id)
    joinBox:SetText("")
    joinBox:ClearFocus()
  end
  joinBtn:SetScript("OnClick", DoJoinById)
  joinBox:SetScript("OnEnterPressed", DoJoinById)
  HookTooltip(joinBtn, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, "Join Session")
    GameTooltip_AddNormalLine(tooltip, "Joins this session and its shared chat channel. Party leaders claim an open party slot. Solo players apply or join the waiting list.")
    if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, "Type or paste a session ID first.") end
  end)

  local div1 = CreateHorizontalDivider(pane)
  div1:SetPoint("TOPLEFT", PADDING, -48)
  div1:SetPoint("TOPRIGHT", -PADDING, -48)

  -- Left column: Ongoing Sessions list
  local listCol = CreateFrame("Frame", nil, pane)
  listCol:SetPoint("TOPLEFT", 0, BROWSER_COL_TOP)
  listCol:SetSize(BROWSER_LIST_W, BROWSER_COL_H)

  local listTitle = CreateText(listCol, GameFontNormal)
  listTitle:SetPoint("TOPLEFT", PADDING, 0)
  listTitle:SetText("Ongoing Sessions")
  pane.listTitle = listTitle

  local scroll = CreateFrame("ScrollFrame", nil, listCol, "ScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", PADDING, -24)
  scroll:SetPoint("BOTTOMRIGHT", -(PADDING + GUTTER), 0)
  scroll.ScrollBar:SetHideIfUnscrollable(true)
  scroll.content = CreateFrame("Frame", nil, scroll)
  scroll.content:SetSize(BROWSER_LIST_W - 2 * PADDING - GUTTER, 1)
  scroll:SetScrollChild(scroll.content)
  pane.scroll = scroll

  local empty = CreateText(listCol, GameFontDisable)
  empty:SetPoint("LEFT", scroll, "LEFT", 0, 0)
  empty:SetPoint("RIGHT", scroll, "RIGHT", 0, 0)
  empty:SetJustifyH("CENTER")
  empty:SetSpacing(4)
  empty:SetText("No ongoing sessions yet. Enter a session ID above or start a new session below.")
  pane.empty = empty

  -- Vertical divider between left list and right member inspector
  local vdiv = CreateVerticalDivider(pane)
  vdiv:SetPoint("TOPLEFT", BROWSER_LIST_W + 3, BROWSER_COL_TOP)
  vdiv:SetHeight(BROWSER_COL_H)

  -- Right column: Selected Ongoing Session Inspector (parties, members, roles, apply/waitlist)
  local detailCol = CreateFrame("Frame", nil, pane)
  detailCol:SetPoint("TOPLEFT", BROWSER_DETAIL_X, BROWSER_COL_TOP)
  detailCol:SetSize(BROWSER_DETAIL_W, BROWSER_COL_H)
  pane.detailCol = detailCol

  local detailEmpty = CreateText(detailCol, GameFontDisable)
  detailEmpty:SetPoint("LEFT", PADDING, 0)
  detailEmpty:SetPoint("RIGHT", -PADDING, 0)
  detailEmpty:SetJustifyH("CENTER")
  detailEmpty:SetText("Select an ongoing session to view its parties, members, and waiting list.")
  pane.detailEmpty = detailEmpty

  local detailBody = CreateFrame("Frame", nil, detailCol)
  detailBody:SetAllPoints()
  detailBody:Hide()
  pane.detailBody = detailBody

  detailBody.status = CreateText(detailBody, GameFontHighlight)
  detailBody.status:SetPoint("TOPRIGHT", -PADDING, 0)
  detailBody.status:SetJustifyH("RIGHT")

  detailBody.title = CreateText(detailBody, GameFontNormal)
  detailBody.title:SetPoint("TOPLEFT", PADDING, 0)
  detailBody.title:SetPoint("TOPRIGHT", detailBody.status, "TOPLEFT", -GAP, 0)
  detailBody.title:SetWordWrap(false)

  detailBody.meta = CreateText(detailBody, GameFontHighlight)
  detailBody.meta:SetPoint("TOPLEFT", PADDING, -20)
  detailBody.meta:SetPoint("TOPRIGHT", -PADDING, -20)
  detailBody.meta:SetWordWrap(false)

  detailBody.note = CreateText(detailBody, GameFontDisable)
  detailBody.note:SetPoint("TOPLEFT", PADDING, -38)
  detailBody.note:SetPoint("TOPRIGHT", -PADDING, -38)
  detailBody.note:SetWordWrap(false)

  local detailScroll = CreateFrame("ScrollFrame", nil, detailBody, "ScrollFrameTemplate")
  detailScroll:SetPoint("TOPLEFT", PADDING, -60)
  detailScroll:SetPoint("BOTTOMRIGHT", -(PADDING + GUTTER), ROW + GAP)
  detailScroll.ScrollBar:SetHideIfUnscrollable(true)
  detailScroll.content = CreateFrame("Frame", nil, detailScroll)
  detailScroll.content:SetSize(BROWSER_DETAIL_W - 2 * PADDING - GUTTER, 1)
  detailScroll:SetScrollChild(detailScroll.content)
  detailBody.scroll = detailScroll

  detailBody.applyBtn = CreateButton(detailBody, "Apply", 128)
  detailBody.applyBtn:SetPoint("BOTTOMRIGHT", -PADDING, 0)

  detailBody.partyBtn = CreateButton(detailBody, "Join Party", 112)
  detailBody.partyBtn:SetPoint("RIGHT", detailBody.applyBtn, "LEFT", -GAP, 0)

  detailBody.applyNote = CreateHintBox(detailBody, "Optional note when applying")
  detailBody.applyNote:SetPoint("LEFT", detailBody, "BOTTOMLEFT", PADDING + 5, ROW / 2)
  detailBody.applyNote:SetPoint("RIGHT", detailBody.partyBtn, "LEFT", -GAP, 0)
  detailBody.applyNote:SetMaxLetters(24)
  detailBody.applyNote:SetScript("OnEnterPressed", EditBox_ClearFocus)

  -- Bottom bar controls for creating a new session (shown on Tab 1)
  lobbyBar.bg = CreateDropdown(win, 160)
  lobbyBar.bg:SetPoint("LEFT", win, "BOTTOMLEFT", LEFT_EDGE, BAR_MIDDLE)
  lobbyBar.bg:SetDefaultText(BATTLEGROUND)
  lobbyBar.bg:SetupMenu(function(_, root)
    for _, name in ipairs(ns.Battlegrounds()) do
      root:CreateRadio(name, function() return (ns.form.bg or ns.Battlegrounds()[1]) == name end, function()
        ns.form.bg = name
        ns.Refresh()
      end)
    end
  end)
  HookTooltip(lobbyBar.bg, function(tooltip)
    GameTooltip_SetTitle(tooltip, BATTLEGROUND)
    GameTooltip_AddNormalLine(tooltip, "The battleground for your new session.")
  end)

  lobbyBar.setup = CreateDropdown(win, 96)
  lobbyBar.setup:SetPoint("LEFT", lobbyBar.bg, "RIGHT", GAP, 0)
  lobbyBar.setup:SetupMenu(function(_, root)
    root:CreateRadio("2x5 (10)", function() return ns.form.maxParties == 2 end, function()
      ns.form.maxParties = 2
      ns.Refresh()
    end)
    root:CreateRadio("3x5 (15)", function() return ns.form.maxParties == 3 end, function()
      ns.form.maxParties = 3
      ns.Refresh()
    end)
  end)
  HookTooltip(lobbyBar.setup, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Session Setup")
    GameTooltip_AddNormalLine(tooltip, "Choose 2x5 for two parties of 5 or 3x5 for three parties of 5.")
  end)

  local priv = CreateFrame("CheckButton", nil, win, "CheckboxWithLabelTemplate")
  priv:SetSize(24, 24)
  priv:SetPoint("LEFT", lobbyBar.setup, "RIGHT", GAP, 0)
  priv.Text:SetFontObject(GameFontHighlight)
  priv.Text:ClearAllPoints()
  priv.Text:SetPoint("LEFT", priv, "RIGHT", 4, 0)
  priv.Text:SetText("Private")
  priv:SetHitRectInsets(0, -math.ceil(priv.Text:GetStringWidth() + 4), 0, 0)
  priv:SetScript("OnClick", function(self)
    ns.form.private = self:GetChecked() and true or false
  end)
  HookTooltip(priv, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Private Session")
    GameTooltip_AddNormalLine(tooltip, "Hides the session from the Ongoing Sessions list. Only players with your session ID can join.")
  end)
  lobbyBar.priv = priv

  lobbyBar.create = CreateButton(win, "New Session", 128)
  lobbyBar.create:SetPoint("BOTTOMRIGHT", RIGHT_EDGE, BAR_BORDER + GAP)
  lobbyBar.create:SetScript("OnClick", function()
    ns.CreateSession({
      bg = ns.form.bg or ns.Battlegrounds()[1],
      maxParties = ns.form.maxParties,
      private = ns.form.private,
      note = ns.form.note,
    })
  end)
  HookTooltip(lobbyBar.create, function(tooltip)
    GameTooltip_SetTitle(tooltip, "New Session")
    GameTooltip_AddNormalLine(tooltip, "Creates a new session with a shareable ID and a dedicated session chat channel.")
  end)

  lobbyBar.note = CreateHintBox(win, "Optional note, for example voice or min rank")
  lobbyBar.note:SetPoint("LEFT", priv.Text, "RIGHT", PADDING + 5, 0)
  lobbyBar.note:SetPoint("RIGHT", lobbyBar.create, "LEFT", -GAP, 0)
  lobbyBar.note:SetMaxLetters(40)
  lobbyBar.note:SetScript("OnEnterPressed", EditBox_ClearFocus)
  lobbyBar.note:HookScript("OnEditFocusLost", function(self)
    ns.form.note = strtrim(self:GetText() or "")
  end)
  HookTooltip(lobbyBar.note, function(tooltip)
    GameTooltip_SetTitle(tooltip, LABEL_NOTE)
    GameTooltip_AddNormalLine(tooltip, "Shown on the Ongoing Sessions list.")
  end)

  return pane
end

local function AcquireSessionRow(index)
  if sessionRows[index] then return sessionRows[index] end
  local row = CreateFrame("Button", nil, sessionsPane.scroll.content)
  row:SetHeight(SESSION_ROW_H)
  row.line = CreateHoverLine(row)
  row:SetScript("OnClick", function(self)
    if not self.entry then return end
    PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
    selectedSessionId = self.entry.id
    ns.RequestSessionDetails(selectedSessionId)
    ns.Refresh()
  end)
  row:SetScript("OnEnter", function(self)
    if self.entry and self.entry.id ~= selectedSessionId then self.line:SetAlpha(0.10) end
    if not self.entry then return end
    local e = self.entry
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip_SetTitle(GameTooltip, e.id)
    GameTooltip_AddColoredDoubleLine(GameTooltip, BATTLEGROUND, e.bg, NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
    GameTooltip_AddColoredDoubleLine(GameTooltip, "Players", ("%d of %d (%d of %d parties)"):format(
      e.playerCount or 0, e.maxParties * 5, e.partyCount or 0, e.maxParties), NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
    GameTooltip_AddColoredDoubleLine(GameTooltip, "Host", ns.Display(e.host), NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
    GameTooltip_AddInstructionLine(GameTooltip, "Click to inspect parties and members.")
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", function(self)
    self.line:SetAlpha(self.entry and self.entry.id == selectedSessionId and 0.20 or 0)
    GameTooltip_Hide()
  end)

  row.right = CreateText(row, GameFontHighlight)
  row.right:SetPoint("TOPRIGHT", -6, -6)
  row.right:SetJustifyH("RIGHT")

  row.top = CreateText(row, GameFontNormal)
  row.top:SetPoint("TOPLEFT", 6, -6)
  row.top:SetPoint("TOPRIGHT", row.right, "TOPLEFT", -GAP, 0)
  row.top:SetWordWrap(false)

  row.bottomRight = CreateText(row, GameFontHighlight)
  row.bottomRight:SetPoint("TOPRIGHT", -6, -24)
  row.bottomRight:SetJustifyH("RIGHT")

  row.bottom = CreateText(row, GameFontDisable)
  row.bottom:SetPoint("TOPLEFT", 6, -24)
  row.bottom:SetPoint("TOPRIGHT", row.bottomRight, "TOPLEFT", -GAP, 0)
  row.bottom:SetWordWrap(false)

  sessionRows[index] = row
  return row
end

local function AcquireDetailRow(kind)
  detailUsed[kind] = detailUsed[kind] + 1
  local pool = detailPools[kind]
  local row = pool[detailUsed[kind]]
  if row then return row end
  local parent = sessionsPane.detailBody.scroll.content
  if kind == "header" then
    row = CreateFrame("Frame", nil, parent)
    row:SetHeight(HEADER_H)
    local bg = row:CreateTexture(nil, "BACKGROUND")
    bg:SetAtlas("common-button-list-collapseExpand")
    bg:SetAllPoints()
    row.count = CreateText(row, GameFontHighlight)
    row.count:SetPoint("RIGHT", -8, 0)
    row.count:SetJustifyH("RIGHT")
    row.title = CreateText(row, GameFontNormal)
    row.title:SetPoint("LEFT", 10, 0)
    row.title:SetPoint("RIGHT", row.count, "LEFT", -GAP, 0)
    row.title:SetWordWrap(false)
  elseif kind == "member" then
    row = CreateFrame("Button", nil, parent)
    row:SetHeight(PLAYER_H)
    row.line = CreateHoverLine(row)
    row:SetScript("OnClick", function(self)
      if self.member then ShowCheckPvP(self.member.name) end
    end)
    row:SetScript("OnEnter", function(self)
      self.line:SetAlpha(0.10)
      if not self.member then return end
      local m = self.member
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip_SetTitle(GameTooltip, ns.Display(m.name))
      local clsSpec = (m.spec ~= "" and (m.spec .. " ") or "") .. ns.ClassName(m.class)
      GameTooltip_AddColoredDoubleLine(GameTooltip, "Spec and Role",
        ("%s (%s)"):format(clsSpec, ns.ROLE_NAMES[m.role] or m.role), NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
      GameTooltip_AddInstructionLine(GameTooltip, "Click to copy Check PvP link.")
      GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function(self)
      self.line:SetAlpha(0)
      GameTooltip_Hide()
    end)
    row.roleIcon = row:CreateTexture(nil, "ARTWORK")
    row.roleIcon:SetSize(16, 16)
    row.roleIcon:SetPoint("LEFT", 2, 0)
    row.classIcon = row:CreateTexture(nil, "ARTWORK")
    row.classIcon:SetSize(16, 16)
    row.classIcon:SetPoint("LEFT", row.roleIcon, "RIGHT", 4, 0)
    row.right = CreateText(row, GameFontDisable)
    row.right:SetPoint("RIGHT", -4, 0)
    row.right:SetJustifyH("RIGHT")
    row.name = CreateText(row, GameFontHighlight)
    row.name:SetPoint("LEFT", row.classIcon, "RIGHT", 4, 0)
    row.name:SetPoint("RIGHT", row.right, "LEFT", -GAP, 0)
    row.name:SetWordWrap(false)
  else
    row = CreateFrame("Frame", nil, parent)
    row:SetHeight(PLAYER_H)
    row.text = CreateText(row, GameFontDisable)
    row.text:SetPoint("LEFT", 2, 0)
    row.text:SetPoint("RIGHT", -4, 0)
    row.text:SetWordWrap(false)
  end
  pool[detailUsed[kind]] = row
  return row
end

local function RefreshSelectedSessionDetail(entry, canLeadParty)
  local body = sessionsPane.detailBody
  sessionsPane.detailEmpty:SetShown(entry == nil)
  body:SetShown(entry ~= nil)
  if not entry then return end

  local maxPlayers = entry.maxParties * ns.PARTY_SIZE
  local full = (entry.playerCount or 0) >= maxPlayers
  body.title:SetText(("%s, %dx5  %s"):format(
    entry.bg or BATTLEGROUND, entry.maxParties, HIGHLIGHT_FONT_COLOR:WrapTextInColorCode(entry.id)))
  body.status:SetText(StatusLabel(entry.status))

  local roleText = ("%s %d  %s %d  %s %d"):format(
    ns.RoleIconMarkup("TANK", 12), entry.tanks or 0,
    ns.RoleIconMarkup("HEALER", 12), entry.healers or 0,
    ns.RoleIconMarkup("DAMAGER", 12), entry.dps or 0)
  local waitText = (entry.waitCount or 0) > 0 and (", %d waiting"):format(entry.waitCount) or ""
  local hostText = ns.ClassColored(entry.hostClass, ns.Display(entry.host)) .. LEADER_CROWN
  body.meta:SetText(("%d of %d players%s   %s   Host: %s"):format(
    entry.playerCount or 0, maxPlayers, waitText, roleText, hostText))

  local chanName = ns.SessionChannelName(entry.id) or ""
  if entry.note and entry.note ~= "" then
    body.note:SetText(("%s  Channel: /join %s"):format(entry.note, chanName))
  else
    body.note:SetText(("Session chat channel: /join %s"):format(chanName))
  end

  -- Render live parties and members
  for kind in pairs(detailUsed) do detailUsed[kind] = 0 end
  local y = -2
  if not entry.parties then
    local noteRow = AcquireDetailRow("note")
    noteRow:ClearAllPoints()
    noteRow:SetPoint("TOPLEFT", 0, y)
    noteRow:SetPoint("TOPRIGHT", 0, y)
    noteRow.text:SetText("Loading session roster from host...")
    noteRow:Show()
    y = y - PLAYER_H - ROW_SPACING
  else
    for k = 1, entry.maxParties do
      local p = entry.parties[k]
      local members = p and p.members or {}
      local hdr = AcquireDetailRow("header")
      hdr:ClearAllPoints()
      hdr:SetPoint("TOPLEFT", 0, y)
      hdr:SetPoint("TOPRIGHT", 0, y)
      if p and p.leader then
        local ldrClass = members[1] and members[1].class or nil
        hdr.title:SetText(("Party %d: %s"):format(k, ns.ClassColored(ldrClass, ns.Display(p.leader))))
        local col = #members >= ns.PARTY_SIZE and GREEN_FONT_COLOR or HIGHLIGHT_FONT_COLOR
        hdr.count:SetText(col:WrapTextInColorCode(("%d/%d"):format(#members, ns.PARTY_SIZE)))
      else
        hdr.title:SetText(GRAY_FONT_COLOR:WrapTextInColorCode(("Party %d: Open"):format(k)))
        hdr.count:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("0/5"))
      end
      hdr:Show()
      y = y - HEADER_H - ROW_SPACING

      if p and p.leader and #members > 0 then
        for i, m in ipairs(members) do
          local row = AcquireDetailRow("member")
          row.member = m
          row:ClearAllPoints()
          row:SetPoint("TOPLEFT", 20, y) -- Statistics list native 20 px indent (design.md Lists)
          row:SetPoint("TOPRIGHT", 0, y)
          row.roleIcon:SetAtlas(ns.RoleIconAtlas(m.role))
          local clsAtlas = ns.ClassIconAtlas(m.class)
          if clsAtlas then row.classIcon:SetAtlas(clsAtlas); row.classIcon:Show() else row.classIcon:Hide() end
          local disp = ns.ClassColored(m.class, ns.Display(m.name))
          row.name:SetText(i == 1 and (disp .. LEADER_CROWN) or disp)
          local parts = {}
          if m.spec and m.spec ~= "" then parts[#parts + 1] = ns.ShortSpec(m.spec) end
          if (m.ilvl or 0) > 0 then parts[#parts + 1] = ("%s %d"):format(ITEM_LEVEL_ABBR, m.ilvl) end
          row.right:SetText(table.concat(parts, ", "))
          row:Show()
          y = y - PLAYER_H - ROW_SPACING
        end
        if #members < ns.PARTY_SIZE then
          local openRow = AcquireDetailRow("note")
          openRow:ClearAllPoints()
          openRow:SetPoint("TOPLEFT", 20, y)
          openRow:SetPoint("TOPRIGHT", 0, y)
          local openCount = ns.PARTY_SIZE - #members
          openRow.text:SetText(("%d open player |4slot:slots; in Party %d."):format(openCount, k))
          openRow:Show()
          y = y - PLAYER_H - ROW_SPACING
        end
      else
        local openRow = AcquireDetailRow("note")
        openRow:ClearAllPoints()
        openRow:SetPoint("TOPLEFT", 20, y)
        openRow:SetPoint("TOPRIGHT", 0, y)
        openRow.text:SetText("Open party slot. Party leaders can click Join Party.")
        openRow:Show()
        y = y - PLAYER_H - ROW_SPACING
      end
    end
  end

  for kind, pool in pairs(detailPools) do
    for i = detailUsed[kind] + 1, #pool do pool[i]:Hide() end
  end
  body.scroll.content:SetHeight(math.max(1, -y))

  -- Action buttons at bottom of inspector
  local isCurrent = ns.session and ns.session.id == entry.id
  if isCurrent then
    body.partyBtn:Hide()
    body.applyNote:Hide()
    body.applyBtn:SetText("Open Session")
    body.applyBtn:Enable()
    body.applyBtn:SetScript("OnClick", function() ns.SelectTab(2) end)
  else
    local hasPartySlot = (entry.partyCount or 0) < entry.maxParties
    local showParty = hasPartySlot and canLeadParty
    body.partyBtn:SetShown(showParty)
    body.partyBtn:SetEnabled(showParty)
    body.partyBtn:SetScript("OnClick", function()
      ns.JoinSessionById(entry.id, true, strtrim(body.applyNote:GetText() or ""))
    end)

    body.applyNote:Show()
    body.applyNote:ClearAllPoints()
    body.applyNote:SetPoint("LEFT", body, "BOTTOMLEFT", PADDING + 5, ROW / 2)
    body.applyNote:SetPoint("RIGHT", showParty and body.partyBtn or body.applyBtn, "LEFT", -GAP, 0)

    body.applyBtn:SetText(full and "Join Waitlist" or "Apply")
    body.applyBtn:Enable()
    body.applyBtn:SetScript("OnClick", function()
      local note = strtrim(body.applyNote:GetText() or "")
      body.applyNote:SetText("")
      body.applyNote:ClearFocus()
      ns.ApplyToSession(entry.id, full and "waitlist" or "apply", note)
    end)
  end
end

local function RefreshSessionsPane()
  local list = {}
  for _, e in pairs(ns.directory) do
    list[#list + 1] = e
  end
  table.sort(list, function(a, b)
    if (a.isSelf == true) ~= (b.isSelf == true) then return a.isSelf == true end
    return a.id < b.id
  end)

  if #list == 0 then
    selectedSessionId = nil
  elseif not (selectedSessionId and ns.directory[selectedSessionId]) then
    selectedSessionId = list[1].id
    ns.RequestSessionDetails(selectedSessionId)
  end

  sessionsPane.listTitle:SetText(#list > 0 and ("Ongoing Sessions (%d)"):format(#list) or "Ongoing Sessions")
  sessionsPane.empty:SetShown(#list == 0)

  local y = -2
  local canLeadParty = (not ns.group.InRaid()) and (not ns.group.InGroup() or ns.group.IsLeader())
  for i, e in ipairs(list) do
    local row = AcquireSessionRow(i)
    row.entry = e
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", 0, y)
    row:SetPoint("TOPRIGHT", 0, y)

    local selected = (e.id == selectedSessionId)
    row.line:SetAlpha(selected and 0.20 or 0)

    row.top:SetText(("%s, %dx5"):format(e.bg or BATTLEGROUND, e.maxParties))
    row.right:SetText(StatusLabel(e.status))

    local maxPlayers = e.maxParties * ns.PARTY_SIZE
    local waitStr = (e.waitCount or 0) > 0 and (", %d wait"):format(e.waitCount) or ""
    row.bottom:SetText(("%d/%d players%s"):format(e.playerCount or 0, maxPlayers, waitStr))
    row.bottomRight:SetText(("%s%d %s%d %s%d"):format(
      ns.RoleIconMarkup("TANK", 12), e.tanks or 0,
      ns.RoleIconMarkup("HEALER", 12), e.healers or 0,
      ns.RoleIconMarkup("DAMAGER", 12), e.dps or 0))

    row:Show()
    y = y - SESSION_ROW_H - ROW_SPACING
  end
  for i = #list + 1, #sessionRows do sessionRows[i]:Hide() end
  sessionsPane.scroll.content:SetHeight(math.max(1, -y))

  RefreshSelectedSessionDetail(selectedSessionId and ns.directory[selectedSessionId] or nil, canLeadParty)

  sessionsPane.roleDD:GenerateMenu()
  lobbyBar.bg:GenerateMenu()
  lobbyBar.setup:GenerateMenu()
  lobbyBar.priv:SetChecked(ns.form.private == true)
end

-- Tab 2: Active Session Pane (2x5 or 3x5 Party Columns + Applicants & Waiting List) ------------------------------

local partyCols = {}
local colDividers = {}
local waitRows = {}
local sessionBar = {}

local function OpenPlayerContextMenu(owner, member, slot)
  MenuUtil.CreateContextMenu(owner, function(_, root)
    root:CreateTitle(ns.Display(member.name))
    root:CreateButton("Copy Check PvP Link", function() ShowCheckPvP(member.name) end)
    if ns.IsPartyLeaderInSession() and member.name ~= ns.me then
      root:CreateDivider()
      local btn = root:CreateButton("Remove from Party", function() ns.KickFromParty(member.name, slot) end)
      btn:SetTooltip(function(tooltip)
        GameTooltip_SetTitle(tooltip, "Remove from Party")
        GameTooltip_AddNormalLine(tooltip, slot == ns.session.mySlot
          and "Removes this player from your party."
          or "Asks that party's leader to remove this player.")
      end)
    end
  end)
end

local function CreatePartyColumn(parent, slot)
  local col = CreateFrame("Frame", nil, parent)
  col.slot = slot

  -- Native Blizzard Statistics-style header bar (design.md Collapsible header):
  -- locked ADD highlight + native radial tick mark when selected as the invite target.
  local hdr = CreateFrame("Button", nil, col)
  hdr:SetHeight(HEADER_H)
  hdr:SetPoint("TOPLEFT", PADDING, 0)
  hdr:SetPoint("TOPRIGHT", -PADDING, 0)
  local bg = hdr:CreateTexture(nil, "BACKGROUND")
  bg:SetAtlas("common-button-list-collapseExpand")
  bg:SetAllPoints()
  local hl = hdr:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAtlas("common-button-list-collapseExpand")
  hl:SetAllPoints()
  hl:SetBlendMode("ADD")
  hl:SetAlpha(0.3)
  hdr.selected = hdr:CreateTexture(nil, "BORDER")
  hdr.selected:SetAtlas("common-button-list-collapseExpand")
  hdr.selected:SetAllPoints()
  hdr.selected:SetBlendMode("ADD")
  hdr.selected:SetAlpha(0.3)
  hdr.selected:Hide()

  hdr.count = CreateText(hdr, GameFontHighlight)
  hdr.count:SetPoint("RIGHT", -8, 0)
  hdr.count:SetJustifyH("RIGHT")

  hdr.targetTick = hdr:CreateTexture(nil, "ARTWORK")
  hdr.targetTick:SetAtlas("common-dropdown-icon-radialtick-yellow")
  hdr.targetTick:SetSize(16, 16)
  hdr.targetTick:SetPoint("RIGHT", hdr.count, "LEFT", -4, 0)
  hdr.targetTick:Hide()

  hdr.title = CreateText(hdr, GameFontNormal)
  hdr.title:SetPoint("LEFT", 10, 0)
  hdr.title:SetPoint("RIGHT", hdr.targetTick, "LEFT", -4, 0)
  hdr.title:SetWordWrap(false)

  hdr:SetScript("OnMouseDown", function(self) self.title:AdjustPointsOffset(1, -1) end)
  hdr:SetScript("OnMouseUp", function(self) self.title:AdjustPointsOffset(-1, 1) end)
  hdr:SetScript("OnClick", function()
    local S = ns.session
    if not (S and ns.IsPartyLeaderInSession()) then return end
    PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
    S.addTarget = (S.addTarget == slot) and 0 or slot
    ns.Refresh()
  end)
  HookTooltip(hdr, function(tooltip)
    GameTooltip_SetTitle(tooltip, ("Party %d"):format(slot))
    GameTooltip_AddNormalLine(tooltip, "Sets this party as the target when inviting players. Click again for Auto.")
  end)
  col.hdr = hdr

  -- Status strip under header: battlemaster / queue timing on left, NTP sync on right
  col.syncText = CreateText(col, GameFontDisable)
  col.syncText:SetPoint("TOPRIGHT", hdr, "BOTTOMRIGHT", -4, -4)
  col.syncText:SetJustifyH("RIGHT")

  col.statusText = CreateText(col, GameFontDisable)
  col.statusText:SetPoint("TOPLEFT", hdr, "BOTTOMLEFT", 4, -4)
  col.statusText:SetPoint("TOPRIGHT", col.syncText, "TOPLEFT", -GAP, 0)
  col.statusText:SetWordWrap(false)

  -- 5 fixed player rows
  col.rows = {}
  for i = 1, ns.PARTY_SIZE do
    local r = CreateFrame("Button", nil, col)
    r:SetHeight(PLAYER_H)
    local rowY = -(HEADER_H + 22 + (i - 1) * (PLAYER_H + PLAYER_GAP))
    r:SetPoint("TOPLEFT", PADDING, rowY)
    r:SetPoint("TOPRIGHT", -PADDING, rowY)
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    r.line = CreateHoverLine(r)

    r.roleIcon = r:CreateTexture(nil, "ARTWORK")
    r.roleIcon:SetSize(16, 16)
    r.roleIcon:SetPoint("LEFT", 2, 0)

    r.classIcon = r:CreateTexture(nil, "ARTWORK")
    r.classIcon:SetSize(16, 16)
    r.classIcon:SetPoint("LEFT", r.roleIcon, "RIGHT", 4, 0)

    r.badge = CreateText(r, GameFontDisable)
    r.badge:SetPoint("RIGHT", -4, 0)
    r.badge:SetJustifyH("RIGHT")

    r.spec = CreateText(r, GameFontDisable)
    r.spec:SetPoint("RIGHT", r.badge, "LEFT", -GAP, 0)
    r.spec:SetJustifyH("RIGHT")

    r.name = CreateText(r, GameFontHighlight)
    r.name:SetPoint("LEFT", r.classIcon, "RIGHT", 4, 0)
    r.name:SetPoint("RIGHT", r.spec, "LEFT", -4, 0)
    r.name:SetWordWrap(false)

    r:SetScript("OnClick", function(self, btn)
      if not self.member then return end
      if btn == "RightButton" then
        OpenPlayerContextMenu(self, self.member, slot)
      else
        ShowCheckPvP(self.member.name)
      end
    end)
    r:SetScript("OnEnter", function(self)
      if not self.member then return end
      self.line:SetAlpha(0.10)
      local m = self.member
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip_SetTitle(GameTooltip, ns.Display(m.name))
      local clsSpec = (m.spec ~= "" and (m.spec .. " ") or "") .. ns.ClassName(m.class)
      GameTooltip_AddColoredDoubleLine(GameTooltip, "Spec and Role",
        ("%s (%s)"):format(clsSpec, ns.ROLE_NAMES[m.role] or m.role), NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
      if (m.level or 0) > 0 then
        local facts = ("%s %d"):format(LEVEL, m.level)
        if (m.ilvl or 0) > 0 then facts = facts .. (", %s %d"):format(ITEM_LEVEL_ABBR, m.ilvl) end
        if (m.rank or 0) > 0 then facts = facts .. (", Rank %d"):format(m.rank) end
        GameTooltip_AddNormalLine(GameTooltip, facts)
      end
      if m.deserterUntil and m.deserterUntil > GetTime() then
        GameTooltip_AddErrorLine(GameTooltip, ("Deserter: %d min left."):format(math.ceil((m.deserterUntil - GetTime()) / 60)))
      end
      GameTooltip_AddInstructionLine(GameTooltip, "Left-click to copy Check PvP link. Right-click for options.")
      GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function(self)
      self.line:SetAlpha(0)
      GameTooltip_Hide()
    end)

    col.rows[i] = r
  end

  return col
end

local function BuildActivePane(win, parent)
  local pane = CreateFrame("Frame", nil, parent)
  pane:SetAllPoints()

  -- Top session info strip (y = -16, height 24)
  pane.idText = CreateText(pane, GameFontNormal)
  pane.idText:SetPoint("TOPLEFT", PADDING, -PADDING - 6)

  pane.copyIdBtn = CreateButton(pane, "Copy ID", 80)
  pane.copyIdBtn:SetPoint("LEFT", pane.idText, "RIGHT", GAP, 0)
  pane.copyIdBtn:SetScript("OnClick", ShowCopySessionId)
  HookTooltip(pane.copyIdBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Copy Session ID")
    GameTooltip_AddNormalLine(tooltip, "Opens a box to copy the session ID and share it with other party leaders.")
  end)

  pane.shareChatBtn = CreateButton(pane, "Share Chat", 96)
  pane.shareChatBtn:SetPoint("LEFT", pane.copyIdBtn, "RIGHT", GAP, 0)
  pane.shareChatBtn:SetScript("OnClick", function()
    if ns.sessionChannelFull and ns.session then
      ns.JoinSessionChannel(ns.session.id)
    else
      ns.ShareChannelToParty()
    end
  end)
  HookTooltip(pane.shareChatBtn, function(tooltip)
    if ns.sessionChannelFull then
      GameTooltip_SetTitle(tooltip, "Rejoin Session Chat")
      GameTooltip_AddErrorLine(tooltip, "You have 10 chat channels open, so the session channel could not join.")
      GameTooltip_AddNormalLine(tooltip, "Leave an unused channel with /leave <name>, then click here to join the session channel.")
    else
      GameTooltip_SetTitle(tooltip, "Share Session Chat")
      GameTooltip_AddNormalLine(tooltip, "Posts the /join command for this session's chat channel in your party chat for players without the addon.")
    end
  end)

  pane.syncBtn = CreateButton(pane, "Sync", 64)
  pane.syncBtn:SetPoint("LEFT", pane.shareChatBtn, "RIGHT", GAP, 0)
  pane.syncBtn:SetScript("OnClick", function()
    ns.CalibratePeers(3)
    UIErrorsFrame:AddMessage("Calibrating peer clocks.", GREEN_FONT_COLOR:GetRGBA())
  end)
  HookTooltip(pane.syncBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Sync Clocks")
    GameTooltip_AddNormalLine(tooltip, "Runs a fresh 3-packet direct whisper clock check against all partner leaders.")
  end)

  pane.roleDD = CreateDropdown(pane, 112)
  pane.roleDD:SetPoint("TOPRIGHT", -PADDING, -PADDING)
  SetupRoleDropdown(pane.roleDD)
  HookTooltip(pane.roleDD, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Your Role")
    GameTooltip_AddNormalLine(tooltip, "Updates your role icon on the party cards.")
  end)

  pane.compFrame = CreateFrame("Frame", nil, pane)
  pane.compFrame:EnableMouse(true)
  pane.compFrame:SetHeight(ROW)
  pane.compFrame:SetPoint("RIGHT", pane.roleDD, "LEFT", -GAP, 0)
  pane.compFrame:SetWidth(168)
  pane.compText = CreateText(pane.compFrame, GameFontHighlight)
  pane.compText:SetAllPoints()
  pane.compText:SetJustifyH("RIGHT")
  HookTooltip(pane.compFrame, function(tooltip)
    local S = ns.session
    if not S then return end
    GameTooltip_SetTitle(tooltip, "Session Composition")
    local summary = ns.SessionSpecSummary(S)
    GameTooltip_AddNormalLine(tooltip, summary ~= "" and summary or "No players yet.")
    if ns.lastAttempt and ns.lastAttempt.text then
      GameTooltip_AddColoredDoubleLine(tooltip, "Last queue", ns.lastAttempt.verdict:upper(), NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
      GameTooltip_AddNormalLine(tooltip, ns.lastAttempt.text)
    end
  end)

  -- Second line: verdict / countdown / spec summary OR pending kick confirmation (y = -48, height 20)
  pane.bannerText = CreateText(pane, GameFontHighlight)
  pane.bannerText:SetPoint("TOPLEFT", PADDING, -48)
  pane.bannerText:SetPoint("TOPRIGHT", -PADDING, -48)
  pane.bannerText:SetWordWrap(false)

  pane.kickAccept = CreateButton(pane, "Remove", 96, ROW)
  pane.kickAccept:SetPoint("TOPRIGHT", -(PADDING + 96 + GAP), -44)
  pane.kickAccept:SetScript("OnClick", function() ns.ConfirmPendingKick() end)
  pane.kickAccept:Hide()

  pane.kickDismiss = CreateButton(pane, "Ignore", 96, ROW)
  pane.kickDismiss:SetPoint("TOPRIGHT", -PADDING, -44)
  pane.kickDismiss:SetScript("OnClick", function() ns.DismissPendingKick() end)
  pane.kickDismiss:Hide()

  local topDiv = CreateHorizontalDivider(pane)
  topDiv:SetPoint("TOPLEFT", PADDING, -70)
  topDiv:SetPoint("TOPRIGHT", -PADDING, -70)

  -- 3 Party Columns (2 visible in 2x5 mode, 3 visible in 3x5 mode)
  for k = 1, 3 do
    partyCols[k] = CreatePartyColumn(pane, k)
  end
  for k = 1, 2 do
    colDividers[k] = CreateVerticalDivider(pane)
  end

  -- Divider between party grid and Applicants & Waiting List
  local midDiv = CreateHorizontalDivider(pane)
  midDiv:SetPoint("TOPLEFT", PADDING, PARTY_TOP - PARTY_H - 4)
  midDiv:SetPoint("TOPRIGHT", -PADDING, PARTY_TOP - PARTY_H - 4)

  local wlTop = PARTY_TOP - PARTY_H - 12
  pane.wlTitle = CreateText(pane, GameFontNormal)
  pane.wlTitle:SetPoint("TOPLEFT", PADDING, wlTop)
  pane.wlTitle:SetText("Applicants and Waiting List")

  pane.wlHint = CreateText(pane, GameFontDisable)
  pane.wlHint:SetPoint("TOPRIGHT", -PADDING, wlTop)
  pane.wlHint:SetJustifyH("RIGHT")

  local wlScroll = CreateFrame("ScrollFrame", nil, pane, "ScrollFrameTemplate")
  wlScroll:SetPoint("TOPLEFT", PADDING, wlTop - 20)
  wlScroll:SetPoint("BOTTOMRIGHT", -(PADDING + GUTTER), PADDING)
  wlScroll.ScrollBar:SetHideIfUnscrollable(true)
  wlScroll.content = CreateFrame("Frame", nil, wlScroll)
  wlScroll.content:SetSize(CONTENT_W - GUTTER, 1)
  wlScroll:SetScrollChild(wlScroll.content)
  pane.wlScroll = wlScroll

  pane.wlEmpty = CreateText(pane, GameFontDisable)
  pane.wlEmpty:SetPoint("LEFT", wlScroll, "LEFT", 0, 0)
  pane.wlEmpty:SetPoint("RIGHT", wlScroll, "RIGHT", 0, 0)
  pane.wlEmpty:SetJustifyH("CENTER")
  pane.wlEmpty:SetText("No applicants or players on the waiting list.")

  -- Empty state when Active Session tab is clicked with no session yet
  pane.noSession = CreateText(pane, GameFontDisable)
  pane.noSession:SetPoint("LEFT", PADDING, 16)
  pane.noSession:SetPoint("RIGHT", -PADDING, 16)
  pane.noSession:SetJustifyH("CENTER")
  pane.noSession:SetText("You are not in an active session yet.")

  pane.browseBtn = CreateButton(pane, "Browse Ongoing Sessions", 192)
  pane.browseBtn:SetPoint("TOP", pane.noSession, "BOTTOM", 0, -PADDING)
  pane.browseBtn:SetScript("OnClick", function() ns.SelectTab(1) end)

  -- Bottom bar controls for Active Session (Tab 2)
  sessionBar.leave = CreateButton(win, "Leave Session", 128)
  sessionBar.leave:SetPoint("BOTTOMLEFT", LEFT_EDGE, BAR_BORDER + GAP)
  sessionBar.leave:SetScript("OnClick", function()
    ns.LeaveSession()
  end)
  HookTooltip(sessionBar.leave, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Leave Session")
    GameTooltip_AddNormalLine(tooltip, "Leaves this session and its session chat channel. Your WoW party stays intact.")
  end)

  sessionBar.queue = CreateButton(win, "Start Queue", 128)
  sessionBar.queue:SetPoint("BOTTOMRIGHT", RIGHT_EDGE, BAR_BORDER + GAP)
  sessionBar.queue:SetScript("OnClick", function()
    if ns.attempt and not ns.attempt.fired then
      ns.AbortCountdown("Countdown cancelled.")
    else
      ns.StartSyncedQueue()
    end
  end)
  HookTooltip(sessionBar.queue, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, self:GetText())
    if ns.attempt and not ns.attempt.fired then
      GameTooltip_AddNormalLine(tooltip, "Cancels the synchronized countdown for every party.")
    else
      GameTooltip_AddNormalLine(tooltip, "Calibrates peer clocks over direct whisper, counts down, and queues every party at the same millisecond.")
      local blocker = ns.QueueBlocker()
      if blocker then GameTooltip_AddErrorLine(tooltip, blocker) end
    end
  end)

  sessionBar.ready = CreateButton(win, READY_CHECK, 112)
  sessionBar.ready:SetPoint("RIGHT", sessionBar.queue, "LEFT", -GAP, 0)
  sessionBar.ready:SetScript("OnClick", function() ns.StartReadyCheck() end)
  HookTooltip(sessionBar.ready, function(tooltip)
    GameTooltip_SetTitle(tooltip, READY_CHECK)
    GameTooltip_AddNormalLine(tooltip, "Starts a ready check in your party and prompts the other party leaders to start theirs.")
  end)

  sessionBar.addBox = CreateHintBox(win, "Add player name", 160)
  sessionBar.addBox:SetPoint("LEFT", sessionBar.leave, "RIGHT", GAP + 5, 0)

  sessionBar.targetDD = CreateDropdown(win, 96)
  sessionBar.targetDD:SetPoint("LEFT", sessionBar.addBox, "RIGHT", GAP, 0)
  sessionBar.targetDD:SetupMenu(function(_, root)
    local S = ns.session
    if not S then return end
    root:CreateRadio("Auto", function() return (S.addTarget or 0) == 0 end, function() S.addTarget = 0; ns.Refresh() end)
    for k = 1, S.maxParties do
      root:CreateRadio(("Party %d"):format(k), function() return S.addTarget == k end, function() S.addTarget = k; ns.Refresh() end)
    end
  end)
  HookTooltip(sessionBar.targetDD, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Target Party")
    GameTooltip_AddNormalLine(tooltip, "Choose which party receives invited players. Auto fills your own party first, then overflows.")
  end)

  sessionBar.addBtn = CreateButton(win, ADD, 64)
  sessionBar.addBtn:SetPoint("LEFT", sessionBar.targetDD, "RIGHT", GAP, 0)
  sessionBar.addBtn:Disable()
  local function SubmitAddPlayer()
    local raw = strtrim(sessionBar.addBox:GetText() or "")
    if raw == "" then return end
    for token in raw:gmatch("[^,;]+") do
      ns.InviteToSlot(token, ns.session and ns.session.addTarget or 0)
    end
    sessionBar.addBox:SetText("")
    sessionBar.addBox:ClearFocus()
  end
  sessionBar.addBtn:SetScript("OnClick", SubmitAddPlayer)
  sessionBar.addBox:SetScript("OnEnterPressed", SubmitAddPlayer)
  sessionBar.addBox:HookScript("OnTextChanged", function(self)
    sessionBar.addBtn:SetEnabled(strtrim(self:GetText() or "") ~= "")
  end)
  HookTooltip(sessionBar.addBtn, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, "Add Player")
    GameTooltip_AddNormalLine(tooltip, "Invites the typed player into the selected party or forwards the invite to that party's leader.")
    if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, "Type a player name first.") end
  end)

  -- For non-leaders: message box to chat across all parties in the session channel
  sessionBar.sayBox = CreateHintBox(win, "Message session chat (all parties)")
  sessionBar.sayBox:SetPoint("LEFT", sessionBar.leave, "RIGHT", GAP + 5, 0)
  sessionBar.sayBox:SetPoint("RIGHT", win, "BOTTOMRIGHT", RIGHT_EDGE, BAR_MIDDLE)
  sessionBar.sayBox:SetMaxBytes(200)
  sessionBar.sayBox:SetScript("OnEnterPressed", function(self)
    ns.BroadcastPartyMessage(self:GetText())
    self:SetText("")
    self:ClearFocus()
  end)

  return pane
end

local function OpenWaitlistContextMenu(owner, entry)
  local S = ns.session
  if not (S and entry) then return end
  MenuUtil.CreateContextMenu(owner, function(_, root)
    root:CreateTitle(ns.Display(entry.name))
    if ns.IsPartyLeaderInSession() then
      for k = 1, S.maxParties do
        local p = S.parties[k]
        local canInv = p and p.leader and #(p.members or {}) < ns.PARTY_SIZE
        local btn = root:CreateButton(("Invite to Party %d"):format(k), function()
          ns.InviteToSlot(entry.name, k)
        end)
        btn:SetEnabled(canInv == true)
        btn:SetTooltip(function(tooltip)
          GameTooltip_SetTitle(tooltip, ("Invite to Party %d"):format(k))
          if canInv then
            GameTooltip_AddNormalLine(tooltip, ("Invites %s into Party %d."):format(ns.Display(entry.name), k))
          else
            GameTooltip_AddErrorLine(tooltip, not (p and p.leader) and "This party slot has no leader yet." or "This party is full.")
          end
        end)
      end
      root:CreateDivider()
    end
    root:CreateButton("Copy Check PvP Link", function() ShowCheckPvP(entry.name) end)
    if ns.IsPartyLeaderInSession() then
      root:CreateButton("Remove from Waiting List", function() ns.RemoveFromWaitlist(entry.name) end)
    end
  end)
end

local function AcquireWaitRow(index)
  if waitRows[index] then return waitRows[index] end
  local r = CreateFrame("Button", nil, activePane.wlScroll.content)
  r:SetHeight(PLAYER_H)
  r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  r.line = CreateHoverLine(r)
  r:SetScript("OnEnter", function(self)
    self.line:SetAlpha(0.10)
    if not self.entry then return end
    local w = self.entry
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip_SetTitle(GameTooltip, ns.Display(w.name))
    GameTooltip_AddNormalLine(GameTooltip, ("%s %s (%s)"):format(w.spec ~= "" and w.spec or "", ns.ClassName(w.class), ns.ROLE_NAMES[w.role] or w.role))
    if w.note and w.note ~= "" then GameTooltip_AddNormalLine(GameTooltip, w.note) end
    GameTooltip_AddInstructionLine(GameTooltip, "Left-click to copy Check PvP link. Right-click to pick a party.")
    GameTooltip:Show()
  end)
  r:SetScript("OnLeave", function(self)
    self.line:SetAlpha(0)
    GameTooltip_Hide()
  end)
  r:SetScript("OnClick", function(self, btn)
    if not self.entry then return end
    if btn == "RightButton" then
      OpenWaitlistContextMenu(self, self.entry)
    else
      ShowCheckPvP(self.entry.name)
    end
  end)

  r.roleIcon = r:CreateTexture(nil, "ARTWORK")
  r.roleIcon:SetSize(16, 16)
  r.roleIcon:SetPoint("LEFT", 2, 0)

  r.classIcon = r:CreateTexture(nil, "ARTWORK")
  r.classIcon:SetSize(16, 16)
  r.classIcon:SetPoint("LEFT", r.roleIcon, "RIGHT", 4, 0)

  r.removeBtn = CreateFrame("Button", nil, r, "UIPanelCloseButtonNoScripts")
  r.removeBtn:SetSize(PLAYER_H, PLAYER_H)
  r.removeBtn:SetPoint("RIGHT", 0, 0)
  HookTooltip(r.removeBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, REMOVE)
    GameTooltip_AddNormalLine(tooltip, "Removes this player from the waiting list.")
  end)

  r.inviteBtn = CreateButton(r, "Invite", 128, PLAYER_H)
  r.inviteBtn:SetPoint("RIGHT", r.removeBtn, "LEFT", -GAP, 0)
  HookTooltip(r.inviteBtn, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, self:GetText())
    GameTooltip_AddNormalLine(tooltip, "Invites this player into the selected party, or into the first party with room when set to Auto.")
    GameTooltip_AddInstructionLine(tooltip, "Right-click the row to choose a specific party.")
    if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, "All parties in this session are full.") end
  end)

  r.info = CreateText(r, GameFontDisable)
  r.info:SetPoint("RIGHT", r.inviteBtn, "LEFT", -GAP, 0)
  r.info:SetJustifyH("RIGHT")

  r.name = CreateText(r, GameFontHighlight)
  r.name:SetPoint("LEFT", r.classIcon, "RIGHT", 4, 0)
  r.name:SetPoint("RIGHT", r.info, "LEFT", -GAP, 0)
  r.name:SetWordWrap(false)

  waitRows[index] = r
  return r
end

local function PartyStatusText(S, slot, p)
  local go = ns.attempt
  if go and go.c[slot] then
    return GREEN_FONT_COLOR:WrapTextInColorCode(("Pop %+.2fs"):format(go.c[slot]))
  elseif go and go.q[slot] then
    return NORMAL_FONT_COLOR:WrapTextInColorCode(("Queued %+.0f ms"):format(go.q[slot] * 1000))
  elseif go and not go.fired and p and p.leader then
    if go.armed and go.armed[slot] then
      return GREEN_FONT_COLOR:WrapTextInColorCode("Armed")
    end
    return YELLOW_FONT_COLOR:WrapTextInColorCode("Confirming")
  end
  if not (p and p.leader) then return GRAY_FONT_COLOR:WrapTextInColorCode("Open party slot") end
  if p.inRaid then return RED_FONT_COLOR:WrapTextInColorCode("Still a raid") end
  local npc = (slot == S.mySlot) and select(1, ns.GetLocalBattlemaster()) or (p.bmNpc or "")
  local bg = (slot == S.mySlot) and select(2, ns.GetLocalBattlemaster()) or (p.bmBg or (npc ~= "" and ns.db.battlemasters[npc]) or "")
  if npc == "" then
    return GRAY_FONT_COLOR:WrapTextInColorCode("Not at battlemaster")
  elseif bg ~= "" and S.bg and bg ~= S.bg then
    return RED_FONT_COLOR:WrapTextInColorCode("Wrong battleground: " .. bg)
  elseif bg ~= "" then
    return GREEN_FONT_COLOR:WrapTextInColorCode("At " .. bg)
  else
    return GREEN_FONT_COLOR:WrapTextInColorCode("At battlemaster")
  end
end

local function FormatCheckItem(ok, label)
  local col = ok and GREEN_FONT_COLOR or RED_FONT_COLOR
  return (ok and OK_MARK or BAD_MARK) .. " " .. col:WrapTextInColorCode(label)
end

local function RefreshActivePane()
  local S = ns.session
  local hasSession = S ~= nil

  activePane.noSession:SetShown(not hasSession)
  activePane.browseBtn:SetShown(not hasSession)
  activePane.idText:SetShown(hasSession)
  activePane.copyIdBtn:SetShown(hasSession)
  activePane.shareChatBtn:SetShown(hasSession)
  activePane.syncBtn:SetShown(hasSession and ns.IsPartyLeaderInSession())
  activePane.roleDD:SetShown(hasSession)
  activePane.compFrame:SetShown(hasSession)
  activePane.bannerText:SetShown(hasSession)
  activePane.wlTitle:SetShown(hasSession)
  activePane.wlHint:SetShown(hasSession)
  activePane.wlScroll:SetShown(hasSession)
  activePane.wlEmpty:SetShown(false)
  activePane.kickAccept:Hide()
  activePane.kickDismiss:Hide()

  if not hasSession then
    for k = 1, 3 do partyCols[k]:Hide() end
    for k = 1, 2 do colDividers[k]:Hide() end
    return
  end

  activePane.shareChatBtn:SetText(ns.sessionChannelFull and "Rejoin Chat" or "Share Chat")

  local pCnt, plyrCnt, t, h, d = ns.SessionCounts(S)
  activePane.idText:SetText(("%s (%dx5)"):format(S.id, S.maxParties))
  activePane.compText:SetText(("%s %d  %s %d  %s %d   (%d/%d)"):format(
    ns.RoleIconMarkup("TANK", 14), t,
    ns.RoleIconMarkup("HEALER", 14), h,
    ns.RoleIconMarkup("DAMAGER", 14), d,
    plyrCnt, S.maxParties * ns.PARTY_SIZE))
  activePane.roleDD:GenerateMenu()

  -- Banner: pending kick OR in BG OR verdict/countdown OR live Pre-Flight Readiness Checklist
  local kick = ns.GetPendingKick()
  local go = ns.attempt
  if kick then
    activePane.bannerText:SetText(YELLOW_FONT_COLOR:WrapTextInColorCode(("%s asks to remove %s from Party %d."):format(
      ns.Display(kick.from), ns.Display(kick.target), S.mySlot or 1)))
    activePane.kickAccept:Show()
    activePane.kickDismiss:Show()
  elseif S.inBattle then
    activePane.bannerText:SetText(GREEN_FONT_COLOR:WrapTextInColorCode(S.insideSummary or "In battleground. Counting who made it in."))
  elseif go and go.text then
    local col = go.verdict == "yes" and GREEN_FONT_COLOR or go.verdict == "no" and RED_FONT_COLOR
      or go.verdict == "queued" and NORMAL_FONT_COLOR or YELLOW_FONT_COLOR
    activePane.bannerText:SetText(col:WrapTextInColorCode(go.text))
  elseif go and not go.fired then
    local left = math.max(1, math.ceil(go.localTarget - GetTimePreciseSec()))
    local armedN, totalN = 0, 0
    for k = 1, S.maxParties do
      if S.parties[k] and S.parties[k].leader then
        totalN = totalN + 1
        if go.armed and go.armed[k] then armedN = armedN + 1 end
      end
    end
    activePane.bannerText:SetText(NORMAL_FONT_COLOR:WrapTextInColorCode(("Queueing in %d seconds. %d of %d parties armed. Keep the battlemaster open."):format(
      left, armedN, totalN)))
  else
    local chk = ns.GetReadinessChecks()
    if chk then
      local line = table.concat({
        FormatCheckItem(chk.partiesOk, chk.partiesLabel),
        FormatCheckItem(chk.clocksOk, chk.clocksLabel),
        FormatCheckItem(chk.bmOk, chk.bmLabel),
        FormatCheckItem(chk.healthOk, chk.healthLabel),
      }, "     ")
      activePane.bannerText:SetText(line)
    else
      activePane.bannerText:SetText("Waiting for players.")
    end
  end

  -- Layout 2 equal columns (2x5) or 3 equal columns (3x5) with vertical dividers in the 8 px gaps
  local nCols = S.maxParties
  local colW = (nCols == 2) and COL_W_2 or COL_W_3
  local now = GetTime()

  for k = 1, 3 do
    local col = partyCols[k]
    if k <= nCols then
      local x = (k - 1) * (colW + GAP)
      col:ClearAllPoints()
      col:SetPoint("TOPLEFT", x, PARTY_TOP)
      col:SetSize(colW, PARTY_H)
      col:Show()

      local p = S.parties[k]
      local members = p and p.members or {}
      local isTarget = (S.addTarget == k)
      col.hdr.selected:SetShown(isTarget)
      col.hdr.targetTick:SetShown(isTarget)
      if p and p.leader then
        local ldrClass = members[1] and members[1].class or nil
        col.hdr.title:SetText(("Party %d: %s"):format(k, ns.ClassColored(ldrClass, ns.Display(p.leader))))
        local countCol = #members >= ns.PARTY_SIZE and GREEN_FONT_COLOR or HIGHLIGHT_FONT_COLOR
        col.hdr.count:SetText(countCol:WrapTextInColorCode(("%d/%d"):format(#members, ns.PARTY_SIZE)))
        col.syncText:SetText(ns.PeerSyncLabel(p.leader))
      else
        col.hdr.title:SetText(GRAY_FONT_COLOR:WrapTextInColorCode(("Party %d: Open"):format(k)))
        col.hdr.count:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("0/5"))
        col.syncText:SetText("")
      end
      col.statusText:SetText(PartyStatusText(S, k, p))

      for i = 1, ns.PARTY_SIZE do
        local r = col.rows[i]
        local m = members[i]
        r.member = m
        if m then
          r.roleIcon:SetAtlas(ns.RoleIconAtlas(m.role))
          r.roleIcon:Show()
          local rcAtlas = m.ready and READY_MARKS[m.ready]
          local clsAtlas = rcAtlas or ns.ClassIconAtlas(m.class)
          if clsAtlas then
            r.classIcon:SetAtlas(clsAtlas)
            r.classIcon:Show()
          else
            r.classIcon:Hide()
          end
          local disp = ns.Display(m.name)
          local colored = m.online == false and GRAY_FONT_COLOR:WrapTextInColorCode(disp) or ns.ClassColored(m.class, disp)
          r.name:SetText(i == 1 and (colored .. LEADER_CROWN) or colored)
          r.spec:SetText(ns.ShortSpec(m.spec))
          if m.deserterUntil and m.deserterUntil > now then
            r.badge:SetText(RED_FONT_COLOR:WrapTextInColorCode("Deserter"))
          elseif m.online == false then
            r.badge:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("Offline"))
          elseif m.afk then
            r.badge:SetText(YELLOW_FONT_COLOR:WrapTextInColorCode("AFK"))
          elseif (m.ilvl or 0) > 0 then
            r.badge:SetText(GRAY_FONT_COLOR:WrapTextInColorCode(tostring(m.ilvl)))
          else
            r.badge:SetText("")
          end
        else
          r.roleIcon:Hide()
          r.classIcon:Hide()
          r.spec:SetText("")
          r.badge:SetText("")
          if i == 1 and not (p and p.leader) then
            r.name:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("Share session ID for a party leader"))
          else
            r.name:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("Open slot"))
          end
        end
      end
    else
      col:Hide()
    end
  end

  for k = 1, 2 do
    local div = colDividers[k]
    if k < nCols then
      local dx = k * colW + (k - 1) * GAP + (GAP / 2) - 1
      div:ClearAllPoints()
      div:SetPoint("TOPLEFT", dx, PARTY_TOP)
      div:SetHeight(PARTY_H)
      div:Show()
    else
      div:Hide()
    end
  end

  -- Applicants & Waiting List
  local wl = S.waitlist or {}
  local isLeader = ns.IsPartyLeaderInSession()
  activePane.wlTitle:SetText(#wl > 0 and ("Applicants and Waiting List (%d)"):format(#wl) or "Applicants and Waiting List")
  activePane.wlEmpty:SetShown(#wl == 0)

  local myWaitPos
  for idx, w in ipairs(wl) do
    if w.name == ns.me then myWaitPos = idx; break end
  end
  if myWaitPos then
    activePane.wlHint:SetText(("You are number %d in line."):format(myWaitPos))
  elseif isLeader then
    activePane.wlHint:SetText("Click Invite or right-click a player to pick a party.")
  else
    activePane.wlHint:SetText("First come, first served.")
  end

  local wy = -2
  local targetSlot = S.addTarget or 0
  local hasAnyRoom = false
  for k = 1, nCols do
    local p = S.parties[k]
    if p and p.leader and #(p.members or {}) < ns.PARTY_SIZE then hasAnyRoom = true; break end
  end
  local inviteLabel = targetSlot > 0 and ("Invite Party %d"):format(targetSlot) or "Invite"
  local canInviteTarget = hasAnyRoom
  if targetSlot > 0 then
    local tp = S.parties[targetSlot]
    canInviteTarget = tp and tp.leader and #(tp.members or {}) < ns.PARTY_SIZE or false
  end

  for idx, w in ipairs(wl) do
    local r = AcquireWaitRow(idx)
    r.entry = w
    r:ClearAllPoints()
    r:SetPoint("TOPLEFT", 0, wy)
    r:SetPoint("TOPRIGHT", 0, wy)

    r.roleIcon:SetAtlas(ns.RoleIconAtlas(w.role))
    local clsAtlas = ns.ClassIconAtlas(w.class)
    if clsAtlas then r.classIcon:SetAtlas(clsAtlas); r.classIcon:Show() else r.classIcon:Hide() end

    local specStr = ns.ShortSpec(w.spec)
    local tag = specStr ~= "" and (", " .. specStr) or ""
    r.name:SetText(("%d. %s%s"):format(idx, ns.ClassColored(w.class, ns.Display(w.name)), tag))

    local waitedMin = math.floor((now - (w.since or now)) / 60)
    local infoParts = {}
    if (w.ilvl or 0) > 0 then infoParts[#infoParts + 1] = ("%s %d"):format(ITEM_LEVEL_ABBR, w.ilvl) end
    if (w.rank or 0) > 0 then infoParts[#infoParts + 1] = ("Rank %d"):format(w.rank) end
    infoParts[#infoParts + 1] = waitedMin > 0 and ("%d min"):format(waitedMin) or "Just now"
    if w.note and w.note ~= "" then infoParts[#infoParts + 1] = w.note end
    r.info:SetText(table.concat(infoParts, ", "))

    r.removeBtn:SetShown(isLeader or w.name == ns.me)
    r.removeBtn:SetScript("OnClick", function()
      if w.name == ns.me and not isLeader then
        ns.LeaveSession()
      else
        ns.RemoveFromWaitlist(w.name)
      end
    end)

    r.inviteBtn:SetShown(isLeader)
    if isLeader then
      r.inviteBtn:SetText(inviteLabel)
      r.inviteBtn:SetEnabled(canInviteTarget == true)
      r.inviteBtn:SetScript("OnClick", function() ns.InviteToSlot(w.name, targetSlot) end)
    end

    r:Show()
    wy = wy - PLAYER_H - ROW_SPACING
  end
  for i = #wl + 1, #waitRows do waitRows[i]:Hide() end
  activePane.wlScroll.content:SetHeight(math.max(1, -wy))
  sessionBar.targetDD:GenerateMenu()
end

-- Tab Switching & Bottom Bar Layout ------------------------------------------------------------------------------

local function UpdateBottomBar()
  local member = ns.member == true
  local onSessions = member and activeTab == 1
  local S = ns.session
  local onActive = member and activeTab == 2 and S ~= nil
  local isLeader = onActive and ns.IsPartyLeaderInSession()

  lobbyBar.bg:SetShown(onSessions)
  lobbyBar.setup:SetShown(onSessions)
  lobbyBar.priv:SetShown(onSessions)
  lobbyBar.note:SetShown(onSessions)
  lobbyBar.create:SetShown(onSessions)

  sessionBar.leave:SetShown(onActive)
  sessionBar.leave:SetText("Leave Session")

  sessionBar.addBox:SetShown(isLeader)
  sessionBar.targetDD:SetShown(isLeader)
  sessionBar.addBtn:SetShown(isLeader)
  sessionBar.ready:SetShown(isLeader)
  sessionBar.queue:SetShown(isLeader)
  sessionBar.sayBox:SetShown(onActive and not isLeader)
  joinPane.ask:SetShown(ns.member == false)
  joinPane.ask:SetEnabled(ns.CanAskAgain())

  if isLeader then
    local counting = ns.attempt and not ns.attempt.fired
    sessionBar.queue:SetText(counting and "Cancel Queue" or "Start Queue")
    sessionBar.queue:SetEnabled(counting or ns.QueueBlocker() == nil)
    sessionBar.ready:SetEnabled(not (S and S.inBattle))
  end
end

function ns.SelectTab(id)
  activeTab = id
  if not (window and sessionsPane and activePane) then return end
  PanelTemplates_SetTab(window, id)
  sessionsPane:SetShown(id == 1)
  activePane:SetShown(id == 2)
  ns.UpdateWindow()
end

function ns.UpdateWindow()
  if not (window and sessionsPane and activePane) then return end
  window:SetTitle(ns.title)

  -- Community gate: anyone outside the community sees only the join view.
  local member = ns.member == true
  tab1:SetShown(member)
  tab2:SetShown(member)
  sessionsPane:SetShown(member and activeTab == 1)
  activePane:SetShown(member and activeTab == 2)
  joinPane:SetShown(not member)
  if not member then
    atticStatus:SetText("")
    joinPane.text:SetText(ns.member == nil and "Loading your communities."
      or ns.db.asked and "Request sent. An officer whispers you an invite when they're online."
      or ("%s is for members of the %s community. Press Ask to Join, and an officer whispers you an invite.")
        :format(ns.title, ns.COMMUNITY))
    UpdateBottomBar()
    return
  end

  -- Attic right-side live channel / connection status
  local S = ns.session
  if S then
    local num = ns.GetSessionChannelNumber()
    if num > 0 then
      atticStatus:SetText(GREEN_FONT_COLOR:WrapTextInColorCode(("Session Chat: /%d %s"):format(num, S.channel)))
    elseif ns.sessionChannelFull then
      atticStatus:SetText(RED_FONT_COLOR:WrapTextInColorCode("Session Chat blocked (10/10 channels full)"))
    else
      atticStatus:SetText(NORMAL_FONT_COLOR:WrapTextInColorCode(("Session Chat: /join %s"):format(S.channel or "")))
    end
  elseif ns.lobbyReady then
    atticStatus:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("Connected to CPQ session directory"))
  else
    atticStatus:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("Connecting to CPQ channel..."))
  end

  if activeTab == 1 then
    RefreshSessionsPane()
  else
    RefreshActivePane()
  end
  UpdateBottomBar()
end

-- Join View (Community Gate) ------------------------------------------------------------------------------------

local function BuildJoinPane(win, parent)
  local pane = CreateFrame("Frame", nil, parent)
  pane:SetPoint("TOPLEFT", PADDING, -PADDING)
  pane:SetPoint("BOTTOMRIGHT", -PADDING, PADDING)

  pane.text = CreateText(pane)
  pane.text:SetPoint("BOTTOMLEFT", pane, "LEFT", 0, 2 * ROW)
  pane.text:SetPoint("BOTTOMRIGHT", pane, "RIGHT", 0, 2 * ROW)
  pane.text:SetJustifyH("CENTER")
  pane.text:SetSpacing(4)

  local discord = CreateEditBox(pane, 160)
  discord:SetPoint("TOP", pane.text, "BOTTOM", 0, -PADDING)
  discord:SetText(ns.DISCORD)
  discord:SetCursorPosition(0)
  discord:SetScript("OnTextChanged", function(self, userInput)
    if not userInput then return end
    self:SetText(ns.DISCORD)
    self:HighlightText()
  end)
  discord:SetScript("OnEnterPressed", EditBox_ClearFocus)
  discord:SetScript("OnEscapePressed", EditBox_ClearFocus)

  local hint = CreateText(pane, GameFontDisable)
  hint:SetPoint("TOP", discord, "BOTTOM", 0, -4)
  hint:SetText(("Discord. Click it, then press %s-C to copy."):format(COPY_KEY))

  pane.ask = CreateButton(win, "Ask to Join", 128)
  pane.ask:SetPoint("BOTTOMRIGHT", RIGHT_EDGE, BAR_BORDER + GAP)
  pane.ask:SetScript("OnClick", ns.AskToJoin)
  HookTooltip(pane.ask, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, "Ask to Join")
    GameTooltip_AddNormalLine(tooltip, "Asks the community's officers for an invite. It repeats at every login until you are in.")
    if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, "Request sent. You can ask again in a minute.") end
  end)
  return pane
end

-- Build Main Window ----------------------------------------------------------------------------------------------

local function BuildWindow()
  local frame = CreateFrame("Frame", "CleanPvPQueueFrame", UIParent, "ButtonFrameTemplate")
  frame:SetSize(WIDTH, HEIGHT)
  FrameTemplate_SetButtonBarHeight(frame, BAR_H)
  frame.Inset.Bg:Hide()
  frame.Inset.NineSlice:Hide()
  local bg = CreateFrame("Frame", nil, frame, "CollectionsBackgroundTemplate")
  bg:ClearAllPoints()
  bg:SetAllPoints(frame.Inset)
  for _, corner in ipairs(BACKGROUND_CORNERS) do bg[corner]:Hide() end
  frame:SetTitle(ns.title)
  frame:SetPortraitToAsset(ns.ICON)
  frame.onCloseCallback = function()
    frame:Hide()
    return false
  end
  MakeMovable(frame, "CleanPvPQueueFrame", "HIGH", ns.db.position)

  -- Top Tabs (Blizzard_MacroUI.xml:183-185: 51 in from left, -28 from top, chained 3 apart)
  tab1 = CreateFrame("Button", "CleanPvPQueueFrameTab1", frame, "PanelTopTabButtonTemplate")
  tab1:SetID(1)
  tab1:SetText("Sessions")
  tab1:SetPoint("TOPLEFT", 51, -28)
  tab1:SetScript("OnClick", function()
    PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB)
    ns.SelectTab(1)
  end)

  tab2 = CreateFrame("Button", "CleanPvPQueueFrameTab2", frame, "PanelTopTabButtonTemplate")
  tab2:SetID(2)
  tab2:SetText("Active Session")
  tab2:SetPoint("LEFT", tab1, "RIGHT", 3, 0)
  tab2:SetScript("OnClick", function()
    PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB)
    ns.SelectTab(2)
  end)

  PanelTemplates_SetNumTabs(frame, 2)
  PanelTemplates_TabResize(tab1, 0)
  PanelTemplates_TabResize(tab2, 0)

  atticStatus = CreateText(frame, GameFontHighlight)
  atticStatus:SetPoint("LEFT", tab2, "RIGHT", PADDING, 0)
  atticStatus:SetPoint("RIGHT", frame, "TOPRIGHT", RIGHT_EDGE, -44)
  atticStatus:SetJustifyH("RIGHT")
  atticStatus:SetWordWrap(false)

  sessionsPane = BuildSessionsPane(frame, frame.Inset)
  activePane = BuildActivePane(frame, frame.Inset)
  joinPane = BuildJoinPane(frame, frame.Inset)
  window, ns.window = frame, frame

  activeTab = ns.session and 2 or 1
  PanelTemplates_SetTab(frame, activeTab)
  sessionsPane:SetShown(activeTab == 1)
  activePane:SetShown(activeTab == 2)

  frame:SetScript("OnShow", ns.UpdateWindow)
end

function ns.Toggle()
  if not window then BuildWindow() end
  window:SetShown(not window:IsShown())
end

function ns.Open()
  if not window then BuildWindow() end
  window:Show()
  ns.UpdateWindow()
end
