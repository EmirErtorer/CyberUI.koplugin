-- The jack-in card when a book inside a folder opens: painted at once, before
-- KOReader looks the book up, with no message over it, and the book opens
-- after it. Leaving shows home with the book's progress, which is then saved.
local H = ...
local S = 0.8
local Device = require("device")
local time = require("ui/time")

local log, t0, card_shot = {}, nil, false
local book, messages = nil, 0
local function note(what) log[#log + 1] = { what, time.to_ms(time.now() - t0) } end

H.step(1.5, function()
    -- parking off, so the book is really loaded
    require("cyberui/settings").set("park_reader", false)
    -- a folder of its own with a book in it
    local lfs = require("libs/libkoreader-lfs")
    local root = G_reader_settings:readSetting("home_dir")
    for name in lfs.dir(root) do
        if not book and name:match("%.epub$") then
            lfs.mkdir(root .. "/A folder")
            book = root .. "/A folder/A book.epub"
            require("ffi/util").copyFile(root .. "/" .. name, book)
        end
    end
    H.app().go("home")
end)
H.step(S, function()
    local UIManager = require("ui/uimanager")
    local shown = UIManager.show
    UIManager.show = function(self, widget, ...)
        if widget and widget.timeout == 0 and type(widget.text) == "string" then messages = messages + 1 end
        return shown(self, widget, ...)
    end
    local Host = require("cyberui/host")
    local paint = Host.paintTo
    Host.paintTo = function(self, ...)
        local r = paint(self, ...)
        if t0 and self.overlay and not card_shot then
            note("card painted")
            card_shot = true
            Device.screen:shot(os.getenv("CYBERUI_DRIVE_OUT") .. "/jackin-card.png")
        end
        return r
    end
    local ReaderUI = require("apps/reader/readerui")
    local show, load = ReaderUI.showReader, ReaderUI.doShowReader
    ReaderUI.showReader = function(...) note("KOReader looks the book up"); return show(...) end
    ReaderUI.doShowReader = function(...) note("book loads"); local r = load(...); note("book loaded"); return r end
    t0 = time.now()
    note("tap")
    require("cyberui/actions").open(book)
end)
H.step(3, function()
    local at = {}
    for i, e in ipairs(log) do
        H.say(string.format("%7.1f ms  %s", e[2], e[1]))
        at[e[1]] = at[e[1]] or i
    end
    H.check(at["card painted"] ~= nil, "the card is painted")
    H.check(at["card painted"] and at["KOReader looks the book up"] and at["card painted"] < at["KOReader looks the book up"],
        "before KOReader looks the book up")
    local t = H.top()
    H.check(t and t.document ~= nil, "the book opens")
    H.check(messages == 0, "KOReader's opening message stays off the card")
    H.pages = t.document:getPageCount()
    H.event("GotoPage", math.floor(H.pages / 2))
end)
H.step(S, function()
    H.event("CyberUIHome")
end)
H.step(3, function()
    H.check(H.cyberTop(), "home is back after the book closes")
    local shown = require("cyberui/data/books").state(book).percent
    local saved = require("docsettings"):open(book):readSetting("percent_finished") or 0
    H.check(shown > 0.4 and shown < 0.6, "home knows how far the book is read: " .. shown)
    H.check(math.abs(saved - shown) < 0.001, "and the same is on disk: " .. saved)
end)
