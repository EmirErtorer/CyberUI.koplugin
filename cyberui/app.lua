-- CyberUI's controller: opens, raises and closes the window, keeps the stack
-- of screens, rebuilds the current one when its data changes, shows dialogs
-- and toasts, ticks the clock, and hands books to the reader and back.

local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local Books = require("cyberui/data/books")
local Covers = require("cyberui/data/covers")
local Host = require("cyberui/host")
local Library = require("cyberui/data/library")
local Perf = require("cyberui/perf")
local Settings = require("cyberui/settings")
local Same = require("cyberui/same")
local Stats = require("cyberui/data/stats")
local Theme = require("cyberui/theme")
local StatusBar = require("cyberui/ui/statusbar")
local _ = require("cyberui/gettext")

local Screen = Device.screen

local App = {}

-- The sections in the tab bar, in order.
App.TABS = {
    { id = "home", label = _("Home"), icon = "home" },
    { id = "library", label = _("Library"), icon = "library" },
    { id = "collections", label = _("Caches"), icon = "collections" },
    { id = "history", label = _("Log"), icon = "history" },
    { id = "settings", label = _("System"), icon = "settings" },
}

local host        -- the window, kept while CyberUI is home (also under the reader)
local stack = {}  -- screen instances, the current one last
local views = 0   -- screens shown since the last full refresh
local prepainted = false   -- home shown before the book it left closed
local prewarmed = false    -- the reader's code is loaded
local update_started = false  -- the daily update check was set off this session
local clock_timer
local toast_timer
local built_day       -- the day the screen was built on

-- Is the window on the screen stack?
function App.isOpen()
    return host ~= nil and UIManager:isWidgetShown(host)
end

-- Is CyberUI's window the top one (nothing over it)?
local function onTop()
    local top = UIManager:getTopmostVisibleWidget()
    return host ~= nil and top == host
end
App.onTop = onTop

-- Make a screen instance from its module.
local function make(id, params)
    local Screen_ = require("cyberui/screens/" .. id)
    local s = Screen_:new(params or {})
    s.id = id
    return s
end

-- The screen being shown.
function App.current()
    return stack[#stack]
end

-- Ask for the window to be painted again, all of it (see App.turnPage for less).
local function dirty(mode, region)
    host.parts = nil
    UIManager:setDirty(host, mode, region)
end

-- Build the current screen's elements into the window.
local function build()
    local s = App.current()
    if not (host and s) then return end
    Perf.measure("build", function()
        host:setRoot(s:build({ w = Screen:getWidth(), h = Screen:getHeight() }))
    end)
    host.built_state = Same.state()
    built_day = os.date("%j")
end

-- Refresh kind for a new screen: a full flash every few screens clears
-- ghosting; more often on a dark screen, where e-ink ghosts the most.
local function viewRefresh()
    views = views + 1
    local every = Theme.isDark() and Settings.get("dark_full_refresh_every", 2) or Settings.get("full_refresh_every", 6)
    if every > 0 and views >= every then
        views = 0
        return "full"
    end
    return "ui"
end

-- Show the current screen: build it and repaint everything. Touches still
-- waiting from the screen before it are dropped.
function App.render(refresh)
    if not host then return end
    build()
    host.fresh = true
    host:markRepainted()
    dirty(refresh or viewRefresh())
end

-- Show another page of the current screen: rebuilt, but only what changes with
-- the page (elements marked `paged`, on the screen's background) and a button
-- just pressed are painted again; the rest of the screen stays as drawn.
function App.turnPage()
    if not host then return end
    local old = host.root
    build()
    host:markRepainted()
    local parts = not host.overlay and not host.notice and Host.carry(old, host.root, host.pressed, {})
    if not parts or #parts == 0 then return dirty("ui") end
    local region
    for _i, p in ipairs(parts) do
        local b = Geom:new({ x = p.x, y = p.y, w = p.el.w, h = p.el.h })
        region = region and region:combine(b) or b
    end
    UIManager:setDirty(host, "ui", region)
    host.parts = parts
end

-- Rebuild the current screen but refresh only `region` (a Geom). Without
-- one, the whole screen, or only what is above a docked keyboard.
function App.update(region)
    if not host then return end
    build()
    host:markRepainted()
    local o = host.overlay
    if not region and o and o.dock == "bottom" and o.h then
        region = Geom:new({ x = 0, y = 0, w = host.dimen.w, h = host.dimen.h - o.h })
    end
    dirty("ui", region or host.dimen)
end

-- Repaint one element in place after changing it (no rebuild).
function App.repaint(el, mode)
    if not (host and el.x) then return end
    -- the quickest refresh leaves traces on a dark screen
    dirty(mode or (Theme.isDark() and "ui" or "fast"), Host.box(el))
end

-- Show the clock change once a minute while CyberUI is on top, and the whole
-- screen again on a new day (the date and what is read today changed).
local function scheduleClock()
    if clock_timer then UIManager:unschedule(clock_timer) end
    clock_timer = function()
        clock_timer = nil
        if not host then return end
        local s = App.current()
        if onTop() and s and built_day ~= os.date("%j") then
            App.update()
        elseif onTop() and s and s.clock and StatusBar.tick(s.clock) then
            App.repaint(s.clock)
        end
        scheduleClock()
    end
    UIManager:scheduleIn(60 - os.date("*t").sec + 0.2, clock_timer)
end

-- Wire the window's callbacks to the app.
local function newHost()
    local h = Host:new({})
    h.on_swipe = function(dir, pos) App.swipe(dir, pos) end
    h.on_back = function() App.back() end
    h.on_page = function(delta) App.page(delta) end
    h.on_outside = function() App.closeDialog() end
    h.on_resize = function() build() end
    h.on_error = function() App.toast(_("Something went wrong; see crash.log")) end
    return h
end

-- Is CyberUI the reader's home right now? Opening it makes it so, leaving for
-- KOReader's file browser stops it; saved, so a closed book (even after a
-- restart) goes back to where the reader chose to be.
function App.isHome()
    return Settings.get("home_active", false)
end

-- Make CyberUI the place closed books return to, or stop that.
function App.setHome(on)
    if App.isHome() ~= on then Settings.saveSoon("home_active", on) end
end

-- Open CyberUI at a screen (home by default), on top of everything.
function App.open(id, params)
    App.setHome(true)
    if not host then
        host = newHost()
        stack = { make(id or "home", params) }
        build()
        UIManager:show(host, "ui")
        host:markRepainted()
        scheduleClock()
        App.afterShow()
    else
        stack = { make(id or "home", params) }
        App.raise()
    end
end

-- A book is open over the window: hide it, so a book reload cannot flash home.
function App.bookOpened()
    if host then host:setHidden(true) end
end

-- Show the hidden window again if no book or file browser follows a closed book.
local function revealIfLeft()
    UIManager:scheduleIn(1, function()
        if not (host and host.invisible and UIManager:isWidgetShown(host)) then return end
        if require("apps/reader/readerui").instance then return end
        if require("apps/filemanager/filemanager").instance then return end
        local ws = UIManager._window_stack
        if ws[#ws].widget ~= host then return revealIfLeft() end
        App.raise()
    end)
end

-- Bring the window back to the top with fresh data (after a book closes).
function App.raise()
    if not host then return App.open() end
    host:setHidden(false)
    if prepainted then
        -- home was painted before the book closed: put it back on top of the
        -- file browser KOReader just built, without painting it again
        prepainted = false
        local ws = UIManager._window_stack
        for i, entry in ipairs(ws) do
            if entry.widget == host then
                if i ~= #ws then table.insert(ws, table.remove(ws, i)) end
                break
            end
        end
        local s = App.current()
        if s and s.onBookClosed then s:onBookClosed() end
        scheduleClock()
        App.afterShow()
        return
    end
    if not UIManager:isWidgetShown(host) then
        UIManager:show(host, "ui")
    else
        local ws = UIManager._window_stack
        for i, entry in ipairs(ws) do
            if entry.widget == host then
                if i ~= #ws then table.insert(ws, table.remove(ws, i)) end
                break
            end
        end
    end
    local s = App.current()
    if s and s.onRaise then s:onRaise() end
    App.render("ui")
    scheduleClock()
    App.afterShow()
end

-- Close the book for real and let KOReader rebuild its file browser under
-- home, which stays on top and is not painted again. Touches made while that
-- blocks are not meant for home, so they are dropped.
function App.realClose(ui, file)
    prepainted = true
    ui:onClose(false)
    ui:showFileManager(file)
    -- the file browser turned the screen back upright (a book read sideways):
    -- home was painted in the old shape, so lay it out and paint it again
    if host and (host.laid_w ~= Screen:getWidth() or host.laid_h ~= Screen:getHeight()) then
        prepainted = false
        App.raise()
    end
    local ok, now = pcall(function() return require("ui/time").now() end)
    if ok and host then host.ignore_before = now end
end

-- Leave the open book for home at once: home is painted first, from the open
-- book's own progress, and then the progress is written to disk. Then KOReader
-- closes the book and rebuilds its file browser under home (without a
-- full-screen flash), so going home takes one paint; with parking on, the
-- book is only put away and stays open until it is needed.
function App.homeFromBook(ui)
    -- (newer KOReader only: 2026.07.1 does not have it)
    if UIManager.setSuspendRepaints then UIManager:setSuspendRepaints(false) end
    -- a window just shown over the book (an image viewer) is painted before home covers
    -- it: its waiting refresh asks for a place it only has once painted
    if #(UIManager._refresh_func_stack or {}) > 0 then UIManager:forceRePaint() end
    local file = ui.document and ui.document.file
    local Park = require("cyberui/park")
    ui:handleEvent(Event:new("SaveSettings"))   -- (the book's settings take its progress, in memory)
    local parked = Park.park(ui)
    App.bookClosed(file, ui.doc_settings)
    App.setHome(true)
    App.raise()
    UIManager:forceRePaint()
    if parked then
        -- (as KOReader writes them: see ReaderUI:saveSettings, whose event was sent above)
        local DocSettings = require("docsettings")
        if DocSettings.saveSettingsArcFile then DocSettings.saveSettingsArcFile(ui.doc_settings, nil, true) end
        ui.doc_settings:flush()
        G_reader_settings:flush()
        require("cyberui/data/shards").written(file)
        return
    end
    prepainted = true
    UIManager:nextTick(function() App.realClose(ui, file) end)
end

-- Load the reader's code once, while home sits idle, so even the first book
-- of a session only pays for opening the book itself.
local function prewarm()
    if prewarmed then return end
    prewarmed = true
    UIManager:scheduleIn(3, function()
        if not onTop() then return end
        pcall(function()
            require("apps/reader/readerui")
            local CreDocument = require("document/credocument")
            if CreDocument.engineInit then CreDocument:engineInit() end
            require("cyberui/data/shop")
            require("cyberui/data/ledger").verified()   -- checked now, so the first book opened does not pay for it
        end)
    end)
end

-- Work done once the screen is up, so it never delays the first paint.
local IDLE_S = 0.5
function App.afterShow()
    prewarm()
    if not update_started then
        -- once a session: tidy up after an update, and the daily check
        update_started = true
        UIManager:scheduleIn(2, function()
            local Updater = require("cyberui/update/updater")
            Updater.cleanup()
            Updater.autoCheck(function() if App.isOpen() then App.update() end end)
        end)
    end
    -- (a moment later, so the screen is up and answering before the library is looked through)
    UIManager:scheduleIn(IDLE_S, function()
        if Library.stale() then
            Library.all()
            local s = App.current()
            if s and s.onIndexed then s:onIndexed() end
        end
        Books.whenExtracted(function(paths)
            for _i, p in ipairs(paths) do Covers.forget(p) end
            if App.isOpen() then App.update() end
        end)
    end)
end

-- Close CyberUI and show what is under it (the file browser, which makes its
-- list now if home kept it waiting); `quitting` when KOReader is exiting.
function App.close(quitting)
    if not host then return end
    if clock_timer then UIManager:unschedule(clock_timer); clock_timer = nil end
    if not quitting then require("cyberui/lazyfm").fill() end
    UIManager:close(host, "ui")
    host, stack = nil, {}
    require("cyberui/data/foldernotes").flush()
    require("cyberui/data/coverstore").flush()   -- (written from the covers freed next)
    Covers.forget()
end

-- Go to a section of the tab bar (its screen sits right above home).
-- Home asked for while home alone is shown: built again, but painted again
-- only when it would look different (an e-ink refresh for nothing otherwise).
local function homeAgain()
    local old, old_state = host.root, host.built_state
    local same = old ~= nil and old.x ~= nil and onTop() and not host.overlay and not host.notice
    build()
    if same and Same.trees(old, old_state, host.root, host.built_state) then
        Host.place(old, host.root)
        return
    end
    host:markRepainted()
    dirty(viewRefresh())
end

function App.go(id, params)
    if id == "home" and host and #stack == 1 and stack[1].id == "home" then return homeAgain() end
    if id == "home" then stack = { stack[1].id == "home" and stack[1] or make("home") }
    else stack = { stack[1].id == "home" and stack[1] or make("home"), make(id, params) } end
    App.render()
end

-- Open a screen on top of the current one.
function App.push(id, params)
    stack[#stack + 1] = make(id, params)
    App.render()
end

-- Leave the current screen for the one under it (whatever it shows inside).
function App.pop()
    if #stack > 1 then
        stack[#stack] = nil
        local s = App.current()
        if s.onRaise then s:onRaise() end
        App.render()
    end
end

-- Back one screen; at home nothing happens.
function App.back()
    if host and host.overlay then
        if host.overlay.on_back and host.overlay.on_back() then return end
        return App.closeDialog()
    end
    local cur = App.current()
    if cur and cur:onBack() then return end
    App.pop()
end

-- The page turn keys: page the open dialog, else the screen. True when used.
function App.page(delta)
    if host and host.overlay then
        local o = host.overlay
        return o.on_page ~= nil and o.on_page(delta) == true
    end
    local s = App.current()
    return (s and s.onSwipe and s:onSwipe(delta > 0 and "west" or "east")) == true
end

-- Swipes: down from the top edge opens KOReader's menu, a paging screen
-- pages left and right. Returns true when the swipe was used.
function App.swipe(dir, pos)
    if dir == "south" and pos.y < Screen:getHeight() / 8 then
        App.koreaderMenu()
        return true
    end
    local s = App.current()
    return (s and s.onSwipe and s:onSwipe(dir)) == true
end

-- Show a dialog built by builder(close, screen_w) over the screen.
function App.dialog(builder)
    if not host then return end
    local before = host:overlayBox()
    host.fresh = host.fresh or before == nil   -- (not for one drawn again: the keys of a keyboard are typed fast)
    host.overlay = builder(App.closeDialog, Screen:getWidth())
    host:relayout()
    host:markRepainted()
    -- refresh only what the old and new dialog cover
    local box = host:overlayBox()
    dirty("ui", before and box:combine(before) or box)
end

-- The dialog showing, or nil.
function App.overlay()
    return host and host.overlay
end

-- Close the dialog and repaint what it covered.
function App.closeDialog()
    if not (host and host.overlay) then return end
    local box = host:overlayBox()
    host.overlay = nil
    host.fresh = true
    host:markRepainted()
    dirty("ui", box)
end

-- Ask before doing something (see Dialog.confirm for the fields).
function App.confirm(o)
    App.dialog(function(close, w) return require("cyberui/ui/dialog").confirm(o, close, w) end)
end

-- Offer a set of actions as tiles (see Dialog.sheet).
function App.sheet(o)
    App.dialog(function(close, w) return require("cyberui/ui/dialog").sheet(o, close, w) end)
end

-- Let the reader pick from options (see Dialog.choose).
function App.choose(o)
    o.show = function(page) o.page = page; App.choose(o) end
    App.dialog(function(close, w) return require("cyberui/ui/dialog").choose(o, close, w, Screen:getHeight()) end)
end

-- A short notice near the bottom for two seconds.
function App.toast(text)
    if not host then return end
    host.notice = require("cyberui/ui/dialog").toast(text)
    host:relayout()
    dirty("ui")
    if toast_timer then UIManager:unschedule(toast_timer) end
    toast_timer = function()
        toast_timer = nil
        if host and host.notice then
            host.notice = nil
            dirty("ui")
        end
    end
    UIManager:scheduleIn(2, toast_timer)
end

-- Ask for a line of text with CyberUI's keyboard; on_done(text) on confirm.
-- opts: { placeholder, live = fn(text) called after every change }.
function App.input(title, value, on_done, ok_label, opts)
    opts = opts or {}
    local state = { text = value or "", layer = "abc", shift = false }
    local field
    local show
    -- The text changed: redraw the field alone, and tell a live caller once
    -- typing pauses (each update refreshes the screen above the keyboard).
    local live_task = function() if opts.live then opts.live(state.text) end end
    local function changed()
        App.repaint(field)
        if opts.live then
            UIManager:unschedule(live_task)
            UIManager:scheduleIn(0.4, live_task)
        end
    end
    show = function()
        App.dialog(function(close, screen_w)
            local panel
            panel, field = require("cyberui/ui/textinput").build({
                title = title, placeholder = opts.placeholder, ok_label = ok_label, state = state, screen_w = screen_w,
                on_char = function(c)
                    state.text = state.text .. c
                    if state.shift == true or state.shift == "once" then state.shift = false; show() end
                    changed()
                end,
                on_back = function()
                    state.text = state.text:gsub("[%z\1-\127\194-\244][\128-\191]*$", "")
                    changed()
                end,
                on_enter = function() UIManager:unschedule(live_task); close(); on_done(state.text) end,
                on_cancel = function() UIManager:unschedule(live_task); close() end,
                on_collapse = function() state.collapsed = true; show() end,
                on_expand = function() state.collapsed = nil; show() end,
                on_layer = function(layer) state.layer, state.shift = layer, (state.shift == "lock" and "lock" or false); show() end,
                on_shift = function() state.shift = require("cyberui/ui/textinput").nextShift(state.shift); show() end,
            })
            -- a tap beside the keyboard puts it away (the text stays); a tap beside the bare field leaves
            panel.on_outside = function()
                if state.collapsed then UIManager:unschedule(live_task); close() else state.collapsed = true; show() end
            end
            return panel
        end)
    end
    show()
end

-- KOReader opens a book a moment after it is asked to: until then the window
-- takes no touches, so a fast double tap opens the book once.
local function holdTouches()
    if not host then return end
    local h = host
    h.opening = true
    -- (KOReader's own step was scheduled before these two, and blocks until the book is up)
    UIManager:nextTick(function()
        UIManager:nextTick(function()
            h.opening = false
            h.fresh = true
        end)
    end)
end

-- Open a book in the reader; CyberUI stays underneath to come back to.
function App.openBook(path, after_open)
    if host and host.opening then return end
    require("cyberui/data/gigs").accept(path)
    if clock_timer then UIManager:unschedule(clock_timer); clock_timer = nil end
    local ReaderUI = require("apps/reader/readerui")
    local JackIn = require("cyberui/jackin")
    local Park = require("cyberui/park")
    -- the book put away under home: bring it back, nothing to load
    if Park.unpark(path, after_open) then
        App.bookOpened()   -- the book is over the window again, with no ReaderReady to say so
        return
    end
    Park.noteOpen()
    if host and JackIn.wanted(path) then
        -- the card goes on the screen first, before KOReader looks the book up
        -- (that takes a while on a device), and stays until the book paints over it
        App.flash(JackIn.card(path))
        JackIn.silenced(path, function() ReaderUI:showReader(path, nil, nil, nil, after_open) end)
        -- the reader opens on the next turn of the loop, and the card stays up
        -- until it does; if it did not (an error, or a question asked first),
        -- the screen under the card is drawn again
        UIManager:tickAfterNext(function()
            if host and not host.invisible and not ReaderUI.instance then dirty("ui") end
        end)
    else
        ReaderUI:showReader(path, nil, nil, nil, after_open)
    end
    holdTouches()
end

-- Paint a card over the current screen at once, then forget it without
-- painting: the card stays up until whatever opens next paints over it.
function App.flash(card)
    -- home on top and drawn as it stands: only the card is painted over it
    local quick = onTop() and not UIManager._dirty[host] and host.laid_w == Screen:getWidth() and host.laid_h == Screen:getHeight()
    host.overlay = card
    if quick then host:layoutOverlays() else host:relayout() end
    host.only_overlay = quick
    host:markRepainted()
    dirty("ui", host:overlayBox())
    UIManager:forceRePaint()
    host.only_overlay = nil
    host.overlay = nil
end

-- Say what the last reading paid, as a notice on whatever is showing.
function App.payoutNotice()
    local Gigs = require("cyberui/data/gigs")
    local note = Gigs.takeReceipt()
    if note then
        local text = note.gig and (note.finished and _("GIG FINISHED +%s") or _("GIG PAYOUT +%s"))
            or (note.finished and _("BOOK FINISHED +%s") or _("READING PAYOUT +%s"))
        App.toast(string.format(text, require("cyberui/format").credits(note.total)))
    end
end

-- A book was closed: what CyberUI knows about it is stale. `live` is the
-- book's settings while it is still open and they are not on disk yet.
function App.bookClosed(path, live)
    local Gigs = require("cyberui/data/gigs")
    if Gigs.settle() > 0 then UIManager:scheduleIn(0.8, App.payoutNotice) end
    if path then
        local Shards = require("cyberui/data/shards")
        if live then Shards.take(path, live) else Shards.refresh(path) end
        Books.forget(path, live)
        -- (a cover found stays: KOReader says when one changes, see main.lua)
        Covers.forget(path, true)
    end
    Stats.invalidate()
    if host and host.invisible then revealIfLeft() end
end

-- Open KOReader's drop-down menu: in CyberUI's style unless the reader chose
-- KOReader's own, or when the file browser's menu cannot be read.
function App.koreaderMenu()
    require("cyberui/park").finish()   -- the menu belongs to the file browser, which a parked book replaces
    local Menu = require("cyberui/menu")
    if Settings.get("styled_menu", true) and Menu.available() then
        if not Menu.current() then Menu.open() end
        return
    end
    local m = Menu.fileManagerMenu()
    if m then m:onShowMenu() end
end

-- Leave CyberUI for the file browser (and stay there after reading).
function App.fileBrowser()
    require("cyberui/park").finish()
    App.setHome(false)
    App.close()
end

-- The theme changed: everything is rebuilt in the new look.
Theme.onChange(function()
    if host then App.render("full") end
end)

return App
