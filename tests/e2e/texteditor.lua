-- In the whole app: a search through a real book from KOReader's own search window (its check
-- box and buttons work with the keyboard open, and the results show the found word without
-- boxes), then KOReader's text editor plugin (type, save to disk, line number, HIDE, close).
local H = ...
local UIManager = require("ui/uimanager")
require("cyberui/settings").set("styled_widgets", true)
G_reader_settings:saveSetting("virtual_keyboard_enabled", true)   -- (the emulator has a physical keyboard)
local _ = require("gettext")
local path = H.out .. "/note.txt"

local function ui() return require("apps/reader/readerui").instance end
local function index(widget)
    for i, e in ipairs(UIManager._window_stack) do if e.widget == widget then return i end end
end
-- Tap a button KOReader drew itself.
local function tapWidget(w)
    local d = (w[1] and w[1].dimen and w[1].dimen.x) and w[1].dimen or w.dimen
    H.tapAt(d.x + d.w / 2, d.y + d.h / 2)
end

H.step(1.5, function()
    -- a book KOReader lays out itself (its results carry the marks whatever the kind)
    for _i, b in ipairs(require("cyberui/data/library").all()) do
        local file = type(b) == "table" and (b.path or b.file) or b
        if type(file) == "string" and file:lower():match("%.epub$") then H.app().openBook(b) return end
    end
    H.check(false, "there is an EPUB to search in")
end)
H.step(4, function()
    ui().search:onShowFulltextSearchInput("")
    ui().search.input_dialog:onShowKeyboard()
end)
H.step(1, function()
    local d = ui().search.input_dialog
    H.check(d:isKeyboardVisible() and d._input_widget.keyboard._cyber_popup ~= nil, "the search window opens with CyberUI's keyboard")
    d:setInputText("")
    H.typeKeys("the")
    H.check(d:getInputText() == "the", "it is typed into: " .. d:getInputText())
    local case = ui().search.check_button_case
    local before = case.checked
    tapWidget(case)
    H.check(case.checked ~= before, "its check box works with the keyboard open")
    tapWidget(case)
    H.shot("1-search")
    for _i, b in ipairs(d.button_table.buttons_layout[1]) do
        if b.text == require("gettext").pgettext("Search text", "All") then tapWidget(b) break end
    end
end)
H.step(8, function()
    H.shot("2-results")
    local found = ui().search.findall_results
    H.check(found and #found > 0, "All searches with the keyboard open: " .. tostring(found and #found))
    local el = H.findWhere(function(e) return type(e.text) == "string" and e.text:find("\239\191\178", 1, true) end)
    H.check(el ~= nil, "the results are CyberUI's list, with KOReader's marks")
    if el then
        local Text = require("cyberui/gfx/text")
        local bare = el.text:gsub("\239\191[\177-\179]", "")
        H.check(Text.width(el.kind, el.text) == Text.width(el.kind, bare), "which take no room")
    end
    ui().search.result_menu:onClose()
end)

local input
H.step(1.5, function()
    local f = io.open(path, "w"); f:write("first\nsecond"); f:close()
    ui().texteditor:checkEditFile(path)
end)
H.step(1.5, function()
    input = ui().texteditor.input
    H.check(index(input._cyber_popup) < index(input._input_widget.keyboard._cyber_popup), "the text editor opens with the keyboard over it")
    H.check(H.find("\u{250B}\u{202F}1") ~= nil, "it shows the line number")
    H.typeKeys("abc")
    H.check(input:getInputText() == "abcfirst\nsecond", "it is typed into: " .. input:getInputText())
    H.shot("3-editor")
    H.tap(_("Save"))
end)
H.step(1.5, function()
    local f = io.open(path); local s = f:read("*a"); f:close()
    H.check(s:gsub("\n$", "") == "abcfirst\nsecond", "Save writes the file: " .. s:gsub("\n", "|"))
end)
H.step(3, function() H.tap(require("cyberui/gettext")("HIDE")) end)
H.step(1, function()
    H.check(not input:isKeyboardVisible() and index(input) ~= nil, "HIDE puts the keyboard away")
    H.shot("4-hidden")
    H.tap(_("Close"))
end)
H.step(1, function()
    H.check(index(input) == nil and input._cyber_popup == nil, "Close closes the editor")
    H.shot("5-closed")
end)
