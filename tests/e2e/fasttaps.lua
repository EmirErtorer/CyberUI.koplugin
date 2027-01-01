-- Touches made faster than the screen can follow: a notice must not let them
-- through to what is hidden under CyberUI, a book opened while one is up must
-- come up on top, a double tap opens a book once, and a touch made before a
-- new screen was painted does not press anything on it.
local H = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local through, opened = 0, 0

-- A tap at the middle of an element, made `ago` seconds before now.
local function tap(x, y, ago)
    UIManager:sendEvent(Event:new("Gesture", { ges = "tap", pos = Geom:new({ x = x, y = y, w = 0, h = 0 }), time = time.now() - time.s(ago or 0) }))
end

H.step(1, function()
    local fm = require("apps/filemanager/filemanager").instance
    local handle = fm.handleEvent
    fm.handleEvent = function(s, ev) if ev.handler == "onGesture" then through = through + 1 end return handle(s, ev) end
    H.app().go("settings"); UIManager:forceRePaint()
    H.app().toast("a notice"); UIManager:forceRePaint()
    H.tapAt(300, 5)
    H.check(through == 0, "a touch while a notice is up stays in CyberUI")
    H.app().go("library"); UIManager:forceRePaint()
    local before = H.app().current()
    tap(40, 790, .5)
    H.check(H.app().current() == before, "a touch made before the screen was painted presses nothing on it")
    tap(40, 790)
    H.check(H.screen() == "home", "a touch made after it does")
    local ReaderUI = require("apps/reader/readerui")
    local show = ReaderUI.doShowReader
    ReaderUI.doShowReader = function(...) opened = opened + 1; return show(...) end
    H.app().toast("another notice"); UIManager:forceRePaint()
    local path = require("cyberui/data/library").all()[1]
    require("cyberui/actions").open(path)
    require("cyberui/actions").open(path)
    H.tapAt(300, 300)
end)
H.step(4, function()
    local reader = require("apps/reader/readerui").instance
    H.check(opened == 1, "a book asked for twice opens once (" .. opened .. ")")
    H.check(reader ~= nil and H.top() == reader, "a book opened while a notice is up comes up on top")
    local heard = false
    local handle = reader and reader.handleEvent
    if reader then reader.handleEvent = function(s, ev) if ev.handler == "onGesture" then heard = true end return handle(s, ev) end end
    H.tapAt(500, 400)
    H.check(heard, "the open book takes touches")
end)
