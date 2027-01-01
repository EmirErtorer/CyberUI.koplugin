-- Covers ready to draw, kept on disk: the ones on the first page of the
-- library, on home and on the opening card. A cover CoverBrowser holds has to
-- be looked up, unpacked, scaled and often redrawn as characters, which takes
-- an e-reader a good part of a second for a page of them; a ready one is read
-- straight from its own small file. Files are written while nothing is going
-- on, only a few dozen are kept, and each is used only while the book it was
-- made from has not changed.

local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local ffi = require("ffi")
local lfs = require("libs/libkoreader-lfs")

local CoverStore = {}

CoverStore.MAX = 60       -- files kept
CoverStore.WAIT_S = 2     -- seconds after a cover was made that it is written
CoverStore.dir = nil      -- where they are kept; a test sets another folder

local HEAD = "CYBERUI-COVER 1"
local pending = {}        -- key -> { path, bb }: covers to write
local scheduled = false

-- The folder of the files.
local function folder()
    if not CoverStore.dir then CoverStore.dir = DataStorage:getDataDir() .. "/cache/cyberui-covers" end
    return CoverStore.dir
end

-- A file name part from a string (two hashes, so two names hardly ever meet;
-- the full key is in the file and checked as well).
local function hash(s)
    local a, b = 5381, 52711
    for i = 1, #s do
        local c = s:byte(i)
        a, b = (a * 33 + c) % 4294967296, (b * 31 + c) % 4294967296
    end
    return string.format("%08x%08x", a, b)
end

-- The file of a cover: the book's part first, so all of a book's are found.
local function fileOf(path, key)
    return folder() .. "/" .. hash(path) .. "-" .. hash(key) .. ".cov"
end

-- The line that ties a file to its cover and to the book as it is now, or nil
-- when the book is not there.
local function tag(path, key)
    local attr = lfs.attributes(path)
    return attr and table.concat({ key:gsub("%c", " "), attr.size, attr.modification }, "\t")
end

-- The ready cover of the book `path` under `key` (what it was drawn for), or nil.
function CoverStore.load(path, key)
    local f = io.open(fileOf(path, key), "rb")
    if not f then return nil end
    local head, line, form, data = f:read("*l"), f:read("*l"), f:read("*l"), f:read("*a")
    f:close()
    if head ~= HEAD or line ~= tag(path, key) then return nil end
    local w, h, kind, stride = (form or ""):match("^(%d+) (%d+) (%d+) (%d+)$")
    if not w then return nil end
    w, h, kind, stride = tonumber(w), tonumber(h), tonumber(kind), tonumber(stride)
    local ok, buf, size = pcall(require("ffi/zstd").zstd_uncompress, data, #data)
    if not ok then return nil end
    if tonumber(size) ~= stride * h then
        ffi.C.free(buf)
        return nil
    end
    local bb = Blitbuffer.new(w, h, kind, buf, stride)
    bb:setAllocated(1)   -- (the unpacked picture is freed with the buffer)
    return bb
end

-- Write one cover.
local function write(path, key, bb)
    local line = tag(path, key)
    if not line then return end
    local zstd = require("ffi/zstd")
    local ok, buf, size = pcall(zstd.zstd_compress, bb.data, bb.stride * bb:getHeight())
    if not ok then return end
    local file = fileOf(path, key)
    local f = io.open(file .. ".new", "wb")
    if f then
        f:write(HEAD, "\n", line, "\n", table.concat({ bb:getWidth(), bb:getHeight(), bb:getType(), tonumber(bb.stride) }, " "), "\n",
            ffi.string(buf, size))
        f:close()
        os.rename(file .. ".new", file)
    end
    ffi.C.free(buf)
end

-- Every kept file: { { file, time } }.
local function files()
    local out = {}
    local ok, iter, state = pcall(lfs.dir, folder())
    if not ok then return out end
    for name in iter, state do
        if name:sub(1, 1) ~= "." then
            local file = folder() .. "/" .. name
            out[#out + 1] = { file = file, name = name, time = lfs.attributes(file, "modification") or 0 }
        end
    end
    return out
end

-- Keep no more than MAX files, the oldest go first.
local function prune()
    local all = files()
    if #all <= CoverStore.MAX then return end
    table.sort(all, function(a, b) return a.time < b.time end)
    for i = 1, #all - CoverStore.MAX do os.remove(all[i].file) end
end

-- Write the covers waiting, now (nothing is going on, or KOReader is closing).
function CoverStore.flush()
    scheduled = false
    if not next(pending) then return end
    local dir = folder()
    if lfs.attributes(dir, "mode") ~= "directory" and not lfs.mkdir(dir) then pending = {}; return end
    for key, e in pairs(pending) do write(e.path, key, e.bb) end
    pending = {}
    prune()
end

-- Ask for the cover `bb` of the book `path` to be kept under `key`. The
-- buffer stays the caller's: CoverStore.drop before it is freed.
function CoverStore.keep(path, key, bb)
    pending[key] = { path = path, bb = bb }
    if scheduled then return end
    scheduled = true
    require("ui/uimanager"):scheduleIn(CoverStore.WAIT_S, CoverStore.flush)
end

-- The cover under `key` is about to be freed: it is not written any more.
function CoverStore.drop(key)
    pending[key] = nil
end

-- Forget what is kept of one book, or everything.
function CoverStore.forget(path)
    local start = path and hash(path)
    for key, e in pairs(pending) do
        if not path or e.path == path then pending[key] = nil end
    end
    for _i, f in ipairs(files()) do
        if not start or f.name:sub(1, #start) == start then os.remove(f.file) end
    end
end

return CoverStore
