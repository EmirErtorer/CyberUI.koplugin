-- The one full-screen window CyberUI lives in. It paints the current screen's
-- element tree and an optional overlay (dialog or toast), turns touches into
-- taps, holds and swipes on elements, and gives instant press feedback.

local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local Paint = require("cyberui/gfx/paint")
local Perf = require("cyberui/perf")
local Theme = require("cyberui/theme")

local Screen = Device.screen

local Host = InputContainer:extend({
    name = "cyberui",
    covers_fullscreen = true,
    root = nil,        -- element tree of the current screen
    overlay = nil,     -- dialog element shown over it
    notice = nil,      -- notice element near the bottom (never call it "toast": KOReader takes a window
                       -- with that field for a passing notice, and puts books and the sleep screen under it)
    fresh = false,     -- what is shown was replaced and is not painted yet (see Host.painted)
    opening = false,   -- a book is about to open: touches still waiting are not meant for this screen
    invisible = false, -- a book is open over it (see App.bookOpened)
})

-- The keys a CyberUI window answers: Back and the page turn keys.
function Host.addKeys(widget)
    if not Device:hasKeys() then return end
    widget.key_events.Back = { { "Back" } }
    widget.key_events.PageNext = { { "RPgFwd" }, { "LPgFwd" } }
    widget.key_events.PagePrev = { { "RPgBack" }, { "LPgBack" } }
end

-- Full-screen gesture ranges and the keys.
function Host:init()
    self.dimen = Geom:new({ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() })
    local whole = function() return self.dimen end
    self.ges_events = {
        Tap = { GestureRange:new({ ges = "tap", range = whole }) },
        Hold = { GestureRange:new({ ges = "hold", range = whole }) },
        Swipe = { GestureRange:new({ ges = "swipe", range = whole }) },
        Pan = { GestureRange:new({ ges = "pan", range = whole }) },
        PanRelease = { GestureRange:new({ ges = "pan_release", range = whole }) },
    }
    Host.addKeys(self)
end

-- Lay out the tree and overlays for the current screen size.
function Host:relayout()
    local w, h = Screen:getWidth(), Screen:getHeight()
    self.dimen.w, self.dimen.h = w, h
    if self.root then self.root:layout(w, h) end
    self:layoutOverlays()
    self.laid_w, self.laid_h = w, h
end

-- Lay out only the overlay and the toast (the screen under them stays as laid out).
function Host:layoutOverlays()
    if self.overlay then self.overlay:layout(self.overlay:naturalWidth() or self.dimen.w, nil) end
    if self.notice then self.notice:layout(nil, nil) end
end

-- Show a new element tree.
function Host:setRoot(root)
    self.root = root
    self:relayout()
end

-- Where the overlay sits: centred.
function Host:overlayPos()
    local o = self.overlay
    if o.dock == "bottom" then return 0, self.dimen.h - o.h end
    if o.dock == "top" then return 0, 0 end
    return math.floor((self.dimen.w - o.w) / 2), math.floor((self.dimen.h - o.h) / 2)
end

-- The screen area the overlay covers, its shadow included.
function Host:overlayBox()
    local o = self.overlay
    if not o then return nil end
    local x, y = self:overlayPos()
    local off = o.dock and 0 or Theme.get().space.s
    return Geom:new({ x = x, y = y, w = o.w + off, h = o.h + off })
end

-- Where the toast sits: centred near the bottom, clear of the tab bar.
function Host:toastPos()
    local t = self.notice
    local th = Theme.get()
    return math.floor((self.dimen.w - t.w) / 2), self.dimen.h - th.size.tabbar - th.space.xl - t.h
end

-- Copy where the elements of the previous tree `old` were painted onto the
-- same elements of the new tree `new` (same shape and sizes), and add to
-- `parts` the new elements to paint again: those marked `paged` (they change
-- with the page) and the one in the box `pressed` (a button shown inverted).
-- Returns `parts`, or nil when the two trees differ (paint everything).
function Host.carry(old, new, pressed, parts)
    if not old or not new or old.x == nil or old.w ~= new.w or old.h ~= new.h then return nil end
    if new.paged or (pressed and old.x == pressed.x and old.y == pressed.y and old.w == pressed.w and old.h == pressed.h) then
        parts[#parts + 1] = { el = new, x = old.x, y = old.y }
        return parts
    end
    new.x, new.y = old.x, old.y
    if (old.child == nil) ~= (new.child == nil) then return nil end
    if old.child and not Host.carry(old.child, new.child, pressed, parts) then return nil end
    local oc, nc = old.children, new.children
    if (oc == nil) ~= (nc == nil) or (oc and #oc ~= #nc) then return nil end
    for i = 1, oc and #oc or 0 do
        if not Host.carry(oc[i], nc[i], pressed, parts) then return nil end
    end
    return parts
end

-- Give `new`, a tree built the same as `old` (see Same), the places old was
-- painted at, so it answers touches as if painted itself.
function Host.place(old, new, depth)
    depth = depth or 0
    if depth > 40 then return end
    new.x, new.y = old.x, old.y
    for k, v in pairs(new) do
        local o = old[k]
        if type(v) == "table" and type(o) == "table" and k ~= "x" and k ~= "y"
                and (getmetatable(v) == nil or type(getmetatable(v).paint) == "function") then
            Host.place(o, v, depth + 1)
        end
    end
end

-- Paint background, screen, overlay and toast (timed), unless invisible.
function Host:paintTo(bb, x, y)
    if self.invisible then return end
    Perf.measure("paint", self.paintAll, self, bb, x, y)
    Host.painted(self)
end

-- A window was painted. When that was the first time it shows something new, the
-- touches made before now were aimed at what was there before (see Host.stale).
function Host.painted(window)
    if not window.fresh then return end
    window.fresh = false
    window.ignore_before = time.now()
end

-- The painting itself. A size change (rotation) re-lays everything out first.
function Host:paintAll(bb, x, y)
    Theme.sync()
    if self.laid_w ~= Screen:getWidth() or self.laid_h ~= Screen:getHeight() then
        self.parts = nil
        if self.on_resize then self.on_resize() else self:relayout() end
    end
    -- only some parts changed (a page turn): each is painted again where it
    -- was, on the screen's background, and the rest stays as it was drawn
    if self.parts then
        local bg = Theme.get().c.bg
        for _i, p in ipairs(self.parts) do
            Paint.fill(bb, x + p.x, y + p.y, p.el.w, p.el.h, bg)
            p.el:paint(bb, x + p.x, y + p.y)
        end
        self.parts = nil
        return
    end
    -- (with `only_overlay` the screen already shows the rest as it stands)
    if not self.only_overlay then
        Paint.fill(bb, x, y, self.dimen.w, self.dimen.h, Theme.get().c.bg)
        if self.root then self.root:paint(bb, x, y) end
    end
    if self.overlay then
        -- a hard offset shadow lifts a centred dialog off the screen behind it
        local ox, oy = self:overlayPos()
        local th = Theme.get()
        local o = self.overlay
        local off = th.space.s
        if not o.dock then
            if o.shape == "chamfer" and th.decor.chamfer then
                Paint.chamfer(bb, x + ox + off, y + oy + off, o.w, o.h, th.size[o.cut] or o.cut, o.corners, th.c.ink)
            else
                Paint.fill(bb, x + ox + off, y + oy + off, o.w, o.h, th.c.ink)
            end
        end
        o:paint(bb, x + ox, y + oy)
    end
    if self.notice then
        local tx, ty = self:toastPos()
        self.notice:paint(bb, x + tx, y + ty)
    end
end

-- The box an element was painted in, as a Geom.
local function box(el)
    return Geom:new({ x = el.x, y = el.y, w = el.w, h = el.h })
end
Host.box = box

-- Hide the window while a book is open over it, or bring it back. Hidden, it
-- does not count as covering the screen: were it ever left on top, KOReader
-- would paint nothing under it, and the screen would stay as it was.
function Host:setHidden(hidden)
    self.invisible = hidden
    self.covers_fullscreen = not hidden
end

-- Flash the element inverted at once, run its action, then repaint the area
-- unless the action already redrew the screen.
function Host:press(el, handler)
    if not el[handler] then return end
    local d = box(el)
    Paint.invert(Screen.bb, d.x, d.y, d.w, d.h)
    UIManager:setDirty(nil, "fast", d)
    UIManager:forceRePaint()
    self.repainted = false
    local top = UIManager:getTopmostVisibleWidget()
    self.pressed = d   -- (a page turn paints the pressed button again, see Host.carry)
    -- a failing action must never take KOReader down: log it and say so
    local ok, err = xpcall(el[handler], debug.traceback, el)
    self.pressed = nil
    if not ok then
        logger.err("CyberUI: action failed:", err)
        if self.on_error then self.on_error(err) end
    end
    if not self.repainted and UIManager:isWidgetShown(self) then
        -- on a dark screen a small flash over the button clears its trace
        UIManager:setDirty(self, Theme.isDark() and "flashui" or "ui", d)
    end
    -- a window the action opened is painted before the next touch of a quick row of taps
    -- reaches it: KOReader's own have no places to tap until then, and end in an error
    if UIManager:getTopmostVisibleWidget() ~= top then UIManager:forceRePaint() end
end

-- Mark that the screen was redrawn by the action (so press needs no restore).
function Host:markRepainted()
    self.repainted = true
end

-- Find what was touched: the overlay is modal and closes on a touch outside it.
function Host:target(pos, handler)
    local el
    if self.overlay then
        el = self.overlay:hit(pos.x, pos.y, handler)
        local outside = self.overlay.on_outside or self.on_outside   -- (a dialog may answer a tap beside it itself)
        if not el and not self.overlay:contains(pos.x, pos.y) and handler == "on_tap" and outside then
            outside()
        end
    else
        el = self.root and self.root:hit(pos.x, pos.y, handler)
    end
    if el then el.touch = pos end   -- where the finger is, for a slider
    return el
end

-- Key input CyberUI does not use stops here, so it never reaches the hidden
-- file list.
local KEYS = { onKeyPress = true, onKeyRepeat = true, onKeyRelease = true }

-- Handle an event; stray keys are swallowed. Other events CyberUI does not
-- handle (night mode, rotation, frontlight...) reach the file browser's
-- modules through `active_widgets`, which KOReader feeds only on that path.
function Host:handleEvent(event)
    -- while invisible, a touch would press a button no one can see; while a book
    -- is opening, the second tap of a fast pair would open it twice
    if (self.invisible or self.opening) and event.handler == "onGesture" then return true end
    if InputContainer.handleEvent(self, event) then return true end
    return KEYS[event.handler] == true
end

-- Hands the events CyberUI leaves to the file browser open now, if any.
local ToFileManager = {}

-- Pass the event on to the open file browser. Touches are not passed: KOReader
-- asks here too when a window above CyberUI leaves a touch unused, and the hidden
-- browser's buttons, never painted, would take it in the top left corner and end
-- KOReader (CyberUI hands the browser its own gesture zones in onGesture).
function ToFileManager:handleEvent(event)
    if event.handler == "onGesture" then return false end
    local fm = require("apps/filemanager/filemanager").instance
    return fm ~= nil and fm:handleEvent(event)
end
Host.active_widgets = { ToFileManager }

-- Gestures CyberUI does not use go to the file browser's own gesture zones,
-- where KOReader keeps the gestures set up by the reader (corner taps,
-- rotation...). Only those zones: the hidden file list never sees them.
function Host:onGesture(ev)
    if InputContainer.onGesture(self, ev) then return true end
    if self.overlay then return true end
    local FileManager = require("apps/filemanager/filemanager")
    local fm = FileManager.instance
    if fm and fm ~= self then InputContainer.onGesture(fm, ev) end
    return true
end

-- The longest a touch waits for a busy KOReader, in seconds: one that seems older comes from
-- a device whose touch screen keeps another clock, and is a touch made now.
local LONGEST_WAIT = 30

-- Was this gesture made before `ignore_before` (a time set when something else came
-- up under the finger: a new screen, a dialog, home after a book closed)? Touches
-- made while KOReader was busy are queued and arrive afterwards still carrying
-- their own time; they would press whatever is there now.
function Host:stale(ges)
    local before = self.ignore_before
    if not before or not ges.time then return false end
    local ok, older = pcall(function() return ges.time < before and ges.time > before - time.s(LONGEST_WAIT) end)
    return ok and older
end

-- A tap runs the innermost element's on_tap; false when nothing took it.
function Host:onTap(_, ges)
    if self:stale(ges) then return true end
    local el = self:target(ges.pos, "on_tap")
    if el then
        el.tap_pos = ges.pos   -- for elements that need to know where (a colour dial)
        self:press(el, "on_tap")
    end
    return el ~= nil or self.overlay ~= nil
end

-- A hold runs on_hold; false when nothing took it.
function Host:onHold(_, ges)
    if self:stale(ges) then return true end
    local el = self:target(ges.pos, "on_hold")
    if el then self:press(el, "on_hold") end
    return el ~= nil or self.overlay ~= nil
end

-- A finger moving over an element with on_drag(dx, dy, "move") moves it:
-- dx, dy are the distance from where the touch began; on_drag(0, 0, "end")
-- follows the lift.
function Host:onPan(_, ges)
    if self:stale(ges) then return true end
    if self.dragging and self.dragging.released then self.dragging = nil end   -- its screen has gone
    if not self.dragging then
        -- an element that swallows touches (the tab bar) is found too, but cannot be dragged
        local el = self:target(ges.start_pos or ges.pos, "on_drag")
        if el and el.on_drag then
            self.dragging = el
            el:on_drag(0, 0, "start")
        elseif el then
            return true
        end
    end
    if not self.dragging then return self.overlay ~= nil end
    self.dragging:on_drag(ges.relative.x, ges.relative.y, "move")
    return true
end

-- The finger lifted after a drag. A fast lift also arrives as a swipe, which
-- is let go by (the next one is real again).
function Host:onPanRelease()
    local el = self.dragging
    if not el then return false end
    self.dragging = nil
    if el.released then return true end
    el:on_drag(0, 0, "end")
    self.swallow_swipe = true
    UIManager:scheduleIn(0.4, function() self.swallow_swipe = nil end)
    return true
end

-- Swipes go to the app (paging, the KOReader menu from the top edge);
-- false when it did not use the swipe.
function Host:onSwipe(_, ges)
    if self:stale(ges) then return true end
    if self.swallow_swipe then self.swallow_swipe = nil; return true end
    if self.overlay then return true end
    return self.on_swipe ~= nil and self.on_swipe(ges.direction, ges.pos) == true
end

-- The page turn keys page the screen or the open dialog.
function Host:onPageNext()
    if self.on_page then self.on_page(1) end
    return true
end

function Host:onPagePrev()
    if self.on_page then self.on_page(-1) end
    return true
end

-- The Back key goes back a screen.
function Host:onBack()
    if self.on_back then self.on_back() end
    return true
end

return Host
