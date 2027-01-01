-- An update swaps a plugin's files while the version that was there is still
-- running, until KOReader is restarted. A module it loads only then must come
-- from the same version: the old copy waits beside the plugin until the next
-- start (see install/unpack.lua), and is where the running one loads from.

local lfs = require("libs/libkoreader-lfs")

local OldCopy = {}

-- From here on, modules not loaded yet that are in `folder` (the old copy of a
-- plugin that was just replaced) are loaded from there.
function OldCopy.use(folder)
    table.insert(_G.package.loaders, 2, function(name)
        if not name:find("/", 1, true) then return nil end
        local file = folder .. "/" .. name .. ".lua"
        if lfs.attributes(file, "mode") ~= "file" then return nil end
        return (loadfile(file))
    end)
end

-- For a module that a version without this file may load right after it was
-- updated: the same module of the version running, or nil when that is this one.
function OldCopy.instead(name)
    local running = _G.package.loaded["cyberui/version"]
    local root = require("cyberui/paths").root
    local new = running and loadfile(root .. "/cyberui/version.lua")
    if not new or new() == running then return nil end
    local dir, plugin = string.match(root, "^(.*)/([^/]+)/?$")
    local old = dir .. "/." .. plugin .. ".previous"
    if lfs.attributes(old .. "/" .. name .. ".lua", "mode") ~= "file" then return nil end
    OldCopy.use(old)
    return loadfile(old .. "/" .. name .. ".lua")()
end

return OldCopy
