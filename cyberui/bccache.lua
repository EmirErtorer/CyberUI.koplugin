-- CyberUI's own modules kept compiled. KOReader reads every Lua file from its
-- source at each start, and parsing the modules CyberUI's home needs is a good
-- part of its start on an e-reader. The first time a module is loaded after an
-- install or an update it is read from source as usual and its compiled form
-- saved in KOReader's cache folder (a moment later, when the screen is drawn);
-- later starts load that copy. Each copy
-- starts with a line naming the source it was made from (size, age) and the
-- Lua that made it, and is used only while all three still match; anything
-- else is read from source again. A checksum goes with it: a file cut short or
-- damaged by a sudden power off must never be run as compiled code.
--
-- The modules a start loads are also kept together in one pack file, made a
-- few seconds after the first screen, so the next start reads one file
-- instead of one per module (each module in it is still checked against its
-- source the same way). Each module in the pack is let go once it is loaded,
-- and the rest once the start is over.

local lfs = require("libs/libkoreader-lfs")

local BcCache = {}

local PREFIX = "cyberui/"

local root      -- the plugin folder (the sources)
local dir       -- the folder of the compiled copies

local PACK = "start.pack"
local PACK_HEAD = "CYBERUI-PACK 2"
local SAVE_AFTER_S = 2   -- how long a copy made after the start waits to be written
local pack      -- name -> { stamp, crc, bytes }: the pack read at install, until packed again
local started   -- the modules loaded so far this start, in order: { name, stamp }, until packed
local unsaved = {}   -- modules read from source whose copies are still to be written: { copy, stamp, chunk }

local sum   -- bytes -> their checksum as text (set by install)

-- The checksum function: zlib's crc32, or nil where KOReader has none.
local function checksum()
    local ffi = require("ffi")
    local ok, z = pcall(function() return ffi.loadlib("z", 1) end)
    if not ok then return nil end
    pcall(ffi.cdef, "unsigned long crc32(unsigned long, const unsigned char *, unsigned int);")
    local fn = function(bytes) return tostring(tonumber(z.crc32(0, bytes, #bytes))) end
    return pcall(fn, "x") and fn or nil
end

-- The line a copy must start with: the source's size and age, and the Lua.
local function stampOf(attr)
    return attr.size .. ":" .. attr.modification .. ":" .. (jit and jit.version or "lua")
end

-- The file a module's copy is kept in (one folder, no subfolders).
local function copyOf(name)
    return dir .. "/" .. name:gsub("/", "~") .. ".bc"
end

-- The bytes of a module's copy (without its stamp line) when it matches `stamp`.
local function copyBytes(copy, stamp)
    local f = io.open(copy, "rb")
    if not f then return nil end
    local line = f:read("*l")
    local crc = line == stamp and f:read("*l")
    local bytes = crc and f:read("*a")
    f:close()
    if not bytes or sum(bytes) ~= crc then return nil end
    return bytes, crc
end

-- The module's chunk from its copy, when the copy matches `stamp`.
local function fromCopy(copy, stamp)
    local bytes = copyBytes(copy, stamp)
    return bytes and loadstring(bytes) or nil
end

-- Read the pack file: name -> { stamp, crc, bytes }, or nil when there is none or
-- it is not one. (Module by module, so each is let go on its own.)
local function readPack()
    local f = io.open(dir .. "/" .. PACK, "rb")
    if not f then return nil end
    local at = f:read("*l") == PACK_HEAD and {} or nil
    local line = at and f:read("*l")
    while line do
        local name, stamp, crc, len = line:match("^([^\t]+)\t([^\t]+)\t(%d+)\t(%d+)$")
        len = tonumber(len)
        local bytes = len and f:read(len)
        if not bytes or #bytes ~= len then at = nil; break end
        at[name] = { stamp = stamp, crc = crc, bytes = bytes }
        line = f:read("*l")
    end
    f:close()
    return at
end

-- The module's chunk from the pack, when its entry matches `stamp`. Its bytes
-- are let go: nothing loads a module twice.
local function fromPack(name, stamp)
    local e = pack and pack[name]
    if not e or e.stamp ~= stamp or not e.bytes then return nil end
    local bytes = e.bytes
    e.bytes = nil
    return sum(bytes) == e.crc and loadstring(bytes) or nil
end

-- Save the compiled form of `chunk` under `stamp`.
local function save(copy, stamp, chunk)
    local ok, bytes = pcall(string.dump, chunk)
    if not ok then return end
    local f = io.open(copy, "wb")
    if not f then return end
    f:write(stamp, "\n", sum(bytes), "\n", bytes)
    f:close()
end

-- Write the copies of the modules read from source so far.
function BcCache.saveCopies()
    local list = unsaved
    unsaved = {}
    for _i, u in ipairs(list) do save(u[1], u[2], u[3]) end
end

-- Keep `chunk` to be saved: with the pack when the start is still going on,
-- or else once what is going on now is done.
local function saveLater(copy, stamp, chunk)
    unsaved[#unsaved + 1] = { copy, stamp, chunk }
    if not started and #unsaved == 1 then require("ui/uimanager"):scheduleIn(SAVE_AFTER_S, BcCache.saveCopies) end
end

-- Load module `name` from its copy, or from source (then saving a copy).
-- Returns the module's chunk, or nil to leave it to Lua's own loaders.
local function loadModule(name)
    if name:sub(1, #PREFIX) ~= PREFIX then return nil end
    local src = root .. "/" .. name .. ".lua"
    local attr = lfs.attributes(src)
    if not attr or attr.mode ~= "file" then return nil end
    local stamp = stampOf(attr)
    if started then started[#started + 1] = { name, stamp } end
    local chunk = fromPack(name, stamp)
    if chunk then return chunk end
    local copy = copyOf(name)
    chunk = fromCopy(copy, stamp)
    if chunk then return chunk end
    local err
    chunk, err = loadfile(src)
    if not chunk then error(err, 0) end
    saveLater(copy, stamp, chunk)
    return chunk
end

-- The start is over: write the copies waiting, keep the modules the start
-- loaded in the pack for the next one (written again only when they changed),
-- and let go of the pack read at this start.
function BcCache.packStart()
    BcCache.saveCopies()
    if not started then return end
    local list, old = started, pack or {}
    started, pack = nil, nil
    local same, n = true, 0
    for _name in pairs(old) do n = n + 1 end
    for _i, m in ipairs(list) do same = same and old[m[1]] ~= nil and old[m[1]].stamp == m[2] end
    if same and n == #list then return end
    local parts = { PACK_HEAD .. "\n" }
    for _i, m in ipairs(list) do
        local bytes, crc = copyBytes(copyOf(m[1]), m[2])
        if bytes then parts[#parts + 1] = m[1] .. "\t" .. m[2] .. "\t" .. crc .. "\t" .. #bytes .. "\n" .. bytes end
    end
    local tmp = dir .. "/" .. PACK .. ".new"
    local f = io.open(tmp, "wb")
    if not f then return end
    f:write(table.concat(parts))
    f:close()
    os.rename(tmp, dir .. "/" .. PACK)
end

-- Put the loader in front of Lua's own, for modules under `plugin_root`,
-- keeping the copies in `cache_dir`. Does nothing when the folder cannot be made.
function BcCache.install(plugin_root, cache_dir)
    if root then return end
    sum = checksum()
    if not sum then return end
    if lfs.attributes(cache_dir, "mode") ~= "directory" and not lfs.mkdir(cache_dir) then return end
    root, dir = plugin_root, cache_dir
    pack, started = readPack(), {}
    table.insert(_G.package.loaders, 2, function(name)
        local ok, chunk = pcall(loadModule, name)
        if ok then return chunk end
        return nil
    end)
end

return BcCache
