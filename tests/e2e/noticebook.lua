-- A book opened, or the reader put to sleep, while a notice is up: the book and
-- the sleep screen must come above CyberUI, which would otherwise stay on top of
-- them, hidden, painting nothing and keeping every touch to itself.

local H = ...
local UIManager = require("ui/uimanager")
local App = require("cyberui/app")
local Screensaver = require("ui/screensaver")

-- The name of the window on top of the stack.
local function top()
    local t = H.top()
    return t and t.name
end

H.step(2, function()
    G_reader_settings:saveSetting("screensaver_type", "cover")
    G_reader_settings:saveSetting("screensaver_delay", "disable")
    App.go("home")
    App.toast("NOTICE")
    Screensaver:setup()
    Screensaver:show()
    H.check(top() == "ScreenSaver", "the sleep screen is over home with a notice up, not under it: " .. tostring(top()))
    Screensaver:close()
    H.check(top() == "cyberui", "home is back after waking")
end)
H.step(.5, function()
    App.toast("NOTICE")
    require("cyberui/actions").open(require("cyberui/data/library").all()[1])
end)
H.step(3, function()
    local reader = require("apps/reader/readerui").instance
    H.check(reader ~= nil and H.top() == reader, "a book opened with a notice up is on top")
    local first
    for i = #UIManager._window_stack, 1, -1 do
        if UIManager._window_stack[i].widget.covers_fullscreen then first = UIManager._window_stack[i].widget; break end
    end
    H.check(first == reader, "and is what KOReader paints")
end)
