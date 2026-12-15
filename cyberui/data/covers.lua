-- Book covers scaled to the size they are shown at, from CoverBrowser's cache.
-- Scaled covers are kept in a small most-recently-used cache so screens repaint
-- without decoding or scaling again.

local RenderImage = require("ui/renderimage")
local Books = require("cyberui/data/books")
local Settings = require("cyberui/settings")

local Covers = {}

Covers.revision = 0   -- counts covers forgotten (one may look different now)

local MAX = 36
local cache = {}   -- key -> { bb, used }
local count = 0
local tick = 0

-- CoverBrowser's book info cache, or nil.
local function bim()
    local ok, m = pcall(require, "bookinfomanager")
    return ok and m or nil
end

-- Drop the least recently used cover.
local function evict()
    local oldest, oldest_key
    for k, e in pairs(cache) do
        if not oldest or e.used < oldest then oldest, oldest_key = e.used, k end
    end
    if oldest_key then
        if cache[oldest_key].bb then cache[oldest_key].bb:free() end
        cache[oldest_key] = nil
        count = count - 1
    end
end

-- Does a cover fill its frame, whatever its proportions? Off by default.
function Covers.stretch()
    return Settings.get("cover_stretch", false)
end

-- `img` (freed here) scaled to fit w x h, to exactly w x h when stretching.
local function fit(img, w, h, stretch)
    local nw, nh = w, h
    if not stretch then
        local cw, ch = img:getWidth(), img:getHeight()
        local scale = math.min(w / cw, h / ch)
        nw, nh = math.max(1, math.floor(cw * scale)), math.max(1, math.floor(ch * scale))
    end
    return RenderImage:scaleBlitBuffer(img, nw, nh, true)
end

-- Keep a scaled cover (or that there is none) under its key.
local function keep(key, bb)
    if count >= MAX then evict() end
    cache[key] = { bb = bb or false, used = tick }
    count = count + 1
    return bb
end

-- The cover of `path` scaled to fit w x h (to exactly w x h when stretching),
-- or nil when there is none.
function Covers.get(path, w, h)
    local stretch = Covers.stretch()
    local key = path .. "|" .. w .. "|" .. h .. (stretch and "|stretch" or "")
    tick = tick + 1
    local e = cache[key]
    if e then e.used = tick; return e.bb end
    -- a book CoverBrowser already looked through and found no cover in needs no look in its cache
    local info = Books.known(path)
    if info and info.no_cover then return nil end
    local m = bim()
    local bi = m and m:getBookInfo(path, true)
    local bb
    if bi and bi.cover_bb then
        bb = fit(bi.cover_bb, w, h, stretch)
    end
    return keep(key, bb)
end

-- The picture in image file `file` (a cover a plugin keeps itself) scaled like a
-- book's, or nil. A file that is not there yet is asked for again next time.
function Covers.file(file, w, h)
    local stretch = Covers.stretch()
    local key = file .. "|" .. w .. "|" .. h .. (stretch and "|stretch" or "")
    tick = tick + 1
    local e = cache[key]
    if e then e.used = tick; return e.bb end
    if require("libs/libkoreader-lfs").attributes(file, "mode") ~= "file" then return nil end
    local ok, img = pcall(RenderImage.renderImageFile, RenderImage, file, false)
    return keep(key, ok and img and fit(img, w, h, stretch) or nil)
end

-- Forget the covers of one book, or all of them; `missing_only`: only where
-- none was found (one may have been extracted since).
function Covers.forget(path, missing_only)
    Covers.revision = Covers.revision + 1
    for k, e in pairs(cache) do
        if (not path or k:sub(1, #path + 1) == path .. "|") and not (missing_only and e.bb) then
            if e.bb then e.bb:free() end
            cache[k] = nil
            count = count - 1
        end
    end
end

return Covers
