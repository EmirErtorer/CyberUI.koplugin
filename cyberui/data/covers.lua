-- Book covers at the size and in the look they are shown, made from
-- CoverBrowser's cache. They are kept in a small most-recently-used cache, so
-- screens repaint without decoding, scaling or drawing them again.

local RenderImage = require("ui/renderimage")
local Books = require("cyberui/data/books")
local CoverStore = require("cyberui/data/coverstore")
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

-- Free one cover.
local function drop(key)
    CoverStore.drop(key)
    if cache[key].bb then cache[key].bb:free() end
    cache[key] = nil
    count = count - 1
end

-- Drop the least recently used cover.
local function evict()
    local oldest, oldest_key
    for k, e in pairs(cache) do
        if not oldest or e.used < oldest then oldest, oldest_key = e.used, k end
    end
    if oldest_key then drop(oldest_key) end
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

-- Keep a cover (or that there is none) under its key.
local function keep(key, bb)
    if count >= MAX then evict() end
    cache[key] = { bb = bb or false, used = tick }
    count = count + 1
    return bb
end

-- The key of a cover: whose it is, its size and how it is drawn.
local function keyOf(source, w, h, art)
    return source .. "|" .. w .. "|" .. h .. (Covers.stretch() and "|stretch" or "") .. (art and "|" .. art.id or "")
end

-- The cached cover under `key`: whether it is there, and its buffer (false
-- when it is known that there is none).
local function cached(key)
    tick = tick + 1
    local e = cache[key]
    if not e then return false end
    e.used = tick
    return true, e.bb
end

-- `img` (freed here) scaled to w x h and, when `art` is given, redrawn by it.
local function finish(img, w, h, art)
    local scaled = fit(img, w, h, Covers.stretch())
    if not art then return scaled end
    local drawn = art.draw(scaled)
    scaled:free()
    return drawn
end

-- The cover of `path` scaled to fit w x h (to exactly w x h when stretching),
-- or nil when there is none. `art` redraws it: { id, draw(img) -> buffer }
-- (see Ascii.art). With `ready` it is also kept on disk, ready for the next
-- start (see CoverStore).
function Covers.get(path, w, h, art, ready)
    local key = keyOf(path, w, h, art)
    local known, bb = cached(key)
    if known then return bb end
    -- a book CoverBrowser already looked through and found no cover in needs no look in its cache
    local info = Books.known(path)
    if info and info.no_cover then return nil end
    bb = ready and CoverStore.load(path, key)
    if bb then return keep(key, bb) end
    local m = bim()
    local bi = m and m:getBookInfo(path, true)
    bb = bi and bi.cover_bb and finish(bi.cover_bb, w, h, art) or nil
    if ready and bb then CoverStore.keep(path, key, bb) end
    return keep(key, bb)
end

-- The picture in image file `file` (a cover a plugin keeps itself) scaled and
-- drawn like a book's, or nil. A file that is not there yet is asked for again next time.
function Covers.file(file, w, h, art)
    local key = keyOf(file, w, h, art)
    local known, bb = cached(key)
    if known then return bb end
    if require("libs/libkoreader-lfs").attributes(file, "mode") ~= "file" then return nil end
    local ok, img = pcall(RenderImage.renderImageFile, RenderImage, file, false)
    return keep(key, ok and img and finish(img, w, h, art) or nil)
end

-- Forget the covers of one book, or all of them; `missing_only`: only where
-- none was found (one may have been extracted since).
function Covers.forget(path, missing_only)
    Covers.revision = Covers.revision + 1
    for k, e in pairs(cache) do
        if (not path or k:sub(1, #path + 1) == path .. "|") and not (missing_only and e.bb) then
            drop(k)
        end
    end
end

return Covers
