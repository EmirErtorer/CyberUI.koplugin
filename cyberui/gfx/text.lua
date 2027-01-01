-- Text drawing for every widget: measures and paints a line in any theme
-- colour (KOReader's own text path is grey only), with letter spacing,
-- capitals, ellipsis and word wrap. Widths are cached per face and string.
-- A `kind` is a text kind ("body", "title"...) in the chosen font set, or a
-- { kind, font_set_id } pair to show another set (the Fonts page does).

local RenderText = require("ui/rendertext")
local TextWidget = require("ui/widget/textwidget")
local Utf8Proc = require("ffi/utf8proc")
local Case = require("cyberui/i18n/case")
local Color = require("cyberui/theme/color")
local I18n = require("cyberui/gettext")
local Theme = require("cyberui/theme")
local Utf8Safe = require("cyberui/utf8safe")

local Text = {}

Text.revision = 0   -- counts resets (fonts or sizes changed)

local ELLIPSIS = "…"
local widths = setmetatable({}, { __mode = "k" })   -- face spec -> { n, map = str -> width }
local WIDTHS_PER_SPEC = 1024

local byte = string.byte

-- The byte at `i` of `s` when it lies before `stop`, else 0x80 (a missing
-- continuation byte counts as an empty one).
local function cont(s, i, stop)
    return i < stop and byte(s, i) or 0x80
end

-- Decode a UTF-8 string into a list of code points: each lead byte (ASCII,
-- or 0xC2 to 0xF4) with the continuation bytes after it is one code point,
-- and a stray byte is skipped. (A loop over bytes, not gmatch, which LuaJIT
-- cannot compile: every line of text drawn went through it.)
local function codepoints(s)
    local out, n, i, len = {}, 0, 1, #s
    while i <= len do
        local b1 = byte(s, i)
        if b1 < 0x80 or (b1 >= 0xC2 and b1 <= 0xF4) then
            local j = i + 1
            while j <= len do
                local c = byte(s, j)
                if c < 0x80 or c > 0xBF then break end
                j = j + 1
            end
            local cp
            if b1 < 0x80 then cp = b1
            elseif b1 < 0xE0 then cp = (b1 - 0xC0) * 0x40 + cont(s, i + 1, j) - 0x80
            elseif b1 < 0xF0 then
                cp = (b1 - 0xE0) * 0x1000 + (cont(s, i + 1, j) - 0x80) * 0x40 + cont(s, i + 2, j) - 0x80
            else
                cp = (b1 - 0xF0) * 0x40000 + (cont(s, i + 1, j) - 0x80) * 0x1000
                    + (cont(s, i + 2, j) - 0x80) * 0x40 + cont(s, i + 3, j) - 0x80
            end
            n = n + 1
            out[n] = cp
            i = j
        else
            i = i + 1
        end
    end
    return out
end
Text.codepoints = codepoints

-- The code points of a string measured or drawn lately (a line is measured
-- to fit, then drawn): kept for short strings, so the same line is decoded
-- once. The list given back is shared: read it, do not change it.
local decoded, decoded_n = {}, 0
local DECODED_MAX, DECODED_LEN = 512, 160
local function cpsOf(s)
    local cps = decoded[s]
    if cps then return cps end
    cps = codepoints(s)
    if #s <= DECODED_LEN then
        if decoded_n >= DECODED_MAX then decoded, decoded_n = {}, 0 end
        decoded[s] = cps
        decoded_n = decoded_n + 1
    end
    return cps
end

-- KOReader marks bold words inside a text with three characters (TextBoxWidget's "Poor Text
-- Formatting": the found word in search results): the text has marks, bold starts, bold ends.
-- They have no width and are never drawn.
local MARK_FIRST, BOLD_START, MARK_LAST = 0xFFF1, 0xFFF2, 0xFFF3
local MARKS = "\239\191[\177-\179]"

-- Does the string hold Hebrew or Arabic letters? Those need joining and right
-- to left order, which KOReader's shaping does and the glyph by glyph path
-- below does not.
local function isRTL(s)
    return s:find("[\214-\219]") ~= nil or s:find("\239[\172-\187]") ~= nil
end

local shaped = setmetatable({}, { __mode = "k" })   -- face -> { str -> shaped line }

local glyphs = setmetatable({}, { __mode = "k" })   -- face -> { code point -> glyph }
local GLYPHS_PER_FACE = 1024

-- A glyph of `face`: KOReader's (its cache keys each glyph by a string built
-- for every lookup), kept here by code point once asked for. The glyphs stay
-- valid while held: KOReader frees them only when nothing refers to them.
local function glyphOf(face, cp)
    local g = glyphs[face]
    if not g then g = { n = 0 }; glyphs[face] = g end
    local glyph = g[cp]
    if glyph then return glyph end
    glyph = RenderText:getGlyph(face, cp, false)
    if g.n >= GLYPHS_PER_FACE then g = { n = 0 }; glyphs[face] = g end
    g[cp], g.n = glyph, g.n + 1
    return glyph
end

-- The shaped line for a right to left string, kept for reuse.
local function shapedLine(face, s)
    local cache = shaped[face]
    if not cache then cache = {}; shaped[face] = cache end
    local tw = cache[s]
    if not tw then
        tw = TextWidget:new({ text = (s:gsub(MARKS, "")), face = face, auto_para_direction = true })
        cache[s] = tw
    end
    return tw
end

-- The face spec for a kind (see the note at the top).
local function specOf(kind)
    if type(kind) == "table" then return Theme.text(kind[1], kind[2]) end
    return Theme.text(kind)
end

-- Shown forms already worked out: face spec -> { language, n, map = str -> shown }.
local showns = setmetatable({}, { __mode = "k" })
local SHOWN_PER_SPEC = 512

-- The string as it is shown for this kind of text (capitals when the style asks).
function Text.shown(kind, s)
    s = tostring(s or "")
    local spec = specOf(kind)
    local lang = I18n.language()
    local memo = showns[spec]
    if not memo or memo.language ~= lang or memo.n >= SHOWN_PER_SPEC then
        memo = { language = lang, n = 0, map = {} }
        showns[spec] = memo
    end
    local out = memo.map[s]
    if out then return out end
    out = Utf8Safe.clean(s)   -- (a string cut inside a character would crash the case and composing calls)
    if spec.caps then
        out = (lang == "tr" or lang == "el") and Case.upper(out, lang) or Utf8Proc.uppercase_dumb(out)
    end
    -- composed form, so accents are part of their letter and not drawn apart
    out = Utf8Proc.normalize_NFC(out)
    memo.map[s] = out
    memo.n = memo.n + 1
    return out
end

-- Width in pixels of an already shown string.
local function measure(spec, s)
    local memo = widths[spec]
    if not memo or memo.n >= WIDTHS_PER_SPEC then memo = { n = 0, map = {} }; widths[spec] = memo end
    local cache = memo.map
    local w = cache[s]
    if w then return w end
    memo.n = memo.n + 1
    local face, track = spec.face, spec.tracking
    if isRTL(s) then
        w = shapedLine(face, s):getWidth()
        cache[s] = w
        return w
    end
    w = 0
    local prev = 0
    local cps = cpsOf(s)
    for i, cp in ipairs(cps) do
        if cp < MARK_FIRST or cp > MARK_LAST then
            local glyph = glyphOf(face, cp)
            if prev ~= 0 then w = w + face.ftsize:getKerning(prev, cp) end
            w = w + glyph.ax + (i < #cps and track or 0)
            prev = cp
        end
    end
    cache[s] = w
    return w
end

-- Width of `s` drawn as `kind`.
function Text.width(kind, s)
    return measure(specOf(kind), Text.shown(kind, s))
end

-- `s` shortened with an ellipsis to fit `max_w` (already shown form).
local fits = setmetatable({}, { __mode = "k" })   -- face spec -> { n, max_w -> { str -> fitted string } }
local FITS_PER_SPEC = 512

local function fitNow(spec, s, max_w)
    local cps = cpsOf(s)
    local function prefix(n)
        local chars = {}
        for i = 1, n do chars[i] = cps[i] end
        return Text.fromCodepoints(chars)
    end
    -- the width of each prefix with the ellipsis after it, added up in one
    -- pass exactly as measure() adds up a string (a right to left string
    -- is shaped, so it is measured whole)
    local width_of
    if isRTL(s) then
        width_of = function(n) return measure(spec, prefix(n) .. ELLIPSIS) end
    else
        local face, track = spec.face, spec.tracking
        local e = cpsOf(ELLIPSIS)[1]
        local e_ax = glyphOf(face, e).ax
        local sums, w, prev = {}, 0, 0
        local function withEllipsis()
            local x = w
            if prev ~= 0 then x = x + face.ftsize:getKerning(prev, e) end
            return x + (e_ax + 0)
        end
        sums[0] = withEllipsis()
        for i, cp in ipairs(cps) do
            if cp < MARK_FIRST or cp > MARK_LAST then
                if prev ~= 0 then w = w + face.ftsize:getKerning(prev, cp) end
                w = w + (glyphOf(face, cp).ax + track)
                prev = cp
            end
            sums[i] = withEllipsis()
        end
        width_of = function(n) return sums[n] end
    end
    -- binary search the longest prefix that fits with the ellipsis
    local lo, hi = 0, #cps
    while lo < hi do
        local mid = math.ceil((lo + hi) / 2)
        if width_of(mid) <= max_w then lo = mid else hi = mid - 1 end
    end
    local kept = prefix(lo):gsub("%s+(" .. MARKS .. ")$", "%1"):gsub("%s+$", "")   -- (no space before the ellipsis)
    return kept .. ELLIPSIS
end

-- `s` as it fits in `max_w`: whole, or shortened with an ellipsis (the same
-- strings are fitted again each time a screen is rebuilt, so answers are kept).
local function fit(spec, s, max_w)
    if measure(spec, s) <= max_w then return s end
    local kept = fits[spec]
    if not kept or kept.n >= FITS_PER_SPEC then kept = { n = 0 }; fits[spec] = kept end
    local at = kept[max_w]
    if not at then at = {}; kept[max_w] = at end
    local out = at[s]
    if not out then
        out = fitNow(spec, s, max_w)
        at[s], kept.n = out, kept.n + 1
    end
    return out
end

-- Encode code points back into UTF-8.
function Text.fromCodepoints(cps)
    local parts = {}
    for i, cp in ipairs(cps) do
        if cp < 0x80 then parts[i] = string.char(cp)
        elseif cp < 0x800 then parts[i] = string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
        elseif cp < 0x10000 then
            parts[i] = string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
        else
            parts[i] = string.char(0xF0 + math.floor(cp / 0x40000), 0x80 + math.floor(cp / 0x1000) % 0x40,
                0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
        end
    end
    return table.concat(parts)
end

-- `s` as shown for `kind`, its start cut with an ellipsis so its end fits
-- `max_w` (a text field shows where typing happens).
function Text.fitTail(kind, s, max_w)
    local spec = specOf(kind)
    s = Text.shown(kind, s)
    if measure(spec, s) <= max_w then return s end
    local cps = codepoints(s)
    local function suffix(n)
        local chars = {}
        for i = #cps - n + 1, #cps do chars[#chars + 1] = cps[i] end
        return Text.fromCodepoints(chars)
    end
    local lo, hi = 0, #cps
    while lo < hi do
        local mid = math.ceil((lo + hi) / 2)
        if measure(spec, ELLIPSIS .. suffix(mid)) <= max_w then lo = mid else hi = mid - 1 end
    end
    return ELLIPSIS .. suffix(lo)
end

-- `s` as shown for `kind`, cut with an ellipsis to fit `max_w` when given.
function Text.fit(kind, s, max_w)
    local spec = specOf(kind)
    s = Text.shown(kind, s)
    if not max_w then return s end
    return fit(spec, s, max_w)
end

-- Draw an already fitted string with its top-left at (x, y); returns its width.
function Text.draw(bb, x, y, kind, s, color)
    s = Utf8Safe.clean(s)
    local spec = specOf(kind)
    local face, track = spec.face, spec.tracking
    local baseline = y + spec.ascent
    color = color or Theme.color("ink")
    if isRTL(s) then
        local tw = shapedLine(face, s)
        tw.fgcolor = color
        tw:paintTo(bb, x, baseline - tw:getBaseline())
        return tw:getWidth()
    end
    local rgb = Color.isRGB(color)
    local pen = 0
    local prev = 0
    local bold = 0
    for _i, cp in ipairs(cpsOf(s)) do
        if cp >= MARK_FIRST and cp <= MARK_LAST then
            bold = cp == BOLD_START and Theme.px(1) or 0
        else
            local glyph = glyphOf(face, cp)
            if prev ~= 0 then pen = pen + face.ftsize:getKerning(prev, cp) end
            local gbb, gx = glyph.bb, x + pen + glyph.l
            for dx = 0, bold, math.max(1, bold) do   -- (a bold letter is drawn twice, a hair apart)
                if rgb then
                    bb:colorblitFromRGB32(gbb, gx + dx, baseline - glyph.t, 0, 0, gbb:getWidth(), gbb:getHeight(), color)
                else
                    bb:colorblitFrom(gbb, gx + dx, baseline - glyph.t, 0, 0, gbb:getWidth(), gbb:getHeight(), color)
                end
            end
            pen = pen + glyph.ax + track
            prev = cp
        end
    end
    return pen - track
end

-- Line height of a kind of text.
function Text.height(kind)
    return specOf(kind).height
end

-- Wrapped lines already worked out: face spec -> { n, map = "max_w|max_lines|str" -> lines }.
-- Only short texts in a few lines (titles on cards and labels) are kept.
local wraps = setmetatable({}, { __mode = "k" })
local WRAPS_PER_SPEC, WRAP_KEEP_LEN = 256, 512

local function wrapNow(spec, s, max_w, max_lines)
    local lines, line = {}, ""
    -- words, with each line break kept as a word of its own
    local words = {}
    for word in s:gsub("\n", " \n "):gmatch("[^ \t]+") do words[#words + 1] = word end
    for i, word in ipairs(words) do
        if word == "\n" then
            lines[#lines + 1] = line
            line = ""
        else
            local try = line == "" and word or (line .. " " .. word)
            if measure(spec, try) <= max_w then
                line = try
            else
                if line ~= "" then lines[#lines + 1] = line end
                line = word
            end
        end
        if max_lines and #lines >= max_lines and i < #words then
            local rest = table.concat(words, " ", i + 1):gsub("%s*\n%s*", " ")
            lines[max_lines] = fit(spec, lines[max_lines] .. " " .. line .. " " .. rest, max_w)
            for j = #lines, max_lines + 1, -1 do lines[j] = nil end
            return lines
        end
    end
    if line ~= "" then lines[#lines + 1] = fit(spec, line, max_w) end
    if max_lines and #lines > max_lines then
        lines[max_lines] = fit(spec, table.concat(lines, " ", max_lines), max_w)
        for i = #lines, max_lines + 1, -1 do lines[i] = nil end
    end
    return lines
end

-- Split `s` into at most `max_lines` lines that fit `max_w`; the last line
-- gets an ellipsis when text is left over. (The list given back may be one
-- kept for the next ask: read it, do not change it.)
function Text.wrap(kind, s, max_w, max_lines)
    local spec = specOf(kind)
    s = Text.shown(kind, s)
    if not max_lines or max_lines > 8 or #s > WRAP_KEEP_LEN then return wrapNow(spec, s, max_w, max_lines) end
    local memo = wraps[spec]
    if not memo or memo.n >= WRAPS_PER_SPEC then
        memo = { n = 0, map = {} }
        wraps[spec] = memo
    end
    local key = max_w .. "|" .. max_lines .. "|" .. s
    local lines = memo.map[key]
    if not lines then
        lines = wrapNow(spec, s, max_w, max_lines)
        memo.map[key] = lines
        memo.n = memo.n + 1
    end
    return lines
end

-- Forget measured widths (faces change with the theme).
function Text.reset()
    Text.revision = Text.revision + 1
    widths = setmetatable({}, { __mode = "k" })
    showns = setmetatable({}, { __mode = "k" })
    fits = setmetatable({}, { __mode = "k" })
    wraps = setmetatable({}, { __mode = "k" })
end

Theme.onChange(Text.reset)

return Text
