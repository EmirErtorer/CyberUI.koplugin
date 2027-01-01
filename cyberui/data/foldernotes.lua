-- What a folder's tile shows of it, kept between starts: how many books are
-- inside and which comes first. Reading that means asking about every file in
-- every folder on the page, so the answer is remembered until the folder
-- changes on disk. Written while nothing is going on, or when KOReader closes.

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")

local FolderNotes = {}

FolderNotes.file = nil   -- where they are kept; a test sets another file before first use
FolderNotes.WAIT_S = 2   -- seconds after a folder was read that the notes are written
FolderNotes.MAX = 400    -- folders remembered

local store              -- the file, opened on first use
local changed = false    -- is there anything to write?

-- The notes: dir -> { mtime, count, first }.
local function notes()
    if not store then
        store = LuaSettings:open(FolderNotes.file or (DataStorage:getDataDir() .. "/cache/cyberui-folders.lua"))
    end
    return store:readSetting("folders", {})
end

-- Write what was noted since the last time.
function FolderNotes.flush()
    if not changed then return end
    changed = false
    store:flush()
end

-- What is known of `dir` as it is now: { count, first }. When it changed, or
-- was never read, `read(dir)` is asked for the list of books in it.
function FolderNotes.get(dir, read)
    local all = notes()
    local mtime = lfs.attributes(dir, "modification")
    local note = all[dir]
    if note and note.mtime == mtime then return note end
    local books = read(dir)
    note = { mtime = mtime, count = #books, first = books[1] }
    local n = 0
    for _dir in pairs(all) do n = n + 1 end
    if n >= FolderNotes.MAX then
        all = {}   -- (folders gone for long stay in it: now and then it starts over)
        store:saveSetting("folders", all)
    end
    all[dir] = note
    if not changed then
        changed = true
        require("ui/uimanager"):scheduleIn(FolderNotes.WAIT_S, FolderNotes.flush)
    end
    return note
end

-- Forget what was read from the file (tests).
function FolderNotes.reset()
    store, changed = nil, false
end

return FolderNotes
