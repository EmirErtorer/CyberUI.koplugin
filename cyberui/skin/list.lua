-- KOReader's lists in CyberUI's style: the table of contents, the bookmarks
-- and highlights, history, collections, and every other list a plugin makes
-- with KOReader's Menu. KOReader keeps the items, what a tap or a hold on one
-- does, and what happens to the list as items change; the list only shows the
-- page of them the screen has room for. File browsers are left to KOReader, but the
-- window for choosing a folder gets a button for choosing the one it is in.

local Anatomy = require("cyberui/skin/anatomy")
local Core = require("cyberui/skin/core")

local Screen = require("device").screen

local Skin = {}

-- The Menu a widget is, or holds as its first part (the table of contents is a menu in a container).
local function menuOf(widget)
    local function is(w) return type(w) == "table" and Anatomy.is(w, "ui/widget/menu") and type(w.item_table) == "table" end
    local menu = is(widget) and widget or (is(widget[1]) and widget[1]) or nil
    -- the file browser is KOReader's (CyberUI has its own library); choosing a folder is a list like any other
    if menu and Anatomy.is(menu, "ui/widget/filechooser") and not Anatomy.is(menu, "ui/widget/pathchooser") then return nil end
    return menu
end

-- The index of the item the list should open at: the current one, else the page KOReader shows.
local function startIndex(menu)
    local t = menu.item_table
    return t.current or (menu.itemnumber and menu.itemnumber > 0 and menu.itemnumber)
        or (((menu.page or 1) - 1) * (menu.perpage or 1) + 1)
end

-- The mark of an item that opens and closes (a chapter with sub-chapters): which way it points
-- is read from KOReader's own button for it.
local function mark(item)
    local icon = type(item.state) == "table" and item.state.icon or ""
    if icon:find("collapse", 1, true) then return "\u{25BE}" end
    return icon:find("expand", 1, true) and "\u{25B8}" or "\u{25E6}"
end

-- Saved items (the bookmarks list) show their kind by an icon: KOReader gives each item a `type`.
local KIND_ICONS = { highlight = "pen", note = "notes", bookmark = "bookmark" }   -- i18n: keep

-- What a saved item says: the passage (or the note, for a note), and under it where it is.
local function savedItem(item)
    local title = (item.type == "note" and item.note) or item.text_orig or item.text or ""
    local meta = {}
    if item.chapter and item.chapter ~= "" then meta[#meta + 1] = item.chapter end
    if item.datetime then meta[#meta + 1] = item.datetime:match("^%S+") or item.datetime end
    return title, #meta > 0 and table.concat(meta, " // ") or nil
end

-- The row KOReader's folder chooser adds for the folder it is in ("long-press to choose it"): a
-- visible button does that here, so the row is not shown.
local function currentFolderRow(menu, item)
    return menu.select_directory and menu.show_current_dir_for_hold and type(item.path) == "string" and item.path:sub(-2) == "/."
end

-- Is this item of a table of contents (a chapter with a depth and a page)?
local function chapter(item)
    return item.page ~= nil and item.depth ~= nil
end

-- The mark at the end of a row: a switch for a setting that is on or off (a tick when it is one of
-- several to choose from), an arrow for one that opens a submenu.
function Skin.trailing(item)
    local Controls = require("cyberui/ui/controls")
    local Icon = require("cyberui/ui/icon")
    local Theme = require("cyberui/theme")
    local function call(fn) local ok, v = pcall(fn); return ok and v end
    if type(item.checked_func) == "function" then
        local on = call(item.checked_func) == true
        if item.radio then return Icon:new({ name = on and "check" or "plus", size = 20, width = Theme.px(26), color = on and "accent" or "muted" }) end
        return Controls.Toggle:new({ on = on, on_tap = false })   -- (only shows the state: the tap belongs to the row)
    end
    if item.checked == true then return Icon:new({ name = "check", size = 20, width = Theme.px(26), color = "accent" }) end
    if item.sub_item_table ~= nil or type(item.sub_item_table_func) == "function" or item._zen_has_submenu then
        return Icon:new({ name = "forward", size = 18, width = Theme.px(26) })
    end
    return nil
end

-- How a plugin's list shows the covers it keeps itself (Rakuyomi's library and search):
-- "cover" (a cover in each row), "grid" with its number of columns, or nil for plain rows.
-- Read from the rows the plugin has just built, so switching its view follows.
local function coverView(menu)
    local first = menu.item_group and menu.item_group[1]
    if type(first) ~= "table" then return nil end
    if type(first.manga_cover) == "string" then return "cover" end
    for _i, w in ipairs(menu.item_group) do
        if type(w) == "table" and type(w.manga_cover) == "string" then return "cover" end
        for _j, cell in ipairs(w) do
            if type(cell) == "table" and type(cell.manga_cover) == "string" then
                return "grid", math.max(1, tonumber(menu.grid_columns) or #w)
            end
        end
    end
    return nil
end

-- The path of an item's own cover image (a file:// address), or nil.
local function coverFile(item)
    local file = type(item.manga_cover) == "string" and item.manga_cover:match("^file://(.+)")
    return file and (file:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end)) or nil
end

-- One item as a cover with its title and what KOReader shows on the right under it.
local function tile(menu, item, index, w, h)
    local Cover = require("cyberui/ui/cover")
    local Label = require("cyberui/ui/label")
    local Layout = require("cyberui/ui/layout")
    local Menu = require("ui/widget/menu")
    local Text = require("cyberui/gfx/text")
    item.idx = index
    local title = Menu.getMenuText(item)
    local right = item.mandatory_func and item.mandatory_func() or item.mandatory
    return Layout.Column:new({ width = w, height = h,
        on_tap = function() menu:onMenuSelect(item, { x = 0.5, y = 0.5 }) end,
        on_hold = function() menu:onMenuHold(item) end,
        children = {
            Cover:new({ image = coverFile(item), title = title, width = w, height = h - Text.height("small") - Text.height("mono_small") }),
            Label:new({ text = title, kind = "small" }),
            Label:new({ text = right and tostring(right) or "", kind = "mono_small", color = "muted" }),
        } })
end

-- One item as a list row. A tap on the title chooses the item; KOReader tells a tap on the
-- opening mark from one on the title by where the tap fell (as it does for its own rows), so the
-- mark sends the left edge and the title the middle.
local function row(menu, item, index, cover_h)
    local Button = require("cyberui/ui/button")
    local ListRow = require("cyberui/ui/listrow")
    local Menu = require("ui/widget/menu")
    local Layout = require("cyberui/ui/layout")
    local Theme = require("cyberui/theme")
    item.idx = index
    local mandatory = item.mandatory_func and item.mandatory_func() or item.mandatory
    local current = menu.item_table.current
    local title, meta = Menu.getMenuText(item), nil
    local icon = KIND_ICONS[item.type]
    if icon then title, meta = savedItem(item) end
    -- (a file shows the cover CyberUI draws for it, in the reader's chosen cover style; a folder an icon)
    local chosen = not icon and type(item.path) == "string" and Anatomy.is(menu, "ui/widget/filechooser")
    if chosen and not item.is_file then icon = "folder" end
    -- in a table of contents, the chapters already passed are dimmed and the one you are in is marked
    local passed = chapter(item) and current and index < current
    -- what a plugin's own entries carry (ZenOS: a glyph in front, a switch or a tick for a setting that is
    -- on or off, an arrow for a submenu, a small line under the name) is kept, not dropped
    if type(item._zen_display_text) == "string" then title = item._zen_display_text end
    if type(item._zen_settings_breadcrumb) == "string" and item._zen_settings_breadcrumb ~= "" then meta = item._zen_settings_breadcrumb end
    if cover_h and not meta and type(item.post_text) == "string" then meta = item.post_text end
    local trailing = Skin.trailing(item)
    if trailing then title = title:gsub("%s*\u{25B8}$", "") end   -- (the arrow at the end of the row says it)
    local built = ListRow.build({
        glyph = type(item.icon_glyph) == "string" and not icon and item.icon_glyph or nil, trailing = trailing,
        title = title, meta = meta, icon = icon, value = mandatory ~= nil and tostring(mandatory) or nil,
        value_color = (item.mandatory_dim or item.dim or passed) and "muted" or "ink", dim = item.dim or passed,
        title_kind = (current == index or item.bold) and "title" or nil,
        path = (not icon and (type(item.file) == "string" and item.file or (chosen and item.is_file and item.path))) or nil,
        image = cover_h and (coverFile(item) or "") or nil,   -- (none: a card with the title)
        height = cover_h,
        thumb_w = cover_h and math.floor(cover_h * 0.7) or nil, thumb_h = cover_h,
        on_tap = function() menu:onMenuSelect(item, { x = 0.5, y = 0.5 }) end,
        on_hold = function() menu:onMenuHold(item) end,
    })
    built.grow = true
    -- the chapter you are in has a bar in the accent colour down its left edge
    if chapter(item) and current == index then
        local Panel = require("cyberui/ui/panel")
        built = Panel:new({ shape = "rail", line = "accent", pad = { 0, 0, 0, Theme.px(14) }, grow = true, child = built })
    end
    local parts = {}
    local indent = tonumber(item.indent)
    if indent and indent > 0 then parts[#parts + 1] = Layout.Spacer:new({ width = math.min(Theme.px(60), indent) }) end
    if item.state then
        parts[#parts + 1] = Button:new({ label = mark(item), variant = "tab", kind = "title", width = Theme.get().size.touch,
            on_tap = function() menu:onMenuSelect(item, { x = 0, y = 0.5 }) end })
    end
    parts[#parts + 1] = built   -- (in a row always: `grow` of the row's content is about its width, never its height)
    return Layout.Row:new({ children = parts })
end

-- What the window says it is: KOReader's title of a folder chooser ("Long-press folder's name to
-- choose it") is about a way of choosing the button here makes plain, so it says what the window is for.
local function titleOf(menu)
    local title = tostring(menu.title or "")
    local gettext = require("gettext")
    local _ = require("cyberui/gettext")
    if menu.select_directory and not menu.select_file and title == gettext("Long-press folder's name to choose it") then
        return _("Choose a folder")
    end
    return title
end

-- The items to show, as { item, index in KOReader's list } pairs.
local function visible(menu)
    local out = {}
    for i, item in ipairs(menu.item_table) do
        if not currentFolderRow(menu, item) then out[#out + 1] = { item, i } end
    end
    return out
end

-- Under the list: what a list can do beyond its rows. Choosing the folder that is open is
-- the one thing a folder chooser is for, so it gets a button.
local function footer(menu)
    local Specs = require("cyberui/skin/specs")
    local _ = require("cyberui/gettext")
    if not (menu.select_directory and menu.show_current_dir_for_hold and menu.onMenuHold and menu.path) then return {} end
    return { Specs.wide({ text = _("Choose this folder"), is_enter_default = true,
        callback = function() menu:onMenuHold({ path = menu.path .. "/." }) end }, nil, "check") }
end

-- The whole list as it is now, on page `page` of the ones the screen holds.
local function page(menu, state)
    local Button = require("cyberui/ui/button")
    local Fullpage = require("cyberui/skin/fullpage")
    local Layout = require("cyberui/ui/layout")
    local Text = require("cyberui/gfx/text")
    local Theme = require("cyberui/theme")
    local th = Theme.get()
    local items = visible(menu)
    local extra = footer(menu)
    local room = Fullpage.room(#extra)
    local view, cols = coverView(menu)
    local row_h = Theme.px(view == "cover" and 110 or 54)
    local per = math.max(view == "cover" and 1 or 3, math.floor(room / row_h))
    local gap, cell_w, cell_h = th.space.m, nil, nil
    if view == "grid" then
        -- (a screen too low for one row of covers gets more, smaller ones in a row)
        local wide = Screen:getWidth() - 2 * th.space.xl
        repeat
            cell_w = math.floor((wide - gap * (cols - 1)) / cols)
            cell_h = math.floor(cell_w * 1.4) + Text.height("small") + Text.height("mono_small")
            cols = cols + 1
        until cell_h <= room or cell_w < Theme.px(60)
        cols = cols - 1
        per = cols * math.max(1, math.floor((room + gap) / (cell_h + gap)))
    end
    local pages = math.max(1, math.ceil(#items / per))
    -- a folder chooser that went into another folder starts at its first page
    if state.path ~= menu.path then state.path, state.page = menu.path, nil end
    local first = 1
    for k, pair in ipairs(items) do if pair[2] >= startIndex(menu) then first = k; break end end
    state.page = math.max(1, math.min(state.page or math.ceil(first / per), pages))
    local rows = {}
    for k = (state.page - 1) * per + 1, math.min(state.page * per, #items), view == "grid" and cols or 1 do
        if view == "grid" then
            local cells = {}
            for i = k, math.min(k + cols - 1, state.page * per, #items) do cells[#cells + 1] = tile(menu, items[i][1], items[i][2], cell_w, cell_h) end
            rows[#rows + 1] = Layout.Row:new({ gap = gap, height = cell_h, children = cells })
        else
            rows[#rows + 1] = row(menu, items[k][1], items[k][2], view == "cover" and row_h or nil)
        end
    end
    local actions = {}
    if menu.title_bar_left_icon and menu.onLeftButtonTap then
        actions[1] = Button:new({ icon = menu.title_bar_left_icon == "home" and "home" or "menu", variant = "icon", width = th.size.touch,
            on_tap = function() menu:onLeftButtonTap() end, on_hold = menu.onLeftButtonHold and function() menu:onLeftButtonHold() end or nil })
    end
    local back = (menu.onReturn and menu.paths and #menu.paths > 0) and function() menu:onReturn() end or function() menu:onClose() end
    return Fullpage.build({
        title = titleOf(menu), path = menu.subtitle and tostring(menu.subtitle) or (#extra > 0 and menu.path) or nil, on_back = back, actions = actions,
        rows = rows, row_gap = view == "grid" and gap or nil, page = state.page, pages = pages, footer = extra, show = function(p)
            state.page = p
            if state.redraw then state.redraw() end
        end,
    })
end

Core.register({
    name = "list",
    matches = function(widget) return menuOf(widget) ~= nil end,
    present = function(widget)
        local menu = menuOf(widget)
        local state = {}
        state.redraw = function() Core.redraw(widget, page(menu, state)) end
        -- KOReader changes the items and the page: the list follows
        local update_items, switch = menu.updateItems, menu.switchItemTable
        menu.updateItems = function(self, ...)
            local r = update_items(self, ...)
            if widget._cyber_popup then state.redraw() end
            return r
        end
        -- a new list starts on its first page (or the current item's); the same list changed (a chapter opened) stays
        menu.switchItemTable = function(self, new_title, ...)
            local before = self.title
            local r = switch(self, new_title, ...)
            if new_title ~= nil and new_title ~= before then state.page = nil end
            if widget._cyber_popup then state.redraw() end
            return r
        end
        return {
            element = page(menu, state),
            place = function() return 0, 0 end,
            on_outside = function() end,
            on_back = function() menu:onClose(); return true end,
            on_swipe = function(dir)
                -- a swipe down closes a list that has a title, as KOReader's own lists do
                if dir == "south" then
                    if not menu.no_title then menu:onClose() end
                    return
                end
                if dir == "west" then state.page = (state.page or 1) + 1 elseif dir == "east" then state.page = (state.page or 1) - 1 else return end
                state.redraw()
            end,
        }
    end,
})

return Skin
