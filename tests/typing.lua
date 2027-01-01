-- KOReader's text windows, its on-screen keyboard and marked text in CyberUI's style, with
-- KOReader's real widgets and touches sent through its window stack, and no window on screen:
-- the text editor, a window with a check box, a note, and search results.
-- Run: cd <emulator>/koreader && SDL_VIDEODRIVER=offscreen ./luajit <repo>/tests/typing.lua <repo> [folder for pictures]

local REPO, SHOTS = arg[1] or ".", arg[2]
local Kit = dofile(REPO .. "/tests/kit.lua").boot(REPO)
local ok = Kit.ok
G_reader_settings:saveSetting("virtual_keyboard_enabled", true)   -- (the emulator has a physical keyboard)
require("cyberui/twin").mine = function() return true end
require("cyberui/skin/all").install(false)

local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local InputDialog = require("ui/widget/inputdialog")
local time = require("ui/time")

local function index(widget)
    for i, w in ipairs(UIManager._window_stack) do if w.widget == widget then return i end end
end
local function touch(ges, x, y, direction)
    UIManager:sendEvent(Event:new("Gesture", { ges = ges, direction = direction, time = time.now(),
        pos = Geom:new({ x = math.floor(x), y = math.floor(y), w = 0, h = 0 }) }))
end
-- Draw every window, as KOReader does before a finger can find anything.
local function paint(name)
    local bb = Kit.canvas()
    bb:fill(require("ffi/blitbuffer").COLOR_WHITE)
    for _i, w in ipairs(UIManager._window_stack) do w.widget:paintTo(bb, 0, 0) end
    if name and SHOTS then Kit.png(bb, SHOTS .. "/" .. name .. ".png") end
    bb:free()
end
local function find(popup, pred)
    local function walk(el)
        if pred(el) then return el end
        for _i, c in ipairs(el.children or {}) do local f = walk(c); if f then return f end end
        return el.child and walk(el.child)
    end
    return popup and walk(popup.element)
end
local function button(popup, label)
    return find(popup, function(el) return el.label == label end)
end
local function keyboard(dialog) return dialog._input_widget.keyboard end
-- Tap a button by what it says, where it was drawn.
local function press(popup, label)
    paint()
    local b = button(popup, label)
    ok(b ~= nil, "there is a button " .. label)
    if b then touch("tap", b.x + b.w / 2, b.y + b.h / 2) end
end
local function key(dialog, label) press(keyboard(dialog)._cyber_popup, label) end
local function closeAll()
    while #UIManager._window_stack > 0 do UIManager:close(UIManager._window_stack[#UIManager._window_stack].widget) end
end
local HIDE = require("cyberui/gettext")("HIDE")

-- the text editor's window
local saved
local function editor(more)
    local o = { title = "notes.txt", input = "hello\nworld", fullscreen = true, condensed = true, allow_newline = true,
        cursor_at_end = false, add_nav_bar = true, keyboard_visible = true, scroll_by_pan = true, buttons = { {} },
        reset_callback = function() return "hello\nworld" end,
        save_callback = function(content) saved = content; return true end }
    for k, v in pairs(more or {}) do o[k] = v end
    local d = InputDialog:new(o)
    UIManager:show(d)
    if not d.readonly then d:onShowKeyboard() end
    paint()
    return d
end

do
    local d = editor()
    ok(d._cyber_popup and keyboard(d)._cyber_popup, "the editor and its keyboard are drawn by CyberUI")
    ok(index(d._cyber_popup) < index(keyboard(d)._cyber_popup), "the keyboard is over the editor")
    ok(button(d._cyber_popup, "Save").disabled and button(d._cyber_popup, "Reset").disabled, "nothing to save in an untouched text")
    ok(button(d._cyber_popup, "\u{250B}\u{202F}1"), "the line button shows the line number")
    paint("editor")
    key(d, "a")
    ok(d:getInputText() == "ahello\nworld", "a key types into the editor")
    ok(not button(d._cyber_popup, "Save").disabled and not button(d._cyber_popup, "Reset").disabled, "Save and Reset light up once it is edited")
    ok(index(d._cyber_popup) < index(keyboard(d)._cyber_popup), "and the keyboard is still over the editor")
    key(d, "\u{21E7}")
    key(d, "B")
    ok(d:getInputText() == "aBhello\nworld", "shift works, and the keyboard stays on top through it")
    paint("editor-edited")
    d._input_widget:moveCursorToCharPos(#"aBhello\n" + 1)
    ok(d.curr_line_num ~= 2 or button(d._cyber_popup, "\u{250B}\u{202F}2"), "the line button follows KOReader's line number")
    key(d, "c")
    ok(d.curr_line_num == 2 and button(d._cyber_popup, "\u{250B}\u{202F}2"), "typing on the second line shows line 2")
    press(d._cyber_popup, "Save")
    ok(saved == "aBhello\ncworld", "Save saves the text")
    ok(button(d._cyber_popup, "Save").disabled, "and is grey again")
    -- (the notice that it was saved is a window too)
    while UIManager._window_stack[#UIManager._window_stack].widget ~= keyboard(d)._cyber_popup do
        UIManager:close(UIManager._window_stack[#UIManager._window_stack].widget)
    end
    key(d, "x")
    press(d._cyber_popup, "Reset")
    ok(d:getInputText() == "hello\nworld" and button(d._cyber_popup, "Reset").disabled, "Reset brings the text back")
    closeAll()
end

-- the keyboard put away and brought back
do
    local d = editor()
    local tall = d._cyber_popup:box().h
    -- (the page the editor was opened from)
    local page = require("ui/widget/container/widgetcontainer"):new({ name = "page", covers_fullscreen = true })
    table.insert(UIManager._window_stack, 1, { x = 0, y = 0, widget = page })
    UIManager:forceRePaint()
    local painted = false
    page.paintTo = function() painted = true end
    key(d, HIDE)   -- (the press paints it at once, before the next touch)
    UIManager:forceRePaint()
    ok(painted, "the page behind is painted where the keyboard was")
    ok(not d:isKeyboardVisible() and index(d), "HIDE puts the keyboard away and leaves the editor")
    ok(d._cyber_popup:box().h > tall, "which takes the room")
    closeAll()

    d = editor()
    press(d._cyber_popup, "\u{2193}\u{2328}")
    ok(not d:isKeyboardVisible() and button(d._cyber_popup, "\u{2191}\u{2328}"), "the editor's own button hides it and then offers to show it")
    press(d._cyber_popup, "\u{2191}\u{2328}")
    ok(d:isKeyboardVisible() and button(d._cyber_popup, "\u{2193}\u{2328}"), "and brings it back")
    key(d, "a")
    ok(d:getInputText() == "ahello\nworld" and not button(d._cyber_popup, "Save").disabled, "typing works after that")
    local n = 0
    find(d._cyber_popup, function(el) if el.get then n = #(el.get()) end end)
    ok(n == #"ahello\nworld", "and the field shows the text KOReader has now")

    -- Find: a window with a check box, drawn by KOReader over the editor
    press(d._cyber_popup, "Find")
    paint("editor-find")
    local f = UIManager._window_stack[#UIManager._window_stack - 2].widget
    ok(f._added_widgets ~= nil and f._cyber_popup == nil, "Find opens as KOReader draws it")
    key(f, "w")
    ok(f:getInputText() == "w", "its keyboard types")
    local function on(widget)
        paint()
        local at = widget.dimen
        touch("tap", at.x + at.w / 2, at.y + at.h / 2)
    end
    on(d.check_button_case)
    ok(d.check_button_case.checked, "its check box is ticked with the keyboard open")
    for _i, b in pairs(f.button_table.buttons_layout[1]) do if b.text == "Find next" then on(b[1]) break end end
    UIManager:_checkTasks()
    ok(index(f) == nil, "Find next runs with the keyboard open")
    ok(d:isKeyboardVisible() and index(d._cyber_popup) < index(keyboard(d)._cyber_popup), "and the editor is back with its keyboard on top")
    ok(d._input_widget.charpos == 8, "at the word found (" .. tostring(d._input_widget.charpos) .. ")")
    closeAll()
    ok(rawget(d, "init") == nil and rawget(d, "refreshButtons") == nil, "a closed window is KOReader's own again")
end

-- a text that cannot be edited
do
    local d = editor({ readonly = true, keyboard_visible = false })
    ok(button(d._cyber_popup, "Read only"), "a read only text says so")
    closeAll()
end

-- a window with a check box: every touch beside the keyboard is its own
do
    local pressed
    local d
    d = InputDialog:new({ title = "Search", input = "", buttons = { { { text = "Cancel", id = "close", callback = function() pressed = true end } } } })
    local box = require("ui/widget/checkbutton"):new({ text = "Case sensitive", parent = d })
    d:addWidget(box)
    UIManager:show(d)
    d:onShowKeyboard()
    paint("checkbox")
    local b = d.button_table:getButtonById("close")[1].dimen
    touch("tap", b.x + b.w / 2, b.y + b.h / 2)
    UIManager:_checkTasks()
    ok(pressed, "its button runs with the keyboard open")
    ok(d:isKeyboardVisible(), "and the keyboard stays")
    local kb = keyboard(d)._cyber_popup:box()
    touch("tap", kb.x + 1, kb.y + 1)
    ok(d:isKeyboardVisible(), "a tap between keys does nothing")
    touch("swipe", kb.x + 40, kb.y + 40, "west")
    ok(d:isKeyboardVisible() and index(d), "nor does a swipe over them")
    touch("tap", 2, 2)
    ok(not d:isKeyboardVisible() and index(d), "a tap beside the window puts the keyboard away, as in KOReader")
    closeAll()
end

-- a styled window over a list: a touch beside the card never reaches the list
do
    local chosen
    local menu = require("ui/widget/menu"):new({ title = "List", item_table = { { text = "One", callback = function() chosen = true end } } })
    UIManager:show(menu)
    local d = InputDialog:new({ title = "Edit note", input = "x", allow_newline = true,
        buttons = { { { text = "Cancel", id = "close", callback = function() end } } } })
    UIManager:show(d)
    d:onShowKeyboard()
    paint("note")
    key(d, "a")
    ok(d:getInputText() == "xa", "a note is typed into")
    touch("tap", 60, 100)
    ok(not d:isKeyboardVisible() and not chosen, "a tap beside the card hides the keyboard and goes no further")
    closeAll()
end

-- a popup that shrinks keeps its place in the stack
do
    local Popup = require("cyberui/popup")
    local Label = require("cyberui/ui/label")
    local function pop(w) return Popup:new({ element = Label:new({ text = "x", width = w }) }) end
    local a, b, c = pop(200), pop(100), pop(100)
    for _i, p in ipairs({ a, b, c }) do UIManager:show(p) end
    a:redraw(Label:new({ text = "x", width = 50 }))
    ok(index(a) == 1 and index(b) == 2 and index(c) == 3 and #UIManager._window_stack == 3, "a popup that shrinks stays under those over it")
    c:redraw(Label:new({ text = "x", width = 50 }))
    ok(index(c) == 3, "the top one stays on top")
    closeAll()
end

-- search results: KOReader's marks for bold words
do
    local Text = require("cyberui/gfx/text")
    local T = require("ui/widget/textboxwidget")
    local H, B, E = T.PTF_HEADER, T.PTF_BOLD_START, T.PTF_BOLD_END
    local plain, marked = "the god Odin seems", H .. "the god " .. B .. "Odin" .. E .. " seems"
    ok(Text.width("heading", marked) == Text.width("heading", plain), "marks take no room")
    local function ink(s)
        local bb = Kit.canvas(500, 60)
        bb:fill(require("ffi/blitbuffer").COLOR_WHITE)
        local w = Text.draw(bb, 5, 5, "heading", s, require("ffi/blitbuffer").COLOR_BLACK)
        local dark, left = 0, 0
        local edge = 5 + Text.width("heading", "the god")
        for y = 0, 59 do for x = 0, 499 do
            local v = 255 - bb:getPixel(x, y):getColor8().a
            dark = dark + v
            if x < edge then left = left + v end
        end end
        bb:free()
        return w, dark, left
    end
    local w1, d1, l1 = ink(plain)
    local w2, d2, l2 = ink(marked)
    ok(w1 == w2 and l1 == l2, "the words around the found one are drawn as ever")
    ok(d2 > d1, "the found word is darker")
    ok(select(2, ink(H .. plain)) == d1, "a mark alone draws nothing")
    for _i, room in ipairs({ 60, 90, 120, 150 }) do
        local bare = Text.fit("heading", marked, room):gsub("\239\191[\177-\179]", "")
        ok(bare == Text.fit("heading", plain, room), "marked text is shortened where plain text is, at " .. room)
        ok(Text.width("heading", Text.fit("heading", marked, room)) <= room, "and fits " .. room)
    end
    ok(Text.width("heading", H .. "\u{5E9}\u{5DC}" .. B .. "\u{5D5}\u{5DD}" .. E) == Text.width("heading", "\u{5E9}\u{5DC}\u{5D5}\u{5DD}"), "nor in right to left text")
    local items = {}
    for i = 1, 5 do items[i] = { text = marked, mandatory = tostring(i) } end
    items[6] = { text = H .. string.rep("so very long ", 8) .. B .. "Odin" .. E, mandatory = "6" }
    UIManager:show(require("ui/widget/menu"):new({ title = "Search results", item_table = items }))
    paint("search")
    closeAll()
end

Kit.finish("typing")
