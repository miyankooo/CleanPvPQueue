local _, ns = ...

-- Golden tips for new players, one at a time on the tab they are on. Each uses Blizzard's HelpTipTemplate on an own
-- frame, since HelpTip:Show draws from a shared pool that would taint Blizzard's tips (Blizzard_SharedXML/HelpTip.lua).

local Point, Align = HelpTip.Point, HelpTip.Alignment

-- In the order a new player meets them. A tip waits until its target is on screen.
local STEPS = {
  { key = "apply", point = Point.TopEdgeCenter, align = Align.Right,
    text = "Press Apply to ask for a place in the community. It unlocks this addon." },
  { key = "ask", point = Point.TopEdgeCenter, align = Align.Right,
    text = "Press Ask to Join, and an officer whispers you an invite to the community." },

  { key = "sessionList", point = Point.RightEdgeCenter,
    text = "Pick a session to see its parties and players." },
  { key = "join", point = Point.TopEdgeCenter, align = Align.Right,
    text = "Press this button to join the selected session. A party leader brings the whole party." },
  { key = "create", point = Point.TopEdgeCenter, align = Align.Right,
    text = "Or press New Session to start your own with two or three parties." },
  { key = "lfgTab", point = Point.BottomEdgeCenter, align = Align.Left,
    text = "Open LFG to sign up solo, or to find players for your session." },

  { key = "signup", point = Point.TopEdgeCenter, align = Align.Right,
    text = "Pick your role on the left, then press Sign Up so leaders can invite you." },
  { key = "needs", point = Point.BottomEdgeCenter,
    text = "Pick a role and class, then press Add to show who your session needs." },
  { key = "players", point = Point.BottomEdgeCenter, align = Align.Left,
    text = "Players who signed up appear here. Whisper or invite them." },

  { key = "copyId", point = Point.BottomEdgeCenter, align = Align.Left,
    text = "Copy the session ID and send it to the other party leaders. They paste it on the Sessions tab." },
  { key = "nextStep", point = Point.BottomEdgeCenter,
    text = "This line always tells you what to do next." },
  { key = "find", point = Point.TopEdgeCenter,
    text = "Press Find Players to fill the open spots." },
  { key = "ready", point = Point.TopEdgeCenter,
    text = "Press Ready Check to ask every party if they are ready." },
  { key = "queue", point = Point.TopEdgeCenter, align = Align.Right,
    text = "Press Start Queue once every leader has a battlemaster window open. All parties queue together." },
}

local tip, targets, current
local replaying = false

function ns.SetupTips(window, tipTargets)
  targets = tipTargets
  tip = CreateFrame("Frame", nil, window, "HelpTipTemplate")
end

-- Shows the first unseen tip whose target is visible, and offers Next while another one waits on this tab.
function ns.UpdateTips()
  local step, more
  if replaying or not GetCVarBool("hideHelptips") then
    for _, candidate in ipairs(STEPS) do
      if not ns.db.tipsSeen[candidate.key] and targets[candidate.key]:IsVisible() then
        if step then
          more = true
          break
        end
        step = candidate
      end
    end
  end
  if step and step == current and tip:IsShown() then return end
  current = step
  tip:Hide()
  if not step then return end
  tip:Reset()
  tip:Init(tip:GetParent(), {
    text = step.text,
    targetPoint = step.point,
    alignment = step.align,
    buttonStyle = more and HelpTip.ButtonStyle.Next or HelpTip.ButtonStyle.GotIt,
    useParentStrata = true, -- stays below the addon's dialogs
    onAcknowledgeCallback = function()
      ns.db.tipsSeen[step.key] = true
      RunNextFrame(ns.UpdateTips) -- the template is still closing this tip
    end,
  }, targets[step.key])
  tip:Show()
end

function ns.ReplayTips()
  replaying = true
  wipe(ns.db.tipsSeen)
  ns.UpdateTips()
end
