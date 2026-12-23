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
local PARTY_TOP = -80
local PARTY_H = 176
local SECTION_H = 20 -- Window section heading (16) + divider + spacing
local PLAYER_H = 24
local PLAYER_GAP = 3 -- Blizzard Statistics list native spacing (design.md Lists)
local SESSION_ROW_H = 48
local ROW_SPACING = 3

local DIALOG_W, DIALOG_SIDE, DIALOG_TOP = 480, 24, 40
local CREATE_DIALOG_W, CREATE_DIALOG_H = 440, 376
local IS_MAC = IsMacClient()
local isCopyModifierDown = IS_MAC and IsMetaKeyDown or IsControlKeyDown
local COPY_KEY = IS_MAC and CMD_KEY_TEXT or CTRL_KEY_TEXT
local BACKGROUND_CORNERS = { "BGCornerTopLeft", "BGCornerTopRight", "BGCornerBottomLeft", "BGCornerBottomRight" }
local LEADER_CROWN = " " .. CreateAtlasMarkup("groupfinder-icon-leader", 14, 9, 0, 0) -- native atlas size (AtlasInfo.lua:17054)
local OK_MARK = CreateAtlasMarkup("common-icon-checkmark", 16, 16)
local BAD_MARK = CreateAtlasMarkup("common-icon-redx", 16, 16)
local READY_MARKS = { r = "UI-LFG-ReadyMark", n = "UI-LFG-DeclineMark", w = "UI-LFG-PendingMark" }

local window, atticStatus, tab1, tab2, tab3, activeTab
local sessionsPane, activePane, lfgPane, joinPane
local copyDialog, createDialog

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

local function CreateWhisperButton(parent, width)
  -- Taint-free whisper button (design.md Controls: Whisper button, verified on 1.60.1 build 71542).
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate, InlineHyperlinkFrameTemplate")
  b:SetSize(width or 72, ROW)
  b:SetText(WHISPER)
  b:SetScript("OnHyperlinkEnter", nil)
  b:SetScript("OnHyperlinkLeave", nil)
  b.link = b:CreateFontString(nil, "OVERLAY", "Game30Font")
  b.link:SetAllPoints()
  b.link:SetAlpha(0)
  b.SetTarget = function(self, name)
    self.targetName = name
    if name and name ~= "" then
      self.link:SetText(GetPlayerLink(name, WHISPER .. " " .. WHISPER .. " " .. WHISPER))
    else
      self.link:SetText("")
    end
  end
  HookTooltip(b, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, WHISPER)
    if self.targetName then
      GameTooltip_AddNormalLine(tooltip, ("Opens a whisper to %s."):format(ns.Display(self.targetName)))
    end
  end)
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

  -- Inset 5 px on both ends so InputBoxTemplate's left and right caps sit inside the content column.
  local box = CreateEditBox(dialog, DIALOG_W - 2 * DIALOG_SIDE - 10)
  box:SetPoint("TOPLEFT", DIALOG_SIDE + 5, -(DIALOG_TOP + 16 + GAP))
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
  HookTooltip(box, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Copy Text")
    GameTooltip_AddNormalLine(tooltip, ("Press %s-C to copy this value and close the dialog."):format(COPY_KEY))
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

-- New Session Dialog (native DialogBorderTemplate + UIRadialButtonTemplate per design.md) ------------------------

local function CreateRadio(parent, label)
  local radio = CreateFrame("CheckButton", nil, parent, "UIRadialButtonTemplate")
  radio.text:SetFontObject(GameFontHighlight)
  radio.text:ClearAllPoints()
  -- 3 px radio inset + 18 px art + 7 px gap = 28 px, matching CheckboxWithLabelTemplate label start.
  radio.text:SetPoint("LEFT", radio, "RIGHT", 7, 0)
  radio.text:SetText(label)
  local hitW = math.ceil(radio.text:GetStringWidth()) + 7
  radio:SetHitRectInsets(0, -hitW, -3, -3)
  return radio
end

local function BuildCreateDialog()
  local dialog = CreateFrame("Frame", "CleanPvPQueueNewSessionDialog", UIParent)
  dialog:SetSize(CREATE_DIALOG_W, CREATE_DIALOG_H)
  CreateFrame("Frame", nil, dialog, "DialogBorderTemplate")
  local header = CreateFrame("Frame", nil, dialog, "DialogHeaderTemplate")
  header:Setup("New Session")
  local close = CreateFrame("Button", nil, dialog, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -2, -2) -- Blizzard_Channels/Mainline/CreateChannelPopup.xml:73-75
  close:SetScript("OnClick", function() dialog:Hide() end)

  -- Section 1: Battleground (y = -40)
  local bgHeading = CreateText(dialog, GameFontNormal)
  bgHeading:SetPoint("TOPLEFT", DIALOG_SIDE, -DIALOG_TOP)
  bgHeading:SetText(BATTLEGROUND)

  local bgDD = CreateDropdown(dialog, 200)
  bgDD:SetPoint("TOPLEFT", DIALOG_SIDE, -(DIALOG_TOP + 16 + GAP))
  bgDD:SetDefaultText(BATTLEGROUND)
  bgDD:SetupMenu(function(_, root)
    for _, name in ipairs(ns.Battlegrounds()) do
      local radio = root:CreateRadio(name, function() return (ns.form.bg or ns.Battlegrounds()[1]) == name end, function()
        ns.form.bg = name
        bgDD:GenerateMenu()
      end)
      radio:SetTooltip(function(tooltip)
        GameTooltip_SetTitle(tooltip, name)
        GameTooltip_AddNormalLine(tooltip, "Sets this battleground for your new session.")
      end)
    end
  end)
  HookTooltip(bgDD, function(tooltip)
    GameTooltip_SetTitle(tooltip, BATTLEGROUND)
    GameTooltip_AddNormalLine(tooltip, "The battleground for your new session.")
  end)
  dialog.bgDD = bgDD

  -- Section 2: Session Setup (2 to 4 choices use UIRadialButtonTemplate per design.md)
  local setupHeading = CreateText(dialog, GameFontNormal)
  setupHeading:SetPoint("TOPLEFT", DIALOG_SIDE, -112)
  setupHeading:SetText("Session Setup")

  local r2 = CreateRadio(dialog, "2x5 (10)")
  r2:SetPoint("LEFT", dialog, "TOPLEFT", DIALOG_SIDE + 3, -148)
  local r3 = CreateRadio(dialog, "3x5 (15)")
  local r2Span = math.ceil((3 + 18 + 7 + r2.text:GetStringWidth() + PADDING) / 8) * 8
  r3:SetPoint("LEFT", dialog, "TOPLEFT", DIALOG_SIDE + r2Span + 3, -148)

  local function SyncRadios()
    r2:SetChecked(ns.form.maxParties == 2)
    r3:SetChecked(ns.form.maxParties == 3)
  end
  r2:SetScript("OnClick", function()
    PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
    ns.form.maxParties = 2
    SyncRadios()
  end)
  r3:SetScript("OnClick", function()
    PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
    ns.form.maxParties = 3
    SyncRadios()
  end)
  HookTooltip(r2, function(tooltip)
    GameTooltip_SetTitle(tooltip, "2x5 (10)")
    GameTooltip_AddNormalLine(tooltip, "Creates a two-party session for up to 10 players.")
  end)
  HookTooltip(r3, function(tooltip)
    GameTooltip_SetTitle(tooltip, "3x5 (15)")
    GameTooltip_AddNormalLine(tooltip, "Creates a three-party session for up to 15 players.")
  end)
  dialog.SyncRadios = SyncRadios

  -- Section 3: Visibility
  local visHeading = CreateText(dialog, GameFontNormal)
  visHeading:SetPoint("TOPLEFT", DIALOG_SIDE, -184)
  visHeading:SetText("Visibility")

  local priv = CreateFrame("CheckButton", nil, dialog, "CheckboxWithLabelTemplate")
  priv:SetSize(24, 24)
  priv:SetPoint("TOPLEFT", DIALOG_SIDE, -208)
  priv.Text:SetFontObject(GameFontHighlight)
  priv.Text:ClearAllPoints()
  priv.Text:SetPoint("LEFT", priv, "RIGHT", 4, 0)
  priv.Text:SetText("Private Session")
  local privW = math.ceil(priv.Text:GetStringWidth() + 4)
  priv:SetHitRectInsets(0, -privW, 0, 0)
  HookTooltip(priv, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Private Session")
    GameTooltip_AddNormalLine(tooltip, "Hides this session from Ongoing Sessions. Only players with the session ID can join.")
  end)
  dialog.priv = priv

  local lfmCb = CreateFrame("CheckButton", nil, dialog, "CheckboxWithLabelTemplate")
  lfmCb:SetSize(24, 24)
  local lfmX = DIALOG_SIDE + math.ceil((24 + privW + PADDING) / 8) * 8
  lfmCb:SetPoint("TOPLEFT", lfmX, -208)
  lfmCb.Text:SetFontObject(GameFontHighlight)
  lfmCb.Text:ClearAllPoints()
  lfmCb.Text:SetPoint("LEFT", lfmCb, "RIGHT", 4, 0)
  lfmCb.Text:SetText("Mark as LFM")
  lfmCb:SetHitRectInsets(0, -math.ceil(lfmCb.Text:GetStringWidth() + 4), 0, 0)
  lfmCb:SetScript("OnClick", function(self)
    ns.form.lfm = self:GetChecked() and true or false
  end)
  HookTooltip(lfmCb, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Mark as LFM")
    GameTooltip_AddNormalLine(tooltip, "Shows this session as looking for more players so others know they can apply.")
  end)
  dialog.lfmCb = lfmCb

  priv:SetScript("OnClick", function(self)
    ns.form.private = self:GetChecked() and true or false
    if ns.form.private then
      ns.form.lfm = false
      lfmCb:SetChecked(false)
    end
  end)

  -- Section 4: Note
  local noteHeading = CreateText(dialog, GameFontNormal)
  noteHeading:SetPoint("TOPLEFT", DIALOG_SIDE, -256)
  noteHeading:SetText(LABEL_NOTE)

  local noteBox = CreateHintBox(dialog, "Optional note (voice, min rank).", CREATE_DIALOG_W - 2 * DIALOG_SIDE - 10)
  noteBox:SetPoint("LEFT", dialog, "TOPLEFT", DIALOG_SIDE + 5, -292)
  noteBox:SetMaxLetters(40)
  noteBox:SetScript("OnEscapePressed", function() dialog:Hide() end)
  HookTooltip(noteBox, function(tooltip)
    GameTooltip_SetTitle(tooltip, LABEL_NOTE)
    GameTooltip_AddNormalLine(tooltip, "Shown on the Ongoing Sessions list.")
  end)
  dialog.noteBox = noteBox

  -- Bottom-right dialog buttons
  local createBtn = CreateButton(dialog, "Create", 96)
  createBtn:SetPoint("BOTTOMRIGHT", -DIALOG_SIDE, DIALOG_SIDE)
  local function Submit()
    ns.form.note = strtrim(noteBox:GetText() or "")
    dialog:Hide()
    ns.CreateSession({
      bg = ns.form.bg or ns.Battlegrounds()[1],
      maxParties = ns.form.maxParties,
      private = ns.form.private,
      lfm = ns.form.lfm,
      note = ns.form.note,
    })
  end
  createBtn:SetScript("OnClick", Submit)
  noteBox:SetScript("OnEnterPressed", Submit)
  HookTooltip(createBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Create")
    GameTooltip_AddNormalLine(tooltip, "Creates a new session with a shareable ID and session chat channel.")
  end)

  local cancelBtn = CreateButton(dialog, CANCEL, 96)
  cancelBtn:SetPoint("RIGHT", createBtn, "LEFT", -GAP, 0)
  cancelBtn:SetScript("OnClick", function() dialog:Hide() end)
  HookTooltip(cancelBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, CANCEL)
    GameTooltip_AddNormalLine(tooltip, "Closes this dialog without creating a session.")
  end)

  MakeMovable(dialog, "CleanPvPQueueNewSessionDialog", "DIALOG", { point = "CENTER", y = 40 })
  return dialog
end

local function ShowCreateDialog()
  createDialog = createDialog or BuildCreateDialog()
  createDialog.bgDD:GenerateMenu()
  createDialog.SyncRadios()
  createDialog.priv:SetChecked(ns.form.private == true)
  createDialog.lfmCb:SetChecked(ns.form.lfm ~= false)
  createDialog.noteBox:SetText(ns.form.note or "")
  createDialog:Show()
end

-- Role Dropdown Helper -------------------------------------------------------------------------------------------

local function SetupRoleDropdown(dropdown)
  dropdown:SetupMenu(function(_, root)
    root:CreateTitle(ROLE)
    for _, role in ipairs(ns.ROLES) do
      local label = ns.RoleIconMarkup(role, 16) .. " " .. ns.ROLE_NAMES[role]
      local radio = root:CreateRadio(label, function() return ns.GetMyRole() == role end, function()
        ns.SetMyRole(role)
      end)
      radio:SetTooltip(function(tooltip)
        GameTooltip_SetTitle(tooltip, ns.ROLE_NAMES[role])
        GameTooltip_AddNormalLine(tooltip, "Sets your displayed role icon for this specialization.")
      end)
    end
  end)
  dropdown:SetSelectionText(function()
    local r = ns.GetMyRole()
    return ns.RoleIconMarkup(r, 16) .. " " .. ns.ROLE_NAMES[r]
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

local function StatusLabel(status, isLfm)
  if status == "inbg" then return GRAY_FONT_COLOR:WrapTextInColorCode("In Battleground") end
  if status == "queued" then
    return isLfm and GREEN_FONT_COLOR:WrapTextInColorCode("LFM (In Queue)") or NORMAL_FONT_COLOR:WrapTextInColorCode("In Queue")
  end
  if status == "queueing" then return YELLOW_FONT_COLOR:WrapTextInColorCode("Queueing") end
  return isLfm and GREEN_FONT_COLOR:WrapTextInColorCode("LFM") or GRAY_FONT_COLOR:WrapTextInColorCode("Forming")
end

local function BuildSessionsPane(win, parent)
  local pane = CreateFrame("Frame", nil, parent)
  pane:SetAllPoints()

  -- Top strip: Session ID quick join (centered on y = -28, spanning -16..-40)
  local joinLabel = CreateText(pane, GameFontNormal)
  joinLabel:SetPoint("LEFT", pane, "TOPLEFT", PADDING, -28)
  joinLabel:SetText("Session ID")

  local joinBtn = CreateButton(pane, "Join Session", 128)
  joinBtn:SetPoint("RIGHT", pane, "TOPRIGHT", -PADDING, -28)
  joinBtn:Disable()

  local joinBox = CreateHintBox(pane, "Paste session ID.")
  joinBox:SetPoint("LEFT", joinLabel, "RIGHT", GAP + 5, 0) -- 5 px InputBox left cap
  joinBox:SetPoint("RIGHT", joinBtn, "LEFT", -GAP - 5, 0) -- 5 px InputBox right cap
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
  HookTooltip(joinBox, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Session ID")
    GameTooltip_AddNormalLine(tooltip, "Paste a session ID, then press Enter or Join Session.")
  end)
  HookTooltip(joinBtn, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, "Join Session")
    GameTooltip_AddNormalLine(tooltip, "Joins this session and its chat channel. Party leaders take an open party slot. Solo players apply or join the bench.")
    if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, "Paste a session ID first.") end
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
  detailEmpty:SetText("Select an ongoing session to view its parties, members and bench.")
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

  detailBody.needs = CreateText(detailBody, GameFontHighlight)
  detailBody.needs:SetPoint("TOPLEFT", PADDING, -40)
  detailBody.needs:SetPoint("TOPRIGHT", -PADDING, -40)
  detailBody.needs:SetWordWrap(false)

  detailBody.joinChatBtn = CreateButton(detailBody, "Join Chat", 88)
  detailBody.joinChatBtn:SetPoint("TOPRIGHT", -PADDING, -60)
  HookTooltip(detailBody.joinChatBtn, function(tooltip)
    local e = selectedSessionId and ns.directory[selectedSessionId]
    if not e then return end
    local chanName = ns.SessionChannelName(e.id) or ""
    local num = ns.GetChannelNumberForSession(e.id)
    if num > 0 then
      GameTooltip_SetTitle(tooltip, ("Open /%d %s"):format(num, chanName))
      GameTooltip_AddNormalLine(tooltip, "Opens chat directly in this session's shared channel.")
    else
      GameTooltip_SetTitle(tooltip, "Join Session Chat")
      GameTooltip_AddNormalLine(tooltip, ("Joins /join %s so you can talk with all parties in this session."):format(chanName))
    end
  end)

  detailBody.note = CreateText(detailBody, GameFontDisable)
  detailBody.note:SetPoint("LEFT", detailBody, "TOPLEFT", PADDING, -72)
  detailBody.note:SetPoint("RIGHT", detailBody.joinChatBtn, "LEFT", -GAP, 0)
  detailBody.note:SetWordWrap(false)

  local detailScroll = CreateFrame("ScrollFrame", nil, detailBody, "ScrollFrameTemplate")
  detailScroll:SetPoint("TOPLEFT", PADDING, -92)
  detailScroll:SetPoint("BOTTOMRIGHT", -(PADDING + GUTTER), ROW + GAP)
  detailScroll.ScrollBar:SetHideIfUnscrollable(true)
  detailScroll.content = CreateFrame("Frame", nil, detailScroll)
  detailScroll.content:SetSize(BROWSER_DETAIL_W - 2 * PADDING - GUTTER, 1)
  detailScroll:SetScrollChild(detailScroll.content)
  detailBody.scroll = detailScroll

  detailBody.applyBtn = CreateButton(detailBody, "Apply", 96)
  detailBody.applyBtn:SetPoint("BOTTOMRIGHT", -PADDING, 0)
  HookTooltip(detailBody.applyBtn, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, self:GetText())
    if self:GetText() == "Open Session" then
      GameTooltip_AddNormalLine(tooltip, "Switches to the Active Session tab.")
    elseif self:GetText() == "Join Bench" then
      GameTooltip_AddNormalLine(tooltip, "Joins this session's bench queue and shared chat channel.")
    else
      GameTooltip_AddNormalLine(tooltip, "Applies for an open spot in this session and joins its shared chat channel.")
    end
  end)

  detailBody.benchBtn = CreateButton(detailBody, "Join Bench", 104)
  detailBody.benchBtn:SetPoint("RIGHT", detailBody.applyBtn, "LEFT", -GAP, 0)
  HookTooltip(detailBody.benchBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Join Bench")
    GameTooltip_AddNormalLine(tooltip, "Adds you to this session's first-come bench list for upcoming games.")
  end)

  detailBody.partyBtn = CreateButton(detailBody, "Join Party", 104)
  detailBody.partyBtn:SetPoint("RIGHT", detailBody.benchBtn, "LEFT", -GAP, 0)
  HookTooltip(detailBody.partyBtn, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, "Join Party")
    GameTooltip_AddNormalLine(tooltip, "Claims an open party slot in this session with your party.")
    if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, "Lead a party of up to 5 players to claim a party slot.") end
  end)

  detailBody.applyNote = CreateHintBox(detailBody, "Optional note.")
  detailBody.applyNote:SetPoint("LEFT", detailBody, "BOTTOMLEFT", PADDING + 5, ROW / 2)
  detailBody.applyNote:SetPoint("RIGHT", detailBody.partyBtn, "LEFT", -GAP - 5, 0)
  detailBody.applyNote:SetMaxLetters(24)
  detailBody.applyNote:SetScript("OnEnterPressed", EditBox_ClearFocus)
  HookTooltip(detailBody.applyNote, function(tooltip)
    GameTooltip_SetTitle(tooltip, LABEL_NOTE)
    GameTooltip_AddNormalLine(tooltip, "Shown next to your name on the applicants and bench list.")
  end)

  -- Bottom stone button bar holds action buttons only (ButtonFrameTemplate native pattern)
  lobbyBar.create = CreateButton(win, "New Session", 128)
  lobbyBar.create:SetPoint("RIGHT", win, "BOTTOMRIGHT", RIGHT_EDGE, BAR_MIDDLE)
  lobbyBar.create:SetScript("OnClick", ShowCreateDialog)
  HookTooltip(lobbyBar.create, function(tooltip)
    GameTooltip_SetTitle(tooltip, "New Session")
    GameTooltip_AddNormalLine(tooltip, "Opens a dialog to configure and start a new 2x5 or 3x5 session.")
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
    if e.lfm then
      local needStr = ns.FormatNeedsText(e.needs, false, false)
      GameTooltip_AddColoredDoubleLine(GameTooltip, "Looking for", needStr ~= "" and needStr or "Any role", NORMAL_FONT_COLOR, GREEN_FONT_COLOR)
    end
    GameTooltip_AddInstructionLine(GameTooltip, "Click to inspect parties and members.")
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", function(self)
    self.line:SetAlpha(self.entry and self.entry.id == selectedSessionId and 0.20 or 0)
    GameTooltip_Hide()
  end)

  row.right = CreateText(row, GameFontHighlight)
  row.right:SetPoint("TOPRIGHT", -8, -8)
  row.right:SetJustifyH("RIGHT")

  row.top = CreateText(row, GameFontNormal)
  row.top:SetPoint("TOPLEFT", 8, -8)
  row.top:SetPoint("TOPRIGHT", row.right, "TOPLEFT", -GAP, 0)
  row.top:SetWordWrap(false)

  row.bottomRight = CreateText(row, GameFontHighlight)
  row.bottomRight:SetPoint("TOPRIGHT", -8, -28)
  row.bottomRight:SetJustifyH("RIGHT")

  row.bottom = CreateText(row, GameFontDisable)
  row.bottom:SetPoint("TOPLEFT", 8, -28)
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
    row:SetHeight(SECTION_H)
    row.count = CreateText(row, GameFontHighlight)
    row.count:SetPoint("TOPRIGHT", 0, 0)
    row.count:SetJustifyH("RIGHT")
    row.title = CreateText(row, GameFontNormal)
    row.title:SetPoint("TOPLEFT", 0, 0)
    row.title:SetPoint("TOPRIGHT", row.count, "TOPLEFT", -GAP, 0)
    row.title:SetWordWrap(false)
    local div = CreateHorizontalDivider(row)
    div:SetPoint("TOPLEFT", 0, -16)
    div:SetPoint("TOPRIGHT", 0, -16)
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
    row.right = CreateText(row, GameFontDisable)
    row.right:SetPoint("RIGHT", -4, 0)
    row.right:SetJustifyH("RIGHT")
    row.name = CreateText(row, GameFontHighlight)
    row.name:SetPoint("LEFT", row.roleIcon, "RIGHT", 4, 0)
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
  body.status:SetText(StatusLabel(entry.status, entry.lfm))

  local roleText = ("%s %d  %s %d  %s %d"):format(
    ns.RoleIconMarkup("TANK", 16), entry.tanks or 0,
    ns.RoleIconMarkup("HEALER", 16), entry.healers or 0,
    ns.RoleIconMarkup("DAMAGER", 16), entry.dps or 0)
  local waitText = (entry.waitCount or 0) > 0 and (", %d on bench"):format(entry.waitCount) or ""
  local hostText = ns.ClassColored(entry.hostClass, ns.Display(entry.host)) .. LEADER_CROWN
  body.meta:SetText(("%d of %d players%s   %s   Host: %s"):format(
    entry.playerCount or 0, maxPlayers, waitText, roleText, hostText))

  if entry.lfm then
    local needRich = ns.FormatNeedsText(entry.needs, true, true)
    if needRich ~= "" then
      body.needs:SetText(NORMAL_FONT_COLOR:WrapTextInColorCode("Looking for: ") .. needRich)
    else
      body.needs:SetText(NORMAL_FONT_COLOR:WrapTextInColorCode("Looking for: ") .. GREEN_FONT_COLOR:WrapTextInColorCode("Open to any role"))
    end
  else
    body.needs:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("Not marked LFM. You can still apply or join the bench."))
  end

  local chanName = ns.SessionChannelName(entry.id) or ""
  local chanNum = ns.GetChannelNumberForSession(entry.id)
  body.joinChatBtn:SetText(chanNum > 0 and ("Chat /%d"):format(chanNum) or "Join Chat")
  body.joinChatBtn:SetScript("OnClick", function() ns.OpenOrJoinSessionChannel(entry.id) end)
  if entry.note and entry.note ~= "" then
    body.note:SetText(("%s  Channel: /join %s"):format(entry.note, chanName))
  else
    body.note:SetText(("Session chat channel: /join %s"):format(chanName))
  end

  -- Render live parties and members
  for kind in pairs(detailUsed) do detailUsed[kind] = 0 end
  local y = -4 -- Statistics list native 4 px top offset (design.md Lists)
  if not entry.parties then
    local noteRow = AcquireDetailRow("note")
    noteRow:ClearAllPoints()
    noteRow:SetPoint("TOPLEFT", 0, y)
    noteRow:SetPoint("TOPRIGHT", 0, y)
    noteRow.text:SetText("Loading session roster from host.")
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
      y = y - SECTION_H - ROW_SPACING

      if p and p.leader and #members > 0 then
        for i, m in ipairs(members) do
          local row = AcquireDetailRow("member")
          row.member = m
          row:ClearAllPoints()
          row:SetPoint("TOPLEFT", 0, y)
          row:SetPoint("TOPRIGHT", 0, y)
          row.roleIcon:SetAtlas(ns.RoleIconAtlas(m.role))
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
          openRow:SetPoint("TOPLEFT", 0, y)
          openRow:SetPoint("TOPRIGHT", 0, y)
          local openCount = ns.PARTY_SIZE - #members
          openRow.text:SetText(("%d open player |4slot:slots; in Party %d."):format(openCount, k))
          openRow:Show()
          y = y - PLAYER_H - ROW_SPACING
        end
      else
        local openRow = AcquireDetailRow("note")
        openRow:ClearAllPoints()
        openRow:SetPoint("TOPLEFT", 0, y)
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
    body.benchBtn:Hide()
    body.partyBtn:Hide()
    body.applyNote:Hide()
    body.applyBtn:SetWidth(128)
    body.applyBtn:SetText("Open Session")
    body.applyBtn:Enable()
    body.applyBtn:SetScript("OnClick", function() ns.SelectTab(2) end)
  else
    local hasPartySlot = (entry.partyCount or 0) < entry.maxParties
    local showParty = hasPartySlot and canLeadParty
    local showBench = not full

    body.applyBtn:SetWidth(full and 128 or 96)
    body.applyBtn:SetText(full and "Join Bench" or "Apply")
    body.applyBtn:Enable()
    body.applyBtn:SetScript("OnClick", function()
      local note = strtrim(body.applyNote:GetText() or "")
      body.applyNote:SetText("")
      body.applyNote:ClearFocus()
      ns.ApplyToSession(entry.id, full and "bench" or "apply", note)
    end)

    body.benchBtn:SetShown(showBench)
    body.benchBtn:SetScript("OnClick", function()
      local note = strtrim(body.applyNote:GetText() or "")
      body.applyNote:SetText("")
      body.applyNote:ClearFocus()
      ns.ApplyToSession(entry.id, "bench", note)
    end)

    local leftOfParty = showBench and body.benchBtn or body.applyBtn
    body.partyBtn:SetShown(showParty)
    body.partyBtn:SetEnabled(showParty)
    body.partyBtn:ClearAllPoints()
    body.partyBtn:SetPoint("RIGHT", leftOfParty, "LEFT", -GAP, 0)
    body.partyBtn:SetScript("OnClick", function()
      ns.JoinSessionById(entry.id, true, strtrim(body.applyNote:GetText() or ""))
    end)

    local noteAnchor = showParty and body.partyBtn or leftOfParty
    body.applyNote:Show()
    body.applyNote:ClearAllPoints()
    body.applyNote:SetPoint("LEFT", body, "BOTTOMLEFT", PADDING + 5, ROW / 2)
    body.applyNote:SetPoint("RIGHT", noteAnchor, "LEFT", -GAP - 5, 0)
  end
end

local function RefreshSessionsPane()
  local list = {}
  for _, e in pairs(ns.directory) do
    list[#list + 1] = e
  end
  table.sort(list, function(a, b)
    if (a.isSelf == true) ~= (b.isSelf == true) then return a.isSelf == true end
    if (a.lfm == true) ~= (b.lfm == true) then return a.lfm == true end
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

  local y = -4 -- Statistics list native 4 px top offset (design.md Lists)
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
    row.right:SetText(StatusLabel(e.status, e.lfm))

    local maxPlayers = e.maxParties * ns.PARTY_SIZE
    local needCompact = e.lfm and ns.FormatNeedsText(e.needs, false, false, 2) or ""
    if needCompact ~= "" then
      row.bottom:SetText(("%d/%d, Need %s"):format(e.playerCount or 0, maxPlayers, needCompact))
    else
      local waitStr = (e.waitCount or 0) > 0 and (", %d bench"):format(e.waitCount) or ""
      row.bottom:SetText(("%d/%d players%s"):format(e.playerCount or 0, maxPlayers, waitStr))
    end
    row.bottomRight:SetText(("%s%d %s%d %s%d"):format(
      ns.RoleIconMarkup("TANK", 16), e.tanks or 0,
      ns.RoleIconMarkup("HEALER", 16), e.healers or 0,
      ns.RoleIconMarkup("DAMAGER", 16), e.dps or 0))

    row:Show()
    y = y - SESSION_ROW_H - ROW_SPACING
  end
  for i = #list + 1, #sessionRows do sessionRows[i]:Hide() end
  sessionsPane.scroll.content:SetHeight(math.max(1, -y))

  RefreshSelectedSessionDetail(selectedSessionId and ns.directory[selectedSessionId] or nil, canLeadParty)
end

-- Tab 2: Active Session Pane (2x5 or 3x5 Party Columns + Applicants & Waiting List) ------------------------------

local partyCols = {}
local colDividers = {}
local waitRows = {}
local sessionBar = {}

local function OpenPlayerContextMenu(owner, member, slot)
  MenuUtil.CreateContextMenu(owner, function(_, root)
    root:CreateTitle(ns.Display(member.name))
    local copyBtn = root:CreateButton("Copy Check PvP Link", function() ShowCheckPvP(member.name) end)
    copyBtn:SetTooltip(function(tooltip)
      GameTooltip_SetTitle(tooltip, "Copy Check PvP Link")
      GameTooltip_AddNormalLine(tooltip, "Opens a dialog to copy this player's Check PvP link.")
    end)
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

local function OpenHostEditMenu(owner)
  local S = ns.session
  if not (S and ns.IsSessionHost()) then return end
  MenuUtil.CreateContextMenu(owner, function(_, root)
    root:CreateTitle("Session Options")
    for _, bgName in ipairs(ns.Battlegrounds()) do
      local radio = root:CreateRadio(bgName, function() return S.bg == bgName end, function()
        ns.SetSessionBG(bgName)
      end)
      radio:SetTooltip(function(tooltip)
        GameTooltip_SetTitle(tooltip, bgName)
        GameTooltip_AddNormalLine(tooltip, "Switches this session's target battleground.")
      end)
    end
    root:CreateDivider()
    local r2 = root:CreateRadio("2x5 (10)", function() return S.maxParties == 2 end, function()
      ns.SetSessionSetup(2)
    end)
    local canSwitch2 = not (S.parties[3] and S.parties[3].leader)
    r2:SetEnabled(canSwitch2)
    r2:SetTooltip(function(tooltip)
      GameTooltip_SetTitle(tooltip, "2x5 (10)")
      if canSwitch2 then
        GameTooltip_AddNormalLine(tooltip, "Limits this session to two parties of 5.")
      else
        GameTooltip_AddErrorLine(tooltip, "Party 3 must leave before switching to 2x5.")
      end
    end)
    local r3 = root:CreateRadio("3x5 (15)", function() return S.maxParties == 3 end, function()
      ns.SetSessionSetup(3)
    end)
    r3:SetTooltip(function(tooltip)
      GameTooltip_SetTitle(tooltip, "3x5 (15)")
      GameTooltip_AddNormalLine(tooltip, "Expands this session to three parties of 5.")
    end)
    root:CreateDivider()
    local lfm = root:CreateCheckbox("Mark Session as LFM", function() return S.lfm == true end, function()
      ns.SetSessionLfm(not S.lfm)
    end)
    lfm:SetTooltip(function(tooltip)
      GameTooltip_SetTitle(tooltip, "Mark Session as LFM")
      GameTooltip_AddNormalLine(tooltip, "Shows this session as looking for more players in Ongoing Sessions and highlights matching LFG players.")
    end)
    local editNeeds = root:CreateButton("Edit Needed Roles", function()
      ns.SelectTab(3)
    end)
    editNeeds:SetTooltip(function(tooltip)
      GameTooltip_SetTitle(tooltip, "Edit Needed Roles")
      GameTooltip_AddNormalLine(tooltip, "Opens the LFG tab to choose which roles and classes your session needs.")
    end)
    local priv = root:CreateCheckbox("Private Session", function() return S.private == true end, function()
      ns.SetSessionPrivate(not S.private)
    end)
    priv:SetTooltip(function(tooltip)
      GameTooltip_SetTitle(tooltip, "Private Session")
      GameTooltip_AddNormalLine(tooltip, "Hides this session from the Ongoing Sessions list.")
    end)
  end)
end

local function CreatePartyColumn(parent, slot)
  local col = CreateFrame("Frame", nil, parent)
  col.slot = slot

  -- Native Window section heading (GameFontNormal + Options_HorizontalDivider) clickable to pick invite target.
  local hdr = CreateFrame("Button", nil, col)
  hdr:SetHeight(SECTION_H)
  hdr:SetPoint("TOPLEFT", PADDING, 0)
  hdr:SetPoint("TOPRIGHT", -PADDING, 0)
  hdr.line = CreateHoverLine(hdr)
  hdr.line:ClearAllPoints()
  hdr.line:SetPoint("TOPLEFT", 0, 2)
  hdr.line:SetPoint("BOTTOMRIGHT", 0, 2)

  hdr.count = CreateText(hdr, GameFontHighlight)
  hdr.count:SetPoint("TOPRIGHT", 0, 0)
  hdr.count:SetJustifyH("RIGHT")

  hdr.title = CreateText(hdr, GameFontNormal)
  hdr.title:SetPoint("TOPLEFT", 0, 0)
  hdr.title:SetPoint("TOPRIGHT", hdr.count, "TOPLEFT", -GAP, 0)
  hdr.title:SetWordWrap(false)

  local hdrDiv = CreateHorizontalDivider(hdr)
  hdrDiv:SetPoint("TOPLEFT", 0, -16)
  hdrDiv:SetPoint("TOPRIGHT", 0, -16)

  hdr:SetScript("OnClick", function()
    local S = ns.session
    if not (S and S.mySlot) then return end
    PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
    S.addTarget = (S.addTarget == slot) and 0 or slot
    ns.Refresh()
  end)
  hdr:SetScript("OnEnter", function(self)
    local S = ns.session
    if S and S.mySlot and S.addTarget ~= slot then self.line:SetAlpha(0.10) end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip_SetTitle(GameTooltip, ("Party %d"):format(slot))
    GameTooltip_AddNormalLine(GameTooltip, "Click to target this party when inviting or suggesting players. Click again for Auto.")
    GameTooltip:Show()
  end)
  hdr:SetScript("OnLeave", function(self)
    local S = ns.session
    self.line:SetAlpha(S and S.addTarget == slot and 0.20 or 0)
    GameTooltip_Hide()
  end)
  col.hdr = hdr

  -- Status strip under header divider: battlemaster / queue timing on left, NTP sync on right
  col.syncText = CreateText(col, GameFontDisable)
  col.syncText:SetPoint("TOPRIGHT", hdr, "BOTTOMRIGHT", 0, 0)
  col.syncText:SetJustifyH("RIGHT")

  col.statusText = CreateText(col, GameFontDisable)
  col.statusText:SetPoint("TOPLEFT", hdr, "BOTTOMLEFT", 0, 0)
  col.statusText:SetPoint("TOPRIGHT", col.syncText, "TOPLEFT", -GAP, 0)
  col.statusText:SetWordWrap(false)

  -- 5 fixed player rows starting at -36 (20 header + 12 status + 4 tight gap)
  col.rows = {}
  for i = 1, ns.PARTY_SIZE do
    local r = CreateFrame("Button", nil, col)
    r:SetHeight(PLAYER_H)
    local rowY = -(36 + (i - 1) * (PLAYER_H + PLAYER_GAP))
    r:SetPoint("TOPLEFT", PADDING, rowY)
    r:SetPoint("TOPRIGHT", -PADDING, rowY)
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    r.line = CreateHoverLine(r)

    r.roleIcon = r:CreateTexture(nil, "ARTWORK")
    r.roleIcon:SetSize(16, 16)
    r.roleIcon:SetPoint("LEFT", 2, 0)

    r.readyIcon = r:CreateTexture(nil, "ARTWORK")
    r.readyIcon:SetSize(16, 16)
    r.readyIcon:SetPoint("RIGHT", -4, 0)
    r.readyIcon:Hide()

    r.badge = CreateText(r, GameFontDisable)
    r.badge:SetPoint("RIGHT", -4, 0)
    r.badge:SetJustifyH("RIGHT")

    r.spec = CreateText(r, GameFontDisable)
    r.spec:SetPoint("RIGHT", r.badge, "LEFT", -GAP, 0)
    r.spec:SetJustifyH("RIGHT")

    r.name = CreateText(r, GameFontHighlight)
    r.name:SetPoint("LEFT", r.roleIcon, "RIGHT", 4, 0)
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
      if (m.pingMs or 0) > 0 then
        GameTooltip_AddColoredDoubleLine(GameTooltip, "World Ping", ("%d ms"):format(m.pingMs), NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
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

  -- Top session info strip (centered on y = -28, spanning -16..-40)
  pane.idText = CreateText(pane, GameFontNormal)
  pane.idText:SetPoint("LEFT", pane, "TOPLEFT", PADDING, -28)
  pane.idText:SetWidth(216)
  pane.idText:SetWordWrap(false)

  pane.copyIdBtn = CreateButton(pane, "Copy ID", 72)
  pane.copyIdBtn:SetPoint("LEFT", pane.idText, "RIGHT", GAP, 0)
  pane.copyIdBtn:SetScript("OnClick", ShowCopySessionId)
  HookTooltip(pane.copyIdBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Copy Session ID")
    GameTooltip_AddNormalLine(tooltip, "Opens a dialog to copy the session ID and share it with other party leaders.")
  end)

  pane.joinChatBtn = CreateButton(pane, "Join Chat", 88)
  pane.joinChatBtn:SetPoint("LEFT", pane.copyIdBtn, "RIGHT", GAP, 0)
  pane.joinChatBtn:SetScript("OnClick", function()
    if ns.session then ns.OpenOrJoinSessionChannel(ns.session.id) end
  end)
  HookTooltip(pane.joinChatBtn, function(tooltip)
    local S = ns.session
    if not S then return end
    local num = ns.GetSessionChannelNumber()
    if num > 0 then
      GameTooltip_SetTitle(tooltip, ("Open /%d %s"):format(num, S.channel or ""))
      GameTooltip_AddNormalLine(tooltip, "Opens chat directly in this session's shared channel.")
    elseif ns.sessionChannelFull then
      GameTooltip_SetTitle(tooltip, "Join Session Chat")
      GameTooltip_AddErrorLine(tooltip, "You have 10 chat channels open, so the session channel could not join.")
      GameTooltip_AddNormalLine(tooltip, "Leave an unused channel with /leave <name>, then click here to join.")
    else
      GameTooltip_SetTitle(tooltip, "Join Session Chat")
      GameTooltip_AddNormalLine(tooltip, ("Joins /join %s so you can talk with all parties in this session."):format(S.channel or ""))
    end
  end)

  pane.shareChatBtn = CreateButton(pane, "Share Chat", 88)
  pane.shareChatBtn:SetPoint("LEFT", pane.joinChatBtn, "RIGHT", GAP, 0)
  pane.shareChatBtn:SetScript("OnClick", function()
    ns.ShareChannelToParty()
  end)
  HookTooltip(pane.shareChatBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Share Session Chat")
    GameTooltip_AddNormalLine(tooltip, "Posts the /join command for this session's chat channel in your party chat for players without the addon.")
  end)

  pane.editBtn = CreateButton(pane, "Edit", 56)
  pane.editBtn:SetPoint("LEFT", pane.shareChatBtn, "RIGHT", GAP, 0)
  pane.editBtn:SetScript("OnClick", function(self) OpenHostEditMenu(self) end)
  HookTooltip(pane.editBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Session Options")
    GameTooltip_AddNormalLine(tooltip, "Changes the session battleground, 2x5 or 3x5 setup or privacy setting.")
  end)

  pane.roleDD = CreateDropdown(pane, 112)
  pane.roleDD:SetPoint("RIGHT", pane, "TOPRIGHT", -PADDING, -28)
  SetupRoleDropdown(pane.roleDD)
  HookTooltip(pane.roleDD, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Your Role")
    GameTooltip_AddNormalLine(tooltip, "Updates your role icon on the party cards.")
  end)

  pane.compFrame = CreateFrame("Frame", nil, pane)
  pane.compFrame:EnableMouse(true)
  pane.compFrame:SetHeight(ROW)
  pane.compFrame:SetPoint("RIGHT", pane.roleDD, "LEFT", -GAP, 0)
  pane.compFrame:SetWidth(184)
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

  -- Readiness and verdict banner (y = -48, height 16)
  pane.bannerFrame = CreateFrame("Frame", nil, pane)
  pane.bannerFrame:EnableMouse(true)
  pane.bannerFrame:SetHeight(16)
  pane.bannerFrame:SetPoint("TOPLEFT", PADDING, -48)
  pane.bannerFrame:SetPoint("TOPRIGHT", -PADDING, -48)
  pane.bannerText = CreateText(pane.bannerFrame, GameFontHighlight)
  pane.bannerText:SetAllPoints()
  pane.bannerText:SetWordWrap(false)
  HookTooltip(pane.bannerFrame, function(tooltip)
    local S = ns.session
    if not S then return end
    GameTooltip_SetTitle(tooltip, "Queue Readiness")
    local chk = ns.GetReadinessChecks()
    if chk then
      GameTooltip_AddColoredDoubleLine(tooltip, "Parties", chk.partiesLabel, NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
      GameTooltip_AddColoredDoubleLine(tooltip, "Clocks", chk.clocksLabel, NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
      GameTooltip_AddColoredDoubleLine(tooltip, "Battlemaster", chk.bmLabel, NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
      GameTooltip_AddColoredDoubleLine(tooltip, "Party Status", chk.healthLabel, NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
      if chk.pingAdvice then
        GameTooltip_AddColoredDoubleLine(tooltip, "Leader Ping", chk.pingAdvice.label, NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
        GameTooltip_AddNormalLine(tooltip, "Groups land together most often when every party leader is under 40 ms and within 10 ms of each other.")
        for k = 1, S.maxParties do
          local p = S.parties[k]
          if p and p.leader then
            local entries = {}
            for _, m in ipairs(p.members or {}) do
              local ms = (m.pingMs and m.pingMs > 0) and ("%d ms"):format(m.pingMs) or "?"
              entries[#entries + 1] = ("%s (%s)"):format(ns.Display(m.name), ms)
            end
            if #entries > 0 then
              GameTooltip_AddColoredDoubleLine(tooltip, ("Party %d"):format(k), table.concat(entries, ", "), NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
            end
          end
        end
      end
    end
  end)

  pane.kickAccept = CreateButton(pane, "Remove", 96, ROW)
  pane.kickAccept:SetPoint("RIGHT", pane, "TOPRIGHT", -(PADDING + 96 + GAP), -56)
  pane.kickAccept:SetScript("OnClick", function()
    if pane.bannerMode == "suggest" then ns.ConfirmPendingSuggestion() else ns.ConfirmPendingKick() end
  end)
  HookTooltip(pane.kickAccept, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, self:GetText())
    GameTooltip_AddNormalLine(tooltip, pane.bannerMode == "suggest"
      and "Invites the suggested player into the target party."
      or "Removes the requested player from your party.")
  end)
  pane.kickAccept:Hide()

  pane.kickDismiss = CreateButton(pane, "Ignore", 96, ROW)
  pane.kickDismiss:SetPoint("RIGHT", pane, "TOPRIGHT", -PADDING, -56)
  pane.kickDismiss:SetScript("OnClick", function()
    if pane.bannerMode == "suggest" then ns.DismissPendingSuggestion() else ns.DismissPendingKick() end
  end)
  HookTooltip(pane.kickDismiss, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Ignore")
    GameTooltip_AddNormalLine(tooltip, pane.bannerMode == "suggest"
      and "Dismisses this invite suggestion."
      or "Dismisses this remove request without kicking the player.")
  end)
  pane.kickDismiss:Hide()

  local topDiv = CreateHorizontalDivider(pane)
  topDiv:SetPoint("TOPLEFT", PADDING, -72)
  topDiv:SetPoint("TOPRIGHT", -PADDING, -72)

  -- 3 Party Columns (2 visible in 2x5 mode, 3 visible in 3x5 mode)
  for k = 1, 3 do
    partyCols[k] = CreatePartyColumn(pane, k)
  end
  for k = 1, 2 do
    colDividers[k] = CreateVerticalDivider(pane)
  end

  -- Divider between party grid and Applicants and Waiting List
  local midDiv = CreateHorizontalDivider(pane)
  midDiv:SetPoint("TOPLEFT", PADDING, PARTY_TOP - PARTY_H - GAP)
  midDiv:SetPoint("TOPRIGHT", -PADDING, PARTY_TOP - PARTY_H - GAP)

  local wlTop = PARTY_TOP - PARTY_H - PADDING
  pane.wlTitle = CreateText(pane, GameFontNormal)
  pane.wlTitle:SetPoint("TOPLEFT", PADDING, wlTop)
  pane.wlTitle:SetText("Applicants and Bench")

  pane.wlHint = CreateText(pane, GameFontDisable)
  pane.wlHint:SetPoint("TOPRIGHT", -PADDING, wlTop)
  pane.wlHint:SetJustifyH("RIGHT")

  local wlScroll = CreateFrame("ScrollFrame", nil, pane, "ScrollFrameTemplate")
  wlScroll:SetPoint("TOPLEFT", PADDING, wlTop - ROW)
  wlScroll:SetPoint("BOTTOMRIGHT", -(PADDING + GUTTER), PADDING + ROW + GAP)
  wlScroll.ScrollBar:SetHideIfUnscrollable(true)
  wlScroll.content = CreateFrame("Frame", nil, wlScroll)
  wlScroll.content:SetSize(CONTENT_W - GUTTER, 1)
  wlScroll:SetScrollChild(wlScroll.content)
  pane.wlScroll = wlScroll

  pane.wlEmpty = CreateText(pane, GameFontDisable)
  pane.wlEmpty:SetPoint("LEFT", wlScroll, "LEFT", 0, 0)
  pane.wlEmpty:SetPoint("RIGHT", wlScroll, "RIGHT", 0, 0)
  pane.wlEmpty:SetJustifyH("CENTER")
  pane.wlEmpty:SetText("No applicants or bench players.")

  -- Inset bottom row: Add / Suggest player controls and non-leader session chat (inside Inset, never the stone bar)
  local actionY = PADDING + ROW / 2
  pane.addBox = CreateHintBox(pane, "Add player name.", 160)
  pane.addBox:SetPoint("LEFT", pane, "BOTTOMLEFT", PADDING + 5, actionY)
  HookTooltip(pane.addBox, function(tooltip)
    local isLeader = ns.IsPartyLeaderInSession()
    GameTooltip_SetTitle(tooltip, isLeader and "Add Player" or "Suggest Player")
    GameTooltip_AddNormalLine(tooltip, isLeader
      and "Type one or more player names separated by commas, then press Enter or Add."
      or "Type one or more player names to suggest to the target party leader, then press Enter or Suggest.")
  end)

  pane.targetDD = CreateDropdown(pane, 96)
  pane.targetDD:SetPoint("LEFT", pane.addBox, "RIGHT", GAP + 5, 0)
  pane.targetDD:SetupMenu(function(_, root)
    local S = ns.session
    if not S then return end
    local auto = root:CreateRadio("Auto", function() return (S.addTarget or 0) == 0 end, function() S.addTarget = 0; ns.Refresh() end)
    auto:SetTooltip(function(tooltip)
      GameTooltip_SetTitle(tooltip, "Auto")
      GameTooltip_AddNormalLine(tooltip, "Targets your party first, then another party with room.")
    end)
    for k = 1, S.maxParties do
      local radio = root:CreateRadio(("Party %d"):format(k), function() return S.addTarget == k end, function() S.addTarget = k; ns.Refresh() end)
      radio:SetTooltip(function(tooltip)
        GameTooltip_SetTitle(tooltip, ("Party %d"):format(k))
        GameTooltip_AddNormalLine(tooltip, ("Targets Party %d for invites or invite suggestions."):format(k))
      end)
    end
  end)
  HookTooltip(pane.targetDD, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Target Party")
    GameTooltip_AddNormalLine(tooltip, "Choose which party receives invites or invite suggestions. Auto picks your party first, then overflows.")
  end)

  pane.addBtn = CreateButton(pane, ADD, 80)
  pane.addBtn:SetPoint("LEFT", pane.targetDD, "RIGHT", GAP, 0)
  pane.addBtn:Disable()
  local function SubmitAddPlayer()
    local raw = strtrim(pane.addBox:GetText() or "")
    if raw == "" then return end
    local target = ns.session and ns.session.addTarget or 0
    local isLeader = ns.IsPartyLeaderInSession()
    for token in raw:gmatch("[^,;]+") do
      if isLeader then
        ns.InviteToSlot(token, target)
      else
        ns.SuggestInvite(token, target)
      end
    end
    pane.addBox:SetText("")
    pane.addBox:ClearFocus()
  end
  pane.addBtn:SetScript("OnClick", SubmitAddPlayer)
  pane.addBox:SetScript("OnEnterPressed", SubmitAddPlayer)
  pane.addBox:HookScript("OnTextChanged", function(self)
    pane.addBtn:SetEnabled(strtrim(self:GetText() or "") ~= "")
  end)
  HookTooltip(pane.addBtn, function(tooltip, self)
    local isLeader = ns.IsPartyLeaderInSession()
    GameTooltip_SetTitle(tooltip, isLeader and "Add Player" or "Suggest Invite")
    GameTooltip_AddNormalLine(tooltip, isLeader
      and "Invites the typed player into the selected party or forwards the invite to that party's leader."
      or "Sends an invite suggestion to the selected party leader for one-click approval.")
    if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, "Type a player name first.") end
  end)

  pane.sayBox = CreateHintBox(pane, "Message session chat.")
  pane.sayBox:SetPoint("LEFT", pane, "BOTTOMLEFT", PADDING + 5, actionY)
  pane.sayBox:SetPoint("RIGHT", pane, "BOTTOMRIGHT", -(PADDING + 5), actionY)
  pane.sayBox:SetMaxBytes(200)
  pane.sayBox:SetScript("OnEnterPressed", function(self)
    ns.BroadcastPartyMessage(self:GetText())
    self:SetText("")
    self:ClearFocus()
  end)
  HookTooltip(pane.sayBox, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Session Chat")
    GameTooltip_AddNormalLine(tooltip, "Sends a message to the session chat channel.")
  end)

  -- Empty state when Active Session tab is clicked with no session yet
  pane.noSession = CreateText(pane, GameFontDisable)
  pane.noSession:SetPoint("LEFT", PADDING, 16)
  pane.noSession:SetPoint("RIGHT", -PADDING, 16)
  pane.noSession:SetJustifyH("CENTER")
  pane.noSession:SetText("Not in a session yet.")

  pane.browseBtn = CreateButton(pane, "Browse Ongoing Sessions", 192)
  pane.browseBtn:SetPoint("TOP", pane.noSession, "BOTTOM", 0, -PADDING)
  pane.browseBtn:SetScript("OnClick", function() ns.SelectTab(1) end)
  HookTooltip(pane.browseBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Browse Ongoing Sessions")
    GameTooltip_AddNormalLine(tooltip, "Opens the Sessions tab to join an existing session or start a new one.")
  end)

  -- Bottom stone button bar holds action buttons only (ButtonFrameTemplate native pattern)
  sessionBar.leave = CreateButton(win, "Leave Session", 128)
  sessionBar.leave:SetPoint("LEFT", win, "BOTTOMLEFT", LEFT_EDGE, BAR_MIDDLE)
  sessionBar.leave:SetScript("OnClick", function()
    ns.LeaveSession()
  end)
  HookTooltip(sessionBar.leave, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Leave Session")
    GameTooltip_AddNormalLine(tooltip, "Leaves this session and its session chat channel. Your WoW party stays intact.")
  end)

  sessionBar.queue = CreateButton(win, "Start Queue", 128)
  sessionBar.queue:SetPoint("RIGHT", win, "BOTTOMRIGHT", RIGHT_EDGE, BAR_MIDDLE)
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
      GameTooltip_AddNormalLine(tooltip, "Calibrates peer clocks over direct whisper, counts down and queues every party at the same instant.")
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

  sessionBar.bench = CreateButton(win, "Join Bench", 112)
  sessionBar.bench:SetPoint("RIGHT", win, "BOTTOMRIGHT", RIGHT_EDGE, BAR_MIDDLE)
  sessionBar.bench:SetScript("OnClick", function() ns.JoinCurrentBench() end)
  HookTooltip(sessionBar.bench, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Join Bench")
    GameTooltip_AddNormalLine(tooltip, "Adds you to this session's first-come bench list without leaving the session.")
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
    local copyBtn = root:CreateButton("Copy Check PvP Link", function() ShowCheckPvP(entry.name) end)
    copyBtn:SetTooltip(function(tooltip)
      GameTooltip_SetTitle(tooltip, "Copy Check PvP Link")
      GameTooltip_AddNormalLine(tooltip, "Opens a dialog to copy this player's Check PvP link.")
    end)
    if ns.IsPartyLeaderInSession() then
      local remBtn = root:CreateButton("Remove from Bench", function() ns.RemoveFromWaitlist(entry.name) end)
      remBtn:SetTooltip(function(tooltip)
        GameTooltip_SetTitle(tooltip, "Remove from Bench")
        GameTooltip_AddNormalLine(tooltip, "Removes this player from the session applicants and bench list.")
      end)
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

  r.removeBtn = CreateFrame("Button", nil, r, "UIPanelCloseButtonNoScripts")
  r.removeBtn:SetSize(PLAYER_H, PLAYER_H)
  r.removeBtn:SetPoint("RIGHT", 0, 0)
  HookTooltip(r.removeBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, REMOVE)
    GameTooltip_AddNormalLine(tooltip, "Removes this player from the applicants and bench list.")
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
  r.name:SetPoint("LEFT", r.roleIcon, "RIGHT", 4, 0)
  r.name:SetPoint("RIGHT", r.info, "LEFT", -GAP, 0)
  r.name:SetWordWrap(false)

  waitRows[index] = r
  return r
end

local function HasBattlemasterMismatch(S, myBg)
  if not (S and myBg and myBg ~= "") then return false end
  for k = 1, S.maxParties do
    local op = S.parties[k]
    if op and op.leader then
      local oNpc = (k == S.mySlot) and select(1, ns.GetLocalBattlemaster()) or (op.bmNpc or "")
      local oBg = (k == S.mySlot) and select(2, ns.GetLocalBattlemaster()) or (op.bmBg or (oNpc ~= "" and ns.db.battlemasters[oNpc]) or "")
      if oNpc ~= "" and oBg ~= "" and oBg ~= myBg then return true end
    end
  end
  return false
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
  elseif bg ~= "" and HasBattlemasterMismatch(S, bg) then
    return RED_FONT_COLOR:WrapTextInColorCode("Different BG: " .. bg)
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
  activePane.joinChatBtn:SetShown(hasSession)
  activePane.shareChatBtn:SetShown(hasSession)
  activePane.editBtn:SetShown(hasSession and ns.IsSessionHost())
  activePane.roleDD:SetShown(hasSession)
  activePane.compFrame:SetShown(hasSession)
  activePane.bannerFrame:SetShown(hasSession)
  activePane.wlTitle:SetShown(hasSession)
  activePane.wlHint:SetShown(hasSession)
  activePane.wlScroll:SetShown(hasSession)
  activePane.wlEmpty:SetShown(false)
  activePane.addBox:SetShown(false)
  activePane.targetDD:SetShown(false)
  activePane.addBtn:SetShown(false)
  activePane.sayBox:SetShown(false)
  activePane.kickAccept:Hide()
  activePane.kickDismiss:Hide()

  if not hasSession then
    for k = 1, 3 do partyCols[k]:Hide() end
    for k = 1, 2 do colDividers[k]:Hide() end
    return
  end

  local chanNum = ns.GetSessionChannelNumber()
  activePane.joinChatBtn:SetText(chanNum > 0 and ("Chat /%d"):format(chanNum) or "Join Chat")

  local pCnt, plyrCnt, t, h, d, fc = ns.SessionCounts(S)
  activePane.idText:SetText(("%s (%dx5)"):format(S.id, S.maxParties))
  local compParts = {
    ("%s %d"):format(ns.RoleIconMarkup("TANK", 16), t),
    ("%s %d"):format(ns.RoleIconMarkup("HEALER", 16), h),
    ("%s %d"):format(ns.RoleIconMarkup("DAMAGER", 16), d),
  }
  if (fc or 0) > 0 then
    compParts[#compParts + 1] = ("%s %d"):format(ns.RoleIconMarkup("FC", 16), fc)
  end
  activePane.compText:SetText(("%s   (%d/%d)"):format(table.concat(compParts, "  "), plyrCnt, S.maxParties * ns.PARTY_SIZE))
  activePane.roleDD:GenerateMenu()

  -- Banner: pending kick OR invite suggestion OR in BG OR active verdict/countdown OR compact readiness strip
  local kick = ns.GetPendingKick()
  local sug = (not kick) and ns.GetPendingSuggestion() or nil
  local go = ns.attempt
  local showVerdict = go and go.text
  if showVerdict and (go.verdict == "no" or go.verdict == "wrong" or go.verdict == "missing" or go.verdict == "redo")
    and ns.AllLeadersReadyForRequeue and ns.AllLeadersReadyForRequeue() then
    -- Leaders already left queue and reopened their battlemasters, so show live readiness again.
    showVerdict = false
  end
  activePane.bannerMode = nil
  if kick then
    activePane.bannerMode = "kick"
    activePane.bannerText:SetText(YELLOW_FONT_COLOR:WrapTextInColorCode(("%s asks to remove %s from Party %d."):format(
      ns.Display(kick.from), ns.Display(kick.target), S.mySlot or 1)))
    activePane.kickAccept:SetText("Remove")
    activePane.kickAccept:Show()
    activePane.kickDismiss:Show()
  elseif sug then
    activePane.bannerMode = "suggest"
    activePane.bannerText:SetText(YELLOW_FONT_COLOR:WrapTextInColorCode(("%s suggests inviting %s to Party %d."):format(
      ns.Display(sug.from), ns.Display(sug.target), sug.slot or S.mySlot or 1)))
    activePane.kickAccept:SetText("Invite")
    activePane.kickAccept:Show()
    activePane.kickDismiss:Show()
  elseif S.inBattle then
    activePane.bannerText:SetText(GREEN_FONT_COLOR:WrapTextInColorCode(S.insideSummary or "In battleground. Counting players."))
  elseif showVerdict then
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
    activePane.bannerText:SetText(NORMAL_FONT_COLOR:WrapTextInColorCode(("Queueing in %d s (%d/%d armed). Keep battlemaster open."):format(
      left, armedN, totalN)))
  else
    local chk = ns.GetReadinessChecks()
    if chk then
      local issues = {}
      if not chk.partiesOk then issues[#issues + 1] = FormatCheckItem(false, chk.partiesLabel) end
      if not chk.bmOk then issues[#issues + 1] = FormatCheckItem(false, chk.bmLabel) end
      if not chk.healthOk then issues[#issues + 1] = FormatCheckItem(false, chk.healthLabel) end
      if chk.partiesOk and not chk.clocksOk then issues[#issues + 1] = FormatCheckItem(false, chk.clocksLabel) end
      if chk.pingAdvice and not chk.pingAdvice.ok then
        local pCol = chk.pingAdvice.step >= 2 and ORANGE_FONT_COLOR or YELLOW_FONT_COLOR
        issues[#issues + 1] = pCol:WrapTextInColorCode(chk.pingAdvice.label)
      end
      if #issues == 0 then
        activePane.bannerText:SetText(OK_MARK .. " " .. GREEN_FONT_COLOR:WrapTextInColorCode(
          ("Ready to queue (%s, %s)."):format(chk.bmLabel, chk.clocksLabel:lower())))
      else
        activePane.bannerText:SetText(table.concat(issues, "   "))
      end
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
      col.hdr.line:SetAlpha(isTarget and 0.20 or 0)
      local targetSuffix = isTarget and (" " .. NORMAL_FONT_COLOR:WrapTextInColorCode("(Target)")) or ""
      if p and p.leader then
        local ldrClass = members[1] and members[1].class or nil
        col.hdr.title:SetText(("Party %d: %s%s"):format(k, ns.ClassColored(ldrClass, ns.Display(p.leader)), targetSuffix))
        local countCol = #members >= ns.PARTY_SIZE and GREEN_FONT_COLOR or HIGHLIGHT_FONT_COLOR
        col.hdr.count:SetText(countCol:WrapTextInColorCode(("%d/%d"):format(#members, ns.PARTY_SIZE)))
        col.syncText:SetText(ns.PeerSyncLabel(p.leader))
      else
        col.hdr.title:SetText(GRAY_FONT_COLOR:WrapTextInColorCode(("Party %d: Open"):format(k)) .. targetSuffix)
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
          r.badge:ClearAllPoints()
          if rcAtlas then
            r.readyIcon:SetAtlas(rcAtlas)
            r.readyIcon:Show()
            r.badge:SetPoint("RIGHT", r.readyIcon, "LEFT", -4, 0)
          else
            r.readyIcon:Hide()
            r.badge:SetPoint("RIGHT", -4, 0)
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
          r.readyIcon:Hide()
          r.badge:ClearAllPoints()
          r.badge:SetPoint("RIGHT", -4, 0)
          r.spec:SetText("")
          r.badge:SetText("")
          if i == 1 and not (p and p.leader) then
            r.name:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("Share session ID for a party leader."))
          else
            r.name:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("Open slot."))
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

  -- Applicants and Bench
  local wl = S.waitlist or {}
  local isLeader = ns.IsPartyLeaderInSession()
  activePane.wlTitle:SetText(#wl > 0 and ("Applicants and Bench (%d)"):format(#wl) or "Applicants and Bench")
  activePane.wlEmpty:SetShown(#wl == 0)

  local myBenchPos, myMode
  local benchIdx = 0
  for _, w in ipairs(wl) do
    local isBench = (w.mode == "bench" or w.mode == "waitlist")
    if isBench then benchIdx = benchIdx + 1 end
    if w.name == ns.me then
      myMode = isBench and "bench" or "apply"
      myBenchPos = isBench and benchIdx or nil
      break
    end
  end
  if myMode == "bench" and myBenchPos then
    activePane.wlHint:SetText(("You are #%d on the bench."):format(myBenchPos))
  elseif myMode == "apply" then
    activePane.wlHint:SetText("Application sent.")
  elseif isLeader then
    activePane.wlHint:SetText("Click Invite or right-click to pick a party.")
  else
    activePane.wlHint:SetText("First come, first served.")
  end

  local wy = -4 -- Statistics list native 4 px top offset (design.md Lists)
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

  local benchNum = 0
  for idx, w in ipairs(wl) do
    local r = AcquireWaitRow(idx)
    r.entry = w
    r:ClearAllPoints()
    r:SetPoint("TOPLEFT", 0, wy)
    r:SetPoint("TOPRIGHT", 0, wy)

    r.roleIcon:SetAtlas(ns.RoleIconAtlas(w.role))

    local isBench = (w.mode == "bench" or w.mode == "waitlist")
    local prefix
    if isBench then
      benchNum = benchNum + 1
      prefix = GRAY_FONT_COLOR:WrapTextInColorCode(("Bench #%d"):format(benchNum))
    else
      prefix = NORMAL_FONT_COLOR:WrapTextInColorCode("Apply")
    end
    local specStr = ns.ShortSpec(w.spec)
    local tag = specStr ~= "" and (", " .. specStr) or ""
    r.name:SetText(("%s  %s%s"):format(prefix, ns.ClassColored(w.class, ns.Display(w.name)), tag))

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

  -- Inset bottom row controls (Add / Suggest + non-leader session chat)
  local inPartyMember = S.mySlot ~= nil
  activePane.addBox:SetShown(inPartyMember)
  activePane.targetDD:SetShown(inPartyMember)
  activePane.addBtn:SetShown(inPartyMember)
  activePane.sayBox:SetShown(not isLeader)
  if inPartyMember then
    activePane.addBtn:SetText(isLeader and ADD or "Suggest")
    activePane.addBox.Instructions:SetText(isLeader and "Add player name." or "Suggest player name.")
    activePane.targetDD:GenerateMenu()
  end
  if not isLeader then
    local actionY = PADDING + ROW / 2
    activePane.sayBox:ClearAllPoints()
    if inPartyMember then
      activePane.sayBox:SetPoint("LEFT", activePane.addBtn, "RIGHT", GAP + 5, 0)
    else
      activePane.sayBox:SetPoint("LEFT", activePane, "BOTTOMLEFT", PADDING + 5, actionY)
    end
    activePane.sayBox:SetPoint("RIGHT", activePane, "BOTTOMRIGHT", -(PADDING + 5), actionY)
  end
end

-- Tab 3: LFG Pane (Solo Sign-Up / Session Recruiting LFM + Players Looking) --------------------------------------

local LFG_LEFT_W = BROWSER_LIST_W -- 360
local LFG_RIGHT_X = BROWSER_DETAIL_X -- 368
local LFG_RIGHT_W = BROWSER_DETAIL_W -- 536
local LFG_COL_H = INSET_H - 2 * PADDING -- 440

local lfgBar = {}
local lfgRows = {}
local needRows = {}
local lfgFilter = { role = "ALL", matchesOnly = false }
local needDraft = { role = "HEALER", class = "ANY" }

local NEED_ROLES = {
  { key = "HEALER", label = HEALER },
  { key = "DAMAGER", label = DAMAGER },
  { key = "TANK", label = TANK },
  { key = "FC", label = "Flag Carrier" },
  { key = "ANY", label = "Any Role" },
}

local function NeedRoleName(role)
  for _, def in ipairs(NEED_ROLES) do
    if def.key == role then return def.label end
  end
  return "Any Role"
end

local function BuildLfgPane(win, parent)
  local pane = CreateFrame("Frame", nil, parent)
  pane:SetAllPoints()
  pane:Hide()

  -- Left column (360 px): Solo LFG Sign-Up when not in a session, or Session Recruiting (LFM) when in a session.
  local leftCol = CreateFrame("Frame", nil, pane)
  leftCol:SetPoint("TOPLEFT", 0, 0)
  leftCol:SetSize(LFG_LEFT_W, INSET_H)

  local vDiv = CreateVerticalDivider(pane)
  vDiv:SetPoint("TOPLEFT", LFG_LEFT_W + 3, -PADDING)
  vDiv:SetHeight(LFG_COL_H)

  -- Left View A: Solo Sign-Up
  local solo = CreateFrame("Frame", nil, leftCol)
  solo:SetAllPoints()
  pane.solo = solo

  local soloTitle = CreateText(solo, GameFontNormal)
  soloTitle:SetPoint("TOPLEFT", PADDING, -PADDING)
  soloTitle:SetText("Sign Up for Premades")

  local soloDiv = CreateHorizontalDivider(solo)
  soloDiv:SetPoint("TOPLEFT", PADDING, -32)
  soloDiv:SetPoint("TOPRIGHT", -PADDING, -32)

  local roleHdr = CreateText(solo, GameFontNormal)
  roleHdr:SetPoint("TOPLEFT", PADDING, -44)
  roleHdr:SetText(ROLE)

  solo.roleRadios = {}
  local rTank = CreateRadio(solo, ns.ROLE_NAMES.TANK)
  local rHealer = CreateRadio(solo, ns.ROLE_NAMES.HEALER)
  local rDps = CreateRadio(solo, ns.ROLE_NAMES.DAMAGER)
  local rFc = CreateRadio(solo, ns.ROLE_NAMES.FC)
  local leftColSpan = math.max(rTank.text:GetStringWidth(), rDps.text:GetStringWidth())
  local roleCol2 = math.ceil((28 + leftColSpan + PADDING) / 8) * 8
  rTank:SetPoint("LEFT", solo, "TOPLEFT", PADDING + 3, -72)
  rHealer:SetPoint("LEFT", solo, "TOPLEFT", PADDING + roleCol2 + 3, -72)
  rDps:SetPoint("LEFT", solo, "TOPLEFT", PADDING + 3, -104)
  rFc:SetPoint("LEFT", solo, "TOPLEFT", PADDING + roleCol2 + 3, -104)

  local radioMap = { TANK = rTank, HEALER = rHealer, DAMAGER = rDps, FC = rFc }
  for roleKey, radio in pairs(radioMap) do
    solo.roleRadios[roleKey] = radio
    radio:SetScript("OnClick", function()
      PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
      ns.lfgForm.role = roleKey
      ns.SetMyRole(roleKey)
      if ns.IsLfgActive() then ns.StartLfg({ role = roleKey }) end
      ns.Refresh()
    end)
    HookTooltip(radio, function(tooltip)
      GameTooltip_SetTitle(tooltip, ns.ROLE_NAMES[roleKey])
      GameTooltip_AddNormalLine(tooltip, "Sets the role leaders see on your LFG listing.")
    end)
  end

  local bgHdr = CreateText(solo, GameFontNormal)
  bgHdr:SetPoint("TOPLEFT", PADDING, -132)
  bgHdr:SetText(BATTLEGROUND)

  solo.bgChecks = {}
  for idx, bgName in ipairs(ns.Battlegrounds()) do
    if idx <= 3 then
      local cb = CreateFrame("CheckButton", nil, solo, "CheckboxWithLabelTemplate")
      cb:SetSize(24, 24)
      cb:SetPoint("TOPLEFT", PADDING, -156 - (idx - 1) * 32)
      cb.Text:SetFontObject(GameFontHighlight)
      cb.Text:ClearAllPoints()
      cb.Text:SetPoint("LEFT", cb, "RIGHT", 4, 0)
      cb.Text:SetText(bgName)
      cb:SetHitRectInsets(0, -math.ceil(cb.Text:GetStringWidth() + 4), 0, 0)
      cb.bgName = bgName
      cb:SetScript("OnClick", function(self)
        ns.lfgForm.bgs[bgName] = self:GetChecked() and true or nil
        if ns.IsLfgActive() then ns.StartLfg({ bgs = ns.lfgForm.bgs }) end
        ns.Refresh()
      end)
      HookTooltip(cb, function(tooltip)
        GameTooltip_SetTitle(tooltip, bgName)
        GameTooltip_AddNormalLine(tooltip, "Shows this battleground on your LFG listing. Leave all unchecked for any battleground.")
      end)
      solo.bgChecks[#solo.bgChecks + 1] = cb
    end
  end

  local bgHint = CreateText(solo, GameFontDisable)
  bgHint:SetPoint("TOPLEFT", PADDING, -252)
  bgHint:SetPoint("TOPRIGHT", -PADDING, -252)
  bgHint:SetText("Leave all unchecked for any battleground.")

  local noteHdr = CreateText(solo, GameFontNormal)
  noteHdr:SetPoint("TOPLEFT", PADDING, -276)
  noteHdr:SetText(LABEL_NOTE)

  solo.noteBox = CreateHintBox(solo, "Optional note (voice, exp).", LFG_LEFT_W - 2 * PADDING - 10)
  solo.noteBox:SetPoint("LEFT", solo, "TOPLEFT", PADDING + 5, -308)
  solo.noteBox:SetMaxLetters(32)
  solo.noteBox:SetScript("OnTextChanged", function(self, userInput)
    if userInput then ns.lfgForm.note = strtrim(self:GetText() or "") end
  end)
  solo.noteBox:SetScript("OnEnterPressed", function(self)
    ns.lfgForm.note = strtrim(self:GetText() or "")
    self:ClearFocus()
    if ns.IsLfgActive() then ns.StartLfg({ note = ns.lfgForm.note }) end
  end)
  solo.noteBox:SetScript("OnEscapePressed", EditBox_ClearFocus)
  HookTooltip(solo.noteBox, function(tooltip)
    GameTooltip_SetTitle(tooltip, LABEL_NOTE)
    GameTooltip_AddNormalLine(tooltip, "Shown on your LFG row so party leaders know your experience or voice status.")
  end)

  local prevHdr = CreateText(solo, GameFontNormal)
  prevHdr:SetPoint("TOPLEFT", PADDING, -340)
  prevHdr:SetText("Your Listing")

  local prevDiv = CreateHorizontalDivider(solo)
  prevDiv:SetPoint("TOPLEFT", PADDING, -356)
  prevDiv:SetPoint("TOPRIGHT", -PADDING, -356)

  solo.previewTop = CreateText(solo, GameFontHighlight)
  solo.previewTop:SetPoint("TOPLEFT", PADDING, -368)
  solo.previewTop:SetPoint("TOPRIGHT", -PADDING, -368)
  solo.previewTop:SetWordWrap(false)

  solo.previewSub = CreateText(solo, GameFontDisable)
  solo.previewSub:SetPoint("TOPLEFT", PADDING, -388)
  solo.previewSub:SetPoint("TOPRIGHT", -PADDING, -388)
  solo.previewSub:SetWordWrap(false)

  solo.statusText = CreateText(solo, GameFontHighlight)
  solo.statusText:SetPoint("TOPLEFT", PADDING, -412)
  solo.statusText:SetPoint("TOPRIGHT", -PADDING, -412)
  solo.statusText:SetWordWrap(false)

  -- Left View B: Session Recruiting (LFM & Needed Roles/Classes)
  local rec = CreateFrame("Frame", nil, leftCol)
  rec:SetAllPoints()
  rec:Hide()
  pane.recruit = rec

  local recTitle = CreateText(rec, GameFontNormal)
  recTitle:SetPoint("TOPLEFT", PADDING, -PADDING)
  recTitle:SetText("Session Recruiting")

  local recDiv = CreateHorizontalDivider(rec)
  recDiv:SetPoint("TOPLEFT", PADDING, -32)
  recDiv:SetPoint("TOPRIGHT", -PADDING, -32)

  rec.lfmCheck = CreateFrame("CheckButton", nil, rec, "CheckboxWithLabelTemplate")
  rec.lfmCheck:SetSize(24, 24)
  rec.lfmCheck:SetPoint("TOPLEFT", PADDING, -44)
  rec.lfmCheck.Text:SetFontObject(GameFontHighlight)
  rec.lfmCheck.Text:ClearAllPoints()
  rec.lfmCheck.Text:SetPoint("LEFT", rec.lfmCheck, "RIGHT", 4, 0)
  rec.lfmCheck.Text:SetText("Mark Session as LFM")
  rec.lfmCheck:SetHitRectInsets(0, -math.ceil(rec.lfmCheck.Text:GetStringWidth() + 4), 0, 0)
  rec.lfmCheck:SetMotionScriptsWhileDisabled(true)
  rec.lfmCheck:SetScript("OnClick", function(self)
    ns.SetSessionLfm(self:GetChecked() and true or false)
  end)
  HookTooltip(rec.lfmCheck, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, "Mark Session as LFM")
    GameTooltip_AddNormalLine(tooltip, "Advertises your session as looking for more players on Sessions and highlights matching LFG players.")
    if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, "Only the session host can change LFM settings.") end
  end)

  rec.lfmHint = CreateText(rec, GameFontDisable)
  rec.lfmHint:SetPoint("TOPLEFT", PADDING, -72)
  rec.lfmHint:SetPoint("TOPRIGHT", -PADDING, -72)
  rec.lfmHint:SetSpacing(4)
  rec.lfmHint:SetText("Shows what your session needs so solo players know they can apply.")

  local needsHdr = CreateText(rec, GameFontNormal)
  needsHdr:SetPoint("TOPLEFT", PADDING, -116)
  needsHdr:SetText("Needed Roles and Classes")

  local needsDiv = CreateHorizontalDivider(rec)
  needsDiv:SetPoint("TOPLEFT", PADDING, -132)
  needsDiv:SetPoint("TOPRIGHT", -PADDING, -132)

  rec.roleDD = CreateDropdown(rec, 128)
  rec.roleDD:SetPoint("TOPLEFT", PADDING, -144)
  rec.roleDD:SetupMenu(function(_, root)
    root:CreateTitle(ROLE)
    for _, def in ipairs(NEED_ROLES) do
      local text = def.key ~= "ANY" and (ns.RoleIconMarkup(def.key, 16) .. " " .. def.label) or def.label
      local radio = root:CreateRadio(text, function() return needDraft.role == def.key end, function()
        needDraft.role = def.key
        rec.roleDD:GenerateMenu()
      end)
      radio:SetTooltip(function(tooltip)
        GameTooltip_SetTitle(tooltip, def.label)
        GameTooltip_AddNormalLine(tooltip, "Selects this role for the next needed slot.")
      end)
    end
  end)
  rec.roleDD:SetSelectionText(function()
    if needDraft.role ~= "ANY" then
      return ns.RoleIconMarkup(needDraft.role, 16) .. " " .. NeedRoleName(needDraft.role)
    end
    return NeedRoleName(needDraft.role)
  end)
  HookTooltip(rec.roleDD, function(tooltip)
    GameTooltip_SetTitle(tooltip, ROLE)
    GameTooltip_AddNormalLine(tooltip, "Picks the role your session needs.")
  end)

  rec.classDD = CreateDropdown(rec, 128)
  rec.classDD:SetPoint("LEFT", rec.roleDD, "RIGHT", GAP, 0)
  rec.classDD:SetupMenu(function(_, root)
    root:CreateTitle(CLASS)
    local anyRadio = root:CreateRadio("Any Class", function() return needDraft.class == "ANY" end, function()
      needDraft.class = "ANY"
      rec.classDD:GenerateMenu()
    end)
    anyRadio:SetTooltip(function(tooltip)
      GameTooltip_SetTitle(tooltip, "Any Class")
      GameTooltip_AddNormalLine(tooltip, "Matches any class for the selected role.")
    end)
    root:CreateDivider()
    for _, cls in ipairs(ns.CLASSES) do
      local radio = root:CreateRadio(ns.ClassColored(cls, ns.ClassName(cls)), function() return needDraft.class == cls end, function()
        needDraft.class = cls
        rec.classDD:GenerateMenu()
      end)
      radio:SetTooltip(function(tooltip)
        GameTooltip_SetTitle(tooltip, ns.ClassName(cls))
        GameTooltip_AddNormalLine(tooltip, "Matches only this class for the selected role.")
      end)
    end
  end)
  rec.classDD:SetSelectionText(function()
    if needDraft.class == "ANY" then return "Any Class" end
    return ns.ClassColored(needDraft.class, ns.ClassName(needDraft.class))
  end)
  HookTooltip(rec.classDD, function(tooltip)
    GameTooltip_SetTitle(tooltip, CLASS)
    GameTooltip_AddNormalLine(tooltip, "Picks a specific class or any class.")
  end)

  rec.addBtn = CreateButton(rec, ADD, 56)
  rec.addBtn:SetPoint("LEFT", rec.classDD, "RIGHT", GAP, 0)
  rec.addBtn:SetScript("OnClick", function()
    ns.ChangeSessionNeed(needDraft.role, needDraft.class, 1)
  end)
  HookTooltip(rec.addBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, ADD)
    GameTooltip_AddNormalLine(tooltip, "Adds one needed slot for the selected role and class.")
  end)

  local needScroll = CreateFrame("ScrollFrame", nil, rec, "ScrollFrameTemplate")
  needScroll:SetPoint("TOPLEFT", PADDING, -180)
  needScroll:SetPoint("BOTTOMRIGHT", -(PADDING + GUTTER), PADDING)
  needScroll.ScrollBar:SetHideIfUnscrollable(true)
  needScroll.content = CreateFrame("Frame", nil, needScroll)
  needScroll.content:SetSize(LFG_LEFT_W - 2 * PADDING - GUTTER, 1)
  needScroll:SetScrollChild(needScroll.content)
  rec.scroll = needScroll

  rec.empty = CreateText(rec, GameFontDisable)
  rec.empty:SetPoint("TOPLEFT", needScroll, "TOPLEFT", 0, -24)
  rec.empty:SetPoint("TOPRIGHT", needScroll, "TOPRIGHT", 0, -24)
  rec.empty:SetJustifyH("CENTER")
  rec.empty:SetSpacing(4)
  rec.empty:SetText("No specific roles listed yet. Marking LFM accepts any role.")

  -- Right column (536 px): Players Looking list
  local rightCol = CreateFrame("Frame", nil, pane)
  rightCol:SetPoint("TOPLEFT", LFG_RIGHT_X, 0)
  rightCol:SetSize(LFG_RIGHT_W, INSET_H)

  pane.listTitle = CreateText(rightCol, GameFontNormal)
  pane.listTitle:SetPoint("TOPLEFT", PADDING, -PADDING)
  pane.listTitle:SetText("Players Looking")

  local filterDD = CreateFrame("DropdownButton", nil, rightCol, "WowStyle1FilterDropdownTemplate")
  filterDD.resizeToText = false
  filterDD:SetWidth(96)
  filterDD:SetPoint("TOPRIGHT", -PADDING, -12)
  filterDD:SetDefaultCallback(function()
    lfgFilter.role = "ALL"
    lfgFilter.matchesOnly = false
    ns.Refresh()
  end)
  filterDD:SetIsDefaultCallback(function()
    return lfgFilter.role == "ALL" and not lfgFilter.matchesOnly
  end)
  filterDD:SetupMenu(function(_, root)
    root:CreateTitle(ROLE)
    local allBtn = root:CreateRadio(ALL, function() return lfgFilter.role == "ALL" end, function()
      lfgFilter.role = "ALL"
      ns.Refresh()
    end)
    allBtn:SetTooltip(function(tooltip)
      GameTooltip_SetTitle(tooltip, ALL)
      GameTooltip_AddNormalLine(tooltip, "Shows players of every role.")
    end)
    for _, roleKey in ipairs(ns.ROLES) do
      local label = ns.RoleIconMarkup(roleKey, 16) .. " " .. ns.ROLE_NAMES[roleKey]
      local rBtn = root:CreateRadio(label, function() return lfgFilter.role == roleKey end, function()
        lfgFilter.role = roleKey
        ns.Refresh()
      end)
      rBtn:SetTooltip(function(tooltip)
        GameTooltip_SetTitle(tooltip, ns.ROLE_NAMES[roleKey])
        GameTooltip_AddNormalLine(tooltip, "Shows only players signed up for this role.")
      end)
    end
    root:CreateDivider()
    local matchBtn = root:CreateCheckbox("Matches Session Needs", function() return lfgFilter.matchesOnly end, function()
      lfgFilter.matchesOnly = not lfgFilter.matchesOnly
      ns.Refresh()
    end)
    matchBtn:SetEnabled(ns.session ~= nil)
    matchBtn:SetTooltip(function(tooltip)
      GameTooltip_SetTitle(tooltip, "Matches Session Needs")
      if ns.session then
        GameTooltip_AddNormalLine(tooltip, "Shows only players whose class, role and battlegrounds fit your active session.")
      else
        GameTooltip_AddErrorLine(tooltip, "Join or create a session to filter by session needs.")
      end
    end)
  end)
  HookTooltip(filterDD, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Filter")
    GameTooltip_AddNormalLine(tooltip, "Filters the Players Looking list by role or session needs.")
  end)
  if filterDD.ResetButton then
    HookTooltip(filterDD.ResetButton, function(tooltip)
      GameTooltip_SetTitle(tooltip, CLEAR_ALL)
      GameTooltip_AddNormalLine(tooltip, "Resets the LFG role and match filters.")
    end)
  end
  pane.filterDD = filterDD

  local rightDiv = CreateHorizontalDivider(rightCol)
  rightDiv:SetPoint("TOPLEFT", PADDING, -40)
  rightDiv:SetPoint("TOPRIGHT", -PADDING, -40)

  local lfgScroll = CreateFrame("ScrollFrame", nil, rightCol, "ScrollFrameTemplate")
  lfgScroll:SetPoint("TOPLEFT", PADDING, -48)
  lfgScroll:SetPoint("BOTTOMRIGHT", -(PADDING + GUTTER), PADDING)
  lfgScroll.ScrollBar:SetHideIfUnscrollable(true)
  lfgScroll.content = CreateFrame("Frame", nil, lfgScroll)
  lfgScroll.content:SetSize(LFG_RIGHT_W - 2 * PADDING - GUTTER, 1)
  lfgScroll:SetScrollChild(lfgScroll.content)
  pane.scroll = lfgScroll

  pane.empty = CreateText(rightCol, GameFontDisable)
  pane.empty:SetPoint("LEFT", lfgScroll, "LEFT", PADDING, 0)
  pane.empty:SetPoint("RIGHT", lfgScroll, "RIGHT", -PADDING, 0)
  pane.empty:SetJustifyH("CENTER")
  pane.empty:SetSpacing(4)
  pane.empty:SetText("No players in LFG yet. Sign up solo to list yourself.")

  -- Bottom stone button bar controls for Tab 3
  lfgBar.clearNeeds = CreateButton(win, "Clear Needs", 128)
  lfgBar.clearNeeds:SetPoint("LEFT", win, "BOTTOMLEFT", LEFT_EDGE, BAR_MIDDLE)
  lfgBar.clearNeeds:SetScript("OnClick", ns.ClearSessionNeeds)
  HookTooltip(lfgBar.clearNeeds, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Clear Needs")
    GameTooltip_AddNormalLine(tooltip, "Clears all specific role and class entries from your session's LFM list.")
  end)

  lfgBar.signup = CreateButton(win, "Sign Up", 128)
  lfgBar.signup:SetPoint("RIGHT", win, "BOTTOMRIGHT", RIGHT_EDGE, BAR_MIDDLE)
  lfgBar.signup:SetScript("OnClick", function()
    if ns.IsLfgActive() then
      ns.StopLfg()
    else
      ns.lfgForm.note = strtrim(solo.noteBox:GetText() or "")
      ns.StartLfg({ role = ns.lfgForm.role or ns.GetMyRole(), bgs = ns.lfgForm.bgs, note = ns.lfgForm.note })
    end
  end)
  HookTooltip(lfgBar.signup, function(tooltip, self)
    GameTooltip_SetTitle(tooltip, self:GetText())
    if ns.IsLfgActive() then
      GameTooltip_AddNormalLine(tooltip, "Removes your solo listing from the LFG tab.")
    else
      GameTooltip_AddNormalLine(tooltip, "Lists your role, level, item level and zone in LFG so session leaders can invite you.")
      if not self:IsEnabled() then GameTooltip_AddErrorLine(tooltip, "Leave your party before signing up solo in LFG.") end
    end
  end)

  lfgBar.openSession = CreateButton(win, "Open Session", 128)
  lfgBar.openSession:SetPoint("RIGHT", win, "BOTTOMRIGHT", RIGHT_EDGE, BAR_MIDDLE)
  lfgBar.openSession:SetScript("OnClick", function() ns.SelectTab(2) end)
  HookTooltip(lfgBar.openSession, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Open Session")
    GameTooltip_AddNormalLine(tooltip, "Returns to the Active Session tab.")
  end)

  return pane
end

local function AcquireNeedRow(index)
  if needRows[index] then return needRows[index] end
  local row = CreateFrame("Frame", nil, lfgPane.recruit.scroll.content)
  row:SetHeight(PLAYER_H)
  row.line = CreateHoverLine(row)
  row:EnableMouse(true)
  row:SetScript("OnEnter", function(self) self.line:SetAlpha(0.10) end)
  row:SetScript("OnLeave", function(self) self.line:SetAlpha(0) end)

  row.removeBtn = CreateFrame("Button", nil, row, "UIPanelCloseButtonNoScripts")
  row.removeBtn:SetSize(PLAYER_H, PLAYER_H)
  row.removeBtn:SetPoint("RIGHT", 0, 0)
  HookTooltip(row.removeBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, REMOVE)
    GameTooltip_AddNormalLine(tooltip, "Removes this role entry from your session needs.")
  end)

  row.plusBtn = CreateButton(row, "+", 24, PLAYER_H)
  row.plusBtn:SetPoint("RIGHT", row.removeBtn, "LEFT", -4, 0)
  HookTooltip(row.plusBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Increase Count")
    GameTooltip_AddNormalLine(tooltip, "Adds one more needed slot for this role.")
  end)

  row.minusBtn = CreateButton(row, "-", 24, PLAYER_H)
  row.minusBtn:SetPoint("RIGHT", row.plusBtn, "LEFT", -4, 0)
  HookTooltip(row.minusBtn, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Decrease Count")
    GameTooltip_AddNormalLine(tooltip, "Removes one needed slot for this role.")
  end)

  row.label = CreateText(row, GameFontHighlight)
  row.label:SetPoint("LEFT", 4, 0)
  row.label:SetPoint("RIGHT", row.minusBtn, "LEFT", -GAP, 0)
  row.label:SetWordWrap(false)

  needRows[index] = row
  return row
end

local function AcquireLfgRow(index)
  if lfgRows[index] then return lfgRows[index] end
  local row = CreateFrame("Button", nil, lfgPane.scroll.content)
  row:SetHeight(SESSION_ROW_H)
  row.line = CreateHoverLine(row)

  row.roleIcon = row:CreateTexture(nil, "ARTWORK")
  row.roleIcon:SetSize(16, 16)
  row.roleIcon:SetPoint("TOPLEFT", 8, -8)

  row.actionBtn = CreateButton(row, INVITE, 72)
  row.actionBtn:SetPoint("RIGHT", -8, 0)
  HookTooltip(row.actionBtn, function(tooltip, self)
    local isInv = self:GetText() == INVITE
    GameTooltip_SetTitle(tooltip, self:GetText())
    GameTooltip_AddNormalLine(tooltip, isInv
      and "Invites this player into your party or session."
      or "Suggests this player to your session's party leaders.")
  end)

  row.whisperBtn = CreateWhisperButton(row, 72)
  row.whisperBtn:SetPoint("RIGHT", row.actionBtn, "LEFT", -GAP, 0)

  row.top = CreateText(row, GameFontHighlight)
  row.top:SetPoint("TOPLEFT", row.roleIcon, "TOPRIGHT", 4, 0)
  row.top:SetPoint("TOPRIGHT", row, "TOPRIGHT", -168, -8)
  row.top:SetWordWrap(false)

  row.bottom = CreateText(row, GameFontDisable)
  row.bottom:SetPoint("TOPLEFT", 8, -28)
  row.bottom:SetPoint("TOPRIGHT", row, "TOPRIGHT", -168, -28)
  row.bottom:SetWordWrap(false)

  row:SetScript("OnClick", function(self)
    if self.entry then ShowCheckPvP(self.entry.name) end
  end)
  row:SetScript("OnEnter", function(self)
    self.line:SetAlpha(0.10)
    local e = self.entry
    if not e then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip_SetTitle(GameTooltip, ns.Display(e.name))
    local clsSpec = (e.spec and e.spec ~= "" and (e.spec .. " ") or "") .. ns.ClassName(e.class)
    GameTooltip_AddColoredDoubleLine(GameTooltip, ROLE, ("%s (%s)"):format(ns.ROLE_NAMES[e.role] or e.role, clsSpec), NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
    if (e.level or 0) > 0 then
      local stats = ("%s %d"):format(LEVEL, e.level)
      if (e.ilvl or 0) > 0 then stats = stats .. (", %s %d"):format(ITEM_LEVEL_ABBR, e.ilvl) end
      if (e.rank or 0) > 0 then stats = stats .. (", Rank %d"):format(e.rank) end
      GameTooltip_AddNormalLine(GameTooltip, stats)
    end
    if e.zone and e.zone ~= "" then
      GameTooltip_AddColoredDoubleLine(GameTooltip, ZONE, e.zone, NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
    end
    GameTooltip_AddColoredDoubleLine(GameTooltip, BATTLEGROUND, ns.FormatBgSet(e.bgs), NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
    if e.note and e.note ~= "" then
      GameTooltip_AddColoredDoubleLine(GameTooltip, LABEL_NOTE, e.note, NORMAL_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
    end
    if e.matchesSession then
      GameTooltip_AddColoredLine(GameTooltip, "Matches your active session needs.", GREEN_FONT_COLOR)
    end
    GameTooltip_AddInstructionLine(GameTooltip, "Click to copy Check PvP link.")
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", function(self)
    self.line:SetAlpha(0)
    GameTooltip_Hide()
  end)

  lfgRows[index] = row
  return row
end

local function RefreshLfgPane()
  local S = ns.session
  local hasSession = S ~= nil
  local isHost = hasSession and ns.IsSessionHost()
  lfgPane.solo:SetShown(not hasSession)
  lfgPane.recruit:SetShown(hasSession)

  if not hasSession then
    local solo = lfgPane.solo
    local role = ns.lfgForm.role or ns.GetMyRole()
    ns.lfgForm.role = role
    for key, radio in pairs(solo.roleRadios) do
      radio:SetChecked(role == key)
    end
    for _, cb in ipairs(solo.bgChecks) do
      cb:SetChecked(ns.lfgForm.bgs[cb.bgName] == true)
    end
    if not solo.noteBox:HasFocus() then
      solo.noteBox:SetText(ns.lfgForm.note or "")
    end

    local spec = ns.ShortSpec(ns.GetMySpec())
    local specTag = spec ~= "" and (", " .. spec) or ""
    local ilvl = ns.GetMyItemLevel()
    local lvl = UnitLevel("player") or 60
    local rank = ns.GetMyPvPRank()
    local zone = ns.GetMyZone()
    solo.previewTop:SetText(("%s %s%s, %s %d%s"):format(
      ns.RoleIconMarkup(role, 16), ns.ClassColored(ns.class, ns.Display(ns.me)), specTag,
      LEVEL, lvl, ilvl > 0 and (", %s %d"):format(ITEM_LEVEL_ABBR, ilvl) or ""))
    local subParts = {}
    if zone ~= "" then subParts[#subParts + 1] = ZONE .. ": " .. zone end
    if rank > 0 then subParts[#subParts + 1] = ("Rank %d"):format(rank) end
    subParts[#subParts + 1] = ns.FormatBgSet(ns.lfgForm.bgs)
    solo.previewSub:SetText(table.concat(subParts, ", "))

    if ns.IsLfgActive() then
      local mins = math.floor((GetTime() - (ns.lfgSelf.since or GetTime())) / 60)
      local age = mins > 0 and ("%d min"):format(mins) or "just now"
      solo.statusText:SetText(GREEN_FONT_COLOR:WrapTextInColorCode(("Signed up in LFG (%s)."):format(age)))
    elseif ns.group.InGroup() then
      solo.statusText:SetText(ORANGE_FONT_COLOR:WrapTextInColorCode("Leave your party to sign up solo."))
    else
      solo.statusText:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("Not signed up yet."))
    end
  else
    local rec = lfgPane.recruit
    rec.lfmCheck:SetChecked(S.lfm == true)
    rec.lfmCheck:SetEnabled(isHost)
    rec.roleDD:SetShown(isHost)
    rec.classDD:SetShown(isHost)
    rec.addBtn:SetShown(isHost)
    rec.scroll:ClearAllPoints()
    rec.scroll:SetPoint("TOPLEFT", PADDING, isHost and -180 or -144)
    rec.scroll:SetPoint("BOTTOMRIGHT", -(PADDING + GUTTER), PADDING)
    if isHost then
      rec.roleDD:GenerateMenu()
      rec.classDD:GenerateMenu()
    end

    local needs = S.needs or {}
    rec.empty:SetShown(#needs == 0)
    local ny = -4
    for idx, e in ipairs(needs) do
      local r = AcquireNeedRow(idx)
      r:ClearAllPoints()
      r:SetPoint("TOPLEFT", 0, ny)
      r:SetPoint("TOPRIGHT", 0, ny)
      r.label:SetText(ns.FormatNeedEntry(e, true, true))
      r.minusBtn:SetShown(isHost)
      r.plusBtn:SetShown(isHost)
      r.removeBtn:SetShown(isHost)
      r.label:ClearAllPoints()
      r.label:SetPoint("LEFT", 4, 0)
      if isHost then
        r.label:SetPoint("RIGHT", r.minusBtn, "LEFT", -GAP, 0)
        r.minusBtn:SetScript("OnClick", function() ns.ChangeSessionNeed(e.role, e.class, -1) end)
        r.plusBtn:SetScript("OnClick", function() ns.ChangeSessionNeed(e.role, e.class, 1) end)
        r.removeBtn:SetScript("OnClick", function() ns.ChangeSessionNeed(e.role, e.class, -(e.count or 1)) end)
      else
        r.label:SetPoint("RIGHT", -4, 0)
      end
      r:Show()
      ny = ny - PLAYER_H - ROW_SPACING
    end
    for i = #needs + 1, #needRows do needRows[i]:Hide() end
    rec.scroll.content:SetHeight(math.max(1, -ny))
  end

  -- Right column: Players Looking
  local allPlayers = ns.GetLfgPlayers()
  local filtered = {}
  for _, e in ipairs(allPlayers) do
    local roleOk = (lfgFilter.role == "ALL" or e.role == lfgFilter.role)
    local matchOk = (not lfgFilter.matchesOnly) or (not hasSession) or e.matchesSession
    if roleOk and matchOk then
      filtered[#filtered + 1] = e
    end
  end

  lfgPane.listTitle:SetText(#filtered > 0 and ("Players Looking (%d)"):format(#filtered) or "Players Looking")
  lfgPane.empty:SetShown(#filtered == 0)
  if #allPlayers > 0 and #filtered == 0 then
    lfgPane.empty:SetText("No players match the current filter.")
  else
    lfgPane.empty:SetText("No players in LFG yet. Sign up solo to list yourself.")
  end

  local now = GetTime()
  local canInvite = (hasSession and ns.IsPartyLeaderInSession()) or (not hasSession and ns.group.IsLeader() and not ns.group.InRaid())
  local canSuggest = hasSession and (S.mySlot ~= nil) and not ns.IsPartyLeaderInSession()
  local y = -4
  for idx, e in ipairs(filtered) do
    local r = AcquireLfgRow(idx)
    r.entry = e
    r:ClearAllPoints()
    r:SetPoint("TOPLEFT", 0, y)
    r:SetPoint("TOPRIGHT", 0, y)

    r.roleIcon:SetAtlas(ns.RoleIconAtlas(e.role))

    local isMe = (e.name == ns.me)
    local showAction = (not isMe) and (canInvite or canSuggest)
    local showWhisper = not isMe

    r.actionBtn:SetShown(showAction)
    if showAction then
      r.actionBtn:SetText(canInvite and INVITE or "Suggest")
      r.actionBtn:SetScript("OnClick", function() ns.InviteFromLfg(e.name) end)
    end

    r.whisperBtn:SetShown(showWhisper)
    if showWhisper then
      r.whisperBtn:SetTarget(e.name)
      r.whisperBtn:ClearAllPoints()
      if showAction then
        r.whisperBtn:SetPoint("RIGHT", r.actionBtn, "LEFT", -GAP, 0)
      else
        r.whisperBtn:SetPoint("RIGHT", -8, 0)
      end
    end

    local rightOffset = (showAction and showWhisper) and -(8 + 72 + GAP + 72 + GAP)
      or (showWhisper or showAction) and -(8 + 72 + GAP)
      or -8
    r.top:ClearAllPoints()
    r.top:SetPoint("TOPLEFT", r.roleIcon, "TOPRIGHT", 4, 0)
    r.top:SetPoint("TOPRIGHT", r, "TOPRIGHT", rightOffset, -8)
    r.bottom:ClearAllPoints()
    r.bottom:SetPoint("TOPLEFT", 8, -28)
    r.bottom:SetPoint("TOPRIGHT", r, "TOPRIGHT", rightOffset, -28)

    local topParts = { ns.ClassColored(e.class, ns.Display(e.name)) }
    local spec = ns.ShortSpec(e.spec)
    if spec ~= "" then topParts[#topParts + 1] = spec end
    if (e.level or 0) > 0 then topParts[#topParts + 1] = ("%s %d"):format(LEVEL, e.level) end
    if (e.ilvl or 0) > 0 then topParts[#topParts + 1] = ("%s %d"):format(ITEM_LEVEL_ABBR, e.ilvl) end
    if (e.rank or 0) > 0 then topParts[#topParts + 1] = ("R%d"):format(e.rank) end
    local matchTag = e.matchesSession and ("  " .. GREEN_FONT_COLOR:WrapTextInColorCode("Matches")) or ""
    r.top:SetText(table.concat(topParts, ", ") .. matchTag)

    local mins = math.floor((now - (e.since or now)) / 60)
    local subParts = {}
    if e.zone and e.zone ~= "" then subParts[#subParts + 1] = e.zone end
    subParts[#subParts + 1] = ns.FormatBgSet(e.bgs)
    subParts[#subParts + 1] = mins > 0 and ("%d min"):format(mins) or "Just now"
    if e.note and e.note ~= "" then subParts[#subParts + 1] = e.note end
    r.bottom:SetText(table.concat(subParts, ", "))

    r:Show()
    y = y - SESSION_ROW_H - ROW_SPACING
  end
  for i = #filtered + 1, #lfgRows do lfgRows[i]:Hide() end
  lfgPane.scroll.content:SetHeight(math.max(1, -y))
end

-- Tab Switching & Bottom Bar Layout ------------------------------------------------------------------------------

local function UpdateBottomBar()
  local member = ns.member == true
  local onSessions = member and activeTab == 1
  local S = ns.session
  local onActive = member and activeTab == 2 and S ~= nil
  local onLfg = member and activeTab == 3
  local isLeader = onActive and ns.IsPartyLeaderInSession()
  local isHostOnLfg = onLfg and S ~= nil and ns.IsSessionHost()
  local inWaitlist = false
  if onActive and not S.mySlot then
    for _, w in ipairs(S.waitlist or {}) do
      if w.name == ns.me then inWaitlist = true; break end
    end
  end
  local showJoinBench = onActive and not S.mySlot and not inWaitlist and not S.pendingJoin

  lobbyBar.create:SetShown(onSessions)

  sessionBar.leave:SetShown(onActive)
  sessionBar.leave:SetText("Leave Session")
  sessionBar.ready:SetShown(isLeader)
  sessionBar.queue:SetShown(isLeader)
  sessionBar.bench:SetShown(showJoinBench)

  lfgBar.signup:SetShown(onLfg and S == nil)
  lfgBar.openSession:SetShown(onLfg and S ~= nil)
  lfgBar.clearNeeds:SetShown(isHostOnLfg and #(S.needs or {}) > 0)
  if onLfg and S == nil then
    local active = ns.IsLfgActive()
    lfgBar.signup:SetText(active and "Stop Looking" or "Sign Up")
    lfgBar.signup:SetEnabled(active or not ns.group.InGroup())
  end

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
  if not (window and sessionsPane and activePane and lfgPane) then return end
  PanelTemplates_SetTab(window, id)
  sessionsPane:SetShown(id == 1)
  activePane:SetShown(id == 2)
  lfgPane:SetShown(id == 3)
  ns.UpdateWindow()
end

function ns.UpdateWindow()
  if not (window and sessionsPane and activePane and lfgPane) then return end
  window:SetTitle(ns.title)

  -- Community gate: anyone outside the community sees only the join view.
  local member = ns.member == true
  tab1:SetShown(member)
  tab2:SetShown(member)
  tab3:SetShown(member)
  sessionsPane:SetShown(member and activeTab == 1)
  activePane:SetShown(member and activeTab == 2)
  lfgPane:SetShown(member and activeTab == 3)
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

  -- Attic right-side live visibility, LFM and channel status
  local S = ns.session
  if S then
    local visTag = S.private
      and NORMAL_FONT_COLOR:WrapTextInColorCode("Private")
      or GREEN_FONT_COLOR:WrapTextInColorCode("Public")
    local lfmTag = S.lfm and ("  " .. GREEN_FONT_COLOR:WrapTextInColorCode("LFM")) or ""
    local num = ns.GetSessionChannelNumber()
    if num > 0 then
      atticStatus:SetText(visTag .. lfmTag .. "   " .. GREEN_FONT_COLOR:WrapTextInColorCode(("Session Chat: /%d %s"):format(num, S.channel)))
    elseif ns.sessionChannelFull then
      atticStatus:SetText(visTag .. lfmTag .. "   " .. RED_FONT_COLOR:WrapTextInColorCode("Session chat blocked (10 of 10 channels full)."))
    else
      atticStatus:SetText(visTag .. lfmTag .. "   " .. NORMAL_FONT_COLOR:WrapTextInColorCode(("Session Chat: /join %s"):format(S.channel or "")))
    end
  elseif ns.IsLfgActive() then
    atticStatus:SetText(GREEN_FONT_COLOR:WrapTextInColorCode(("Signed up in LFG as %s."):format(ns.ROLE_NAMES[ns.lfgSelf.role] or ns.lfgSelf.role)))
  elseif ns.lobbyReady then
    atticStatus:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("Connected to CPQ session directory."))
  else
    atticStatus:SetText(GRAY_FONT_COLOR:WrapTextInColorCode("Connecting to CPQ channel."))
  end

  if activeTab == 1 then
    RefreshSessionsPane()
  elseif activeTab == 2 then
    RefreshActivePane()
  else
    RefreshLfgPane()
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

  local discord = CreateEditBox(pane, 192)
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
  HookTooltip(discord, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Discord")
    GameTooltip_AddNormalLine(tooltip, ("Click the field and press %s-C to copy the invite link."):format(COPY_KEY))
  end)

  local hint = CreateText(pane, GameFontDisable)
  hint:SetPoint("TOP", discord, "BOTTOM", 0, -4)
  hint:SetText(("Discord. Click it, then press %s-C to copy."):format(COPY_KEY))

  pane.ask = CreateButton(win, "Ask to Join", 128)
  pane.ask:SetPoint("RIGHT", win, "BOTTOMRIGHT", RIGHT_EDGE, BAR_MIDDLE)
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
  HookTooltip(tab1, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Sessions")
    GameTooltip_AddNormalLine(tooltip, "Browse ongoing sessions, join by session ID or start a new 2x5 or 3x5 session.")
  end)

  tab2 = CreateFrame("Button", "CleanPvPQueueFrameTab2", frame, "PanelTopTabButtonTemplate")
  tab2:SetID(2)
  tab2:SetText("Active Session")
  tab2:SetPoint("LEFT", tab1, "RIGHT", 3, 0)
  tab2:SetScript("OnClick", function()
    PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB)
    ns.SelectTab(2)
  end)
  HookTooltip(tab2, function(tooltip)
    GameTooltip_SetTitle(tooltip, "Active Session")
    GameTooltip_AddNormalLine(tooltip, "Manage synced parties, invite from the waiting list and start the synchronized queue.")
  end)

  tab3 = CreateFrame("Button", "CleanPvPQueueFrameTab3", frame, "PanelTopTabButtonTemplate")
  tab3:SetID(3)
  tab3:SetText("LFG")
  tab3:SetPoint("LEFT", tab2, "RIGHT", 3, 0)
  tab3:SetScript("OnClick", function()
    PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB)
    ns.SelectTab(3)
  end)
  HookTooltip(tab3, function(tooltip)
    GameTooltip_SetTitle(tooltip, "LFG")
    GameTooltip_AddNormalLine(tooltip, "Sign up solo for premades, set what roles your session needs and invite looking players.")
  end)

  PanelTemplates_SetNumTabs(frame, 3)
  PanelTemplates_TabResize(tab1, 0)
  PanelTemplates_TabResize(tab2, 0)
  PanelTemplates_TabResize(tab3, 0)

  atticStatus = CreateText(frame, GameFontHighlight)
  atticStatus:SetHeight(16)
  atticStatus:SetPoint("TOPLEFT", frame, "TOPLEFT", 352, -36)
  atticStatus:SetPoint("TOPRIGHT", frame, "TOPRIGHT", RIGHT_EDGE, -36)
  atticStatus:SetJustifyH("RIGHT")
  atticStatus:SetWordWrap(false)

  sessionsPane = BuildSessionsPane(frame, frame.Inset)
  activePane = BuildActivePane(frame, frame.Inset)
  lfgPane = BuildLfgPane(frame, frame.Inset)
  joinPane = BuildJoinPane(frame, frame.Inset)
  window, ns.window = frame, frame

  activeTab = ns.session and 2 or 1
  PanelTemplates_SetTab(frame, activeTab)
  sessionsPane:SetShown(activeTab == 1)
  activePane:SetShown(activeTab == 2)
  lfgPane:SetShown(activeTab == 3)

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
