-- CyberUI's own settings, kept in settings/cyberui.lua next to KOReader's.
-- One shared store so every module reads and writes the same file.

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")

local Settings = {}

Settings.revision = 0   -- counts changes (what was painted from them may be old)

Settings.SOON_S = 0.5    -- how long Settings.saveSoon waits

local store
local soon = false   -- is a write waiting (see Settings.saveSoon)?

-- Open the settings file on first use.
local function open()
    if not store then
        store = LuaSettings:open(DataStorage:getSettingsDir() .. "/cyberui.lua")
    end
    return store
end

-- Read a setting, or `default` when it was never saved.
function Settings.get(key, default)
    local v = open():readSetting(key)
    if v == nil then return default end
    return v
end

-- Save a setting in memory; flush() writes it to disk.
function Settings.set(key, value)
    Settings.revision = Settings.revision + 1
    open():saveSetting(key, value)
end

-- Save a setting and write it to disk at once.
function Settings.save(key, value)
    Settings.set(key, value)
    Settings.flush()
end

-- Write pending changes to disk.
function Settings.flush()
    soon = false
    if store then store:flush() end
end

-- Save a setting, and write it to disk a moment later: for what changes while
-- a book opens or closes, when the reader is waiting for the screen and a write
-- would hold it up. Settings.finish writes it at once.
function Settings.saveSoon(key, value)
    Settings.set(key, value)
    if soon then return end
    soon = true
    require("ui/uimanager"):scheduleIn(Settings.SOON_S, Settings.finish)
end

-- Write what Settings.saveSoon still holds (the device sleeps, KOReader ends).
function Settings.finish()
    if soon then Settings.flush() end
end

return Settings
