-- KOReader's progress window (a download, a long job) in CyberUI's style: the
-- title and note over a bar of cells filled as far as KOReader says, or a striped
-- bar when it does not know how far. KOReader reports the progress and asks for the
-- bar to be drawn; the window draws it again each time. A tap outside asks the same
-- question KOReader's own window would (stop or go on).

local Anatomy = require("cyberui/skin/anatomy")
local Core = require("cyberui/skin/core")
local Device = require("device")
local UIManager = require("ui/uimanager")

local Screen = Device.screen

local Skin = {}

-- Rakuyomi's download window opens a bar but never fills it: its jobs say how many
-- chapters are `downloaded`, and the window only reads `current`. It is given both.
local function feedRakuyomi()
    local Job = _G.package.loaded["BasicJobDialog"]
    if type(Job) ~= "table" or type(Job.updateWidget) ~= "function" or Job._cyberui_fed then return end
    Job._cyberui_fed = true
    local update = Job.updateWidget
    Job.updateWidget = function(dialog, data, ...)
        if type(data) == "table" and data.current == nil and type(data.downloaded) == "number" then data.current = data.downloaded end
        return update(dialog, data, ...)
    end
end

-- The card for the progress KOReader has now.
local function card(widget)
    local Dialog = require("cyberui/ui/dialog")
    local _ = require("cyberui/gettext")
    local bar = widget.progress_bar
    return Dialog.progress({ tag = _("// WORKING"), title = widget.title, text = widget.subtitle,
        value = widget.progress_bar_visible and bar and bar.percentage or nil }, Screen:getWidth())
end

Core.register({
    name = "progress",
    matches = function(widget) return Anatomy.is(widget, "ui/widget/progressbardialog") end,
    present = function(widget)
        feedRakuyomi()
        -- KOReader asks for the bar to be drawn (and forces it onto the screen, as it is
        -- busy with the job): the popup is drawn again instead
        widget.redrawProgressbar = function()
            if widget._cyber_popup then Core.redraw(widget, card(widget)) end
            UIManager:forceRePaint()
        end
        local dismiss = widget.dismissable ~= false and function() widget:onDismiss() end or nil
        return { element = card(widget), place = Core.centered, on_outside = dismiss, on_back = dismiss and function() dismiss(); return true end }
    end,
})

return Skin
