-- Reader reports: Rakuyomi's download bar and cover views, KOReader's clipboard
-- window from a long press in a text field, a touch that reached the hidden file
-- browser's unpainted buttons, and home opened as an image viewer comes up.
local H = ...
local UIManager = require("ui/uimanager")
local ReaderUI = require("apps/reader/readerui")
local Screen = require("device").screen
local NAME = "cyberui"
local job, dialog, list, viewer, book, window
local mode = "cover"

local function popup(w) return w and w["_cyber_popup"] end

-- Rakuyomi's job dialog, as far as it touches the bar.
H.step(1, function()
    local Job = { title = "Downloading chapters" }
    Job.__index = Job
    function Job:updateWidget(data)
        if data and data.current and self.widget.reportProgress then self.widget:reportProgress(data.current) end
    end
    package.loaded["BasicJobDialog"] = Job
    job = setmetatable({}, Job)
    job.widget = require("ui/widget/progressbardialog"):new({ title = Job.title, progress_max = 10, refresh_time_seconds = 1 })
    UIManager:show(job.widget)
    job:updateWidget({ type = "DOWNLOADING", downloaded = 5, total = 10 })
end)
H.step(1, function()
    H.check(H.find("50%") ~= nil, "the download bar follows the chapters downloaded")
    H.shot("r01-progress")
    UIManager:close(job.widget)
end)
-- a list whose rows carry covers, as Rakuyomi builds them
H.step(1, function()
    local Menu = require("ui/widget/menu")
    local BB = require("ffi/blitbuffer")
    local file = H.out .. "/a cover.png"
    local pic = BB.new(200, 300, BB.TYPE_BBRGB32)
    pic:fill(BB.COLOR_WHITE)
    pic:paintRect(40, 60, 120, 180, BB.COLOR_BLACK)
    pic:writePNG(file)
    pic:free()
    local items = {}
    for i = 1, 30 do
        items[i] = { text = "Manga " .. i, mandatory = i .. " new", post_text = "source", callback = function() H.picked = i end,
            manga_cover = i ~= 2 and "file://" .. file:gsub(" ", "%%20") or nil }
    end
    local Covers = Menu:extend({})
    function Covers:updateItems(...)
        self.grid_columns = mode == "grid" and 3 or nil
        Menu.updateItems(self, ...)
        for i, w in ipairs(self.item_group) do
            local cover = self.item_table[i] and self.item_table[i].manga_cover
            if mode == "cover" then w.manga_cover = cover elseif mode == "grid" then w[1].manga_cover = cover end
        end
    end
    list = Covers:new({ title = "Library", item_table = items, is_popout = false, covers_fullscreen = true, is_borderless = true })
    UIManager:show(list)
end)
H.step(1, function()
    H.check(H.findWhere(function(e) return e.image ~= nil end) ~= nil, "cover view shows covers")
    H.shot("r02-covers")
    mode = "grid"
    list:updateItems()
end)
H.step(1, function()
    local one, three = H.find("Manga 1"), H.find("Manga 3")
    H.check(one and three and one.y == three.y and three.x > one.x, "grid view shows covers side by side")
    H.shot("r03-grid")
    H.tap("Manga 3")
    H.check(H.picked == 3, "a tap on a cover opens it")
    mode = "base"
    list:updateItems()
end)
H.step(1, function()
    H.check(H.findWhere(function(e) return e.image ~= nil end) == nil, "back to the plain list")
    UIManager:close(list)
end)
-- the clipboard
H.step(1, function()
    require("device").input.setClipboardText("pasted words")
    dialog = require("ui/widget/inputdialog"):new({ title = "A note", input = "", buttons = { { { text = "Cancel", id = "close", callback = function() UIManager:close(dialog) end } } } })
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end)
H.step(1, function()
    local f = H.findWhere(function(e) return e.on_caret ~= nil end)
    H.check(f ~= nil, "the text field is there")
    H.holdAt(f.x + f.w / 2, f.y + f.h / 2)
end)
H.step(1, function()
    H.check(H.find("pasted words") ~= nil, "a long press shows KOReader's clipboard")
    H.shot("r04-clipboard")
    local paste = H.findWhere(function(e) return type(e.label) == "string" and e.label:lower() == "paste" end)
    if paste then H.tapAt(paste.x + paste.w / 2, paste.y + paste.h / 2) end
end)
H.step(1, function()
    H.check(dialog:getInputText() == "pasted words", "Paste puts it in the field")
    UIManager:close(dialog)
end)
-- a window above home that leaves touches unused
H.step(1, function()
    window = require("ui/widget/container/widgetcontainer"):new({ dimen = Screen:getSize(), paintTo = function() end })
    UIManager:show(window)
    local fm = require("apps/filemanager/filemanager").instance
    H.check(fm ~= nil, "the file browser is there, hidden")
    local touched = false
    local handle = fm.handleEvent
    fm.handleEvent = function(w, ev) if ev.handler == "onGesture" then touched = true end return handle(w, ev) end
    H.tapAt(8, 8)
    fm.handleEvent = handle
    H.check(not touched, "the hidden file browser never hears the touch")
    UIManager:close(window)
end)
-- home just as an image viewer opens over the book
H.step(1, function()
    book = require(NAME .. "/data/library").all()[1]
    H.app().openBook(book)
end)
H.step(4, function()
    local BB = require("ffi/blitbuffer")
    local img = BB.new(100, 100, BB.TYPE_BB8)
    viewer = require("ui/widget/imageviewer"):new({ image = img, image_disposable = true, fullscreen = false })
    UIManager:show(viewer)
    viewer:update()
    H.app().homeFromBook(ReaderUI.instance)
end)
H.step(2, function()
    H.check(H.app().current() ~= nil and H.top().name == NAME, "home comes up and KOReader is still running")
    H.check(popup(dialog) == nil, "nothing of the dialog is left")
    UIManager:close(viewer)
end)
