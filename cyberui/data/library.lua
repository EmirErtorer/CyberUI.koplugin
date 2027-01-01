-- The book files on the device: one folder's books and subfolders, a whole
-- library index for counts and search, sorting and filtering by reading state.
-- Folder listings are cached until the folder changes on disk.

local lfs = require("libs/libkoreader-lfs")
local Books = require("cyberui/data/books")
local FolderNotes = require("cyberui/data/foldernotes")
local History = require("cyberui/data/history")
local Settings = require("cyberui/settings")
local filemanagerutil = require("apps/filemanager/filemanagerutil")

local Library = {}

local listings = {}   -- dir -> { mtime, folders, books }
local index           -- { books = {paths}, built = time } for the whole library
local last_added      -- the last list put in the order of Library.added: { books, n, out }
local last_sort       -- the last sort asked for and its answer (turning a page asks again)
local modified = {}   -- file -> when it was last changed, as its folder was listed
local generation = 0  -- counts resets of the library (what a cached sort key was read from)

local MAX_DEPTH = 8
-- A phone's whole storage can hold tens of thousands of folders: the walk stops
-- after this many, so the first screen is never held up by it.
local MAX_FOLDERS = 3000

-- KOReader's home folder (KOReader before 2026 has no getHomeFolder).
local function homeFolder()
    if filemanagerutil.getHomeFolder then return filemanagerutil.getHomeFolder() end
    return G_reader_settings:readSetting("home_dir") or require("device").home_dir or "."
end

-- The library's top folder (KOReader's home folder), as configured; only a
-- relative one is made absolute, so paths keep the form history and
-- collections store them in.
function Library.home()
    local home = homeFolder():gsub("(.)/+$", "%1")
    if home:sub(1, 1) ~= "/" then home = require("ffi/util").realpath(home) or home end
    return home
end

-- The folders from the library home down to `dir` (just `dir` when it lies
-- outside the home), so Back goes up one folder at a time.
function Library.trailTo(dir)
    local home = Library.home()
    local trail = { home }
    if dir == home then return trail end
    if dir:sub(1, #home + 1) ~= home .. "/" then return { dir } end
    local path = home
    for name in dir:sub(#home + 2):gmatch("[^/]+") do
        path = path .. "/" .. name
        trail[#trail + 1] = path
    end
    return trail
end

-- Where the library opens: the folder the reader chose (if it is still
-- there), else the home. A trail as `trailTo` makes it.
function Library.startTrail()
    local dir = Settings.get("library_start_dir")
    if dir and lfs.attributes(dir, "mode") == "directory" then return Library.trailTo(dir) end
    return { Library.home() }
end

-- `list` sorted by name whatever the capitals, `name` giving each entry's
-- (each is put in small letters once, not at every comparison).
local function byName(list, name)
    local low = {}
    for _i, e in ipairs(list) do low[e] = name(e):lower() end
    table.sort(list, function(a, b) return low[a] < low[b] end)
end

-- Books and subfolders directly inside `dir`, names sorted.
function Library.list(dir)
    local mtime = lfs.attributes(dir, "modification")
    local cached = listings[dir]
    if cached and cached.mtime == mtime then return cached end
    local folders, books, attr = {}, {}, {}
    local ok, iter, state = pcall(lfs.dir, dir)
    if ok then
        for name in iter, state do
            if name:sub(1, 1) ~= "." and not name:match("%.sdr$") then
                local path = dir .. "/" .. name
                local found = lfs.attributes(path, attr)   -- (the same table filled again for each file)
                if found and attr.mode == "directory" then
                    folders[#folders + 1] = { path = path, name = name }
                elseif found and attr.mode == "file" and Books.isBook(path) then
                    books[#books + 1] = path
                    modified[path] = attr.modification
                end
            end
        end
    end
    byName(folders, function(f) return f.name end)
    byName(books, function(b) return b end)
    cached = { mtime = mtime, folders = folders, books = books }
    listings[dir] = cached
    return cached
end

-- What a folder's tile shows: { count, first } of the books directly inside.
function Library.inside(dir)
    return FolderNotes.get(dir, function() return Library.list(dir).books end)
end

-- Every book under the home folder (walked once, then cached until a change
-- marks it stale). Linked folders are not followed (a link back up would be
-- walked again and again), nor is Android's own data folder; the walk is cut off
-- after MAX_FOLDERS folders.
function Library.all()
    if index and not index.stale then return index.books end
    local books, seen = {}, 0
    local home = Library.home()
    local function walk(dir, depth)
        seen = seen + 1
        local l = Library.list(dir)
        for _i, b in ipairs(l.books) do books[#books + 1] = b end
        if depth < MAX_DEPTH then
            for _i, f in ipairs(l.folders) do
                if seen >= MAX_FOLDERS then return end
                if lfs.symlinkattributes(f.path, "mode") ~= "link" and not (dir == home and f.name == "Android") then
                    walk(f.path, depth + 1)
                end
            end
        end
    end
    walk(home, 0)
    index = { books = books, built = os.time() }
    if Settings.get("library_count") ~= #books then Settings.save("library_count", #books) end
    return books
end

-- Number of books in the library (as last counted), or nil before the
-- index is first built.
function Library.count()
    return index and #index.books or nil
end

-- The number to show for the library: the index's, or before it is walked
-- this session (a moment after the first screen), the one counted last time.
function Library.shownCount()
    return Library.count() or Settings.get("library_count")
end

-- Is the index missing or out of date?
function Library.stale()
    return not index or index.stale == true
end

-- Forget cached listings so the next look reads the disk again; the index is
-- kept for its count until it is walked again.
function Library.reset()
    listings, modified = {}, {}
    last_sort, last_added = nil, nil
    generation = generation + 1
    if index then index.stale = true end
end

-- When a file was last changed (known from listing its folder, or asked for).
local function modifiedAt(path)
    local t = modified[path]
    if not t then
        t = lfs.attributes(path, "modification") or 0
        modified[path] = t
    end
    return t
end

-- Sort keys for each sort order.
-- (`opened` is the history's file -> last opened map, read once per sort.)
local SORTS = {
    recent = function(p, opened) return -(opened[p] or 0), -modifiedAt(p) end,
    title = function(p) return Books.info(p).title:lower(), 0 end,
    author = function(p) return (Books.info(p).author or "~"):lower(), 0 end,
    added = function(p) return -modifiedAt(p), 0 end,
    series = function(p) local i = Books.info(p); return (i.series or "~"):lower(), tonumber(i.series_index) or 0 end,
    progress = function(p) return -Books.state(p).percent, 0 end,
    pages = function(p) return -(Books.info(p).pages or 0), 0 end,
    size = function(p) return -(lfs.attributes(p, "size") or 0), 0 end,
}
Library.SORTS = { "recent", "title", "author", "series", "added", "progress", "pages", "size" }

-- A sorted copy of `books` by an order of Library.SORTS; `reverse` turns the
-- order round. The same list sorted the same way, with nothing read or
-- changed since, gives the last answer again.
function Library.sort(books, order, reverse)
    local stamp = Books.revision .. "/" .. History.stamp()
    local l = last_sort
    if l and l.books == books and l.n == #books and l.order == order and l.reverse == reverse and l.stamp == stamp then
        return l.out
    end
    local out = Library.sortNow(books, order, reverse)
    last_sort = { books = books, n = #books, order = order, reverse = reverse, stamp = stamp, out = out }
    return out
end

-- Sort keys already read, for the last two orders sorted by: order ->
-- { stamp, a = path -> first key, b = path -> second key }. A key stays while
-- nothing it is read from changes: the books' info, the history and the
-- library on disk.
local keys, keys_order = {}, {}

-- The cached keys for `order` as of `stamp` (keeping two orders at most).
local function keysFor(order, stamp)
    -- this order to the front, the third most recent one dropped
    for i = #keys_order, 1, -1 do
        if keys_order[i] == order then table.remove(keys_order, i) end
    end
    table.insert(keys_order, 1, order)
    for i = #keys_order, 3, -1 do keys[keys_order[i]] = nil; keys_order[i] = nil end
    local kc = keys[order]
    if kc and kc.stamp == stamp then return kc end
    kc = { stamp = stamp, a = {}, b = {} }
    keys[order] = kc
    return kc
end

-- Every book in the order last opened: those opened come first, and all the
-- others stay in the order they were added, which only changes with the files.
-- So opening a book moves it to the front without sorting the library again.
local function sortRecent(books)
    local opened = History.openedMap()
    if not (last_added and last_added.books == books and last_added.n == #books) then
        last_added = { books = books, n = #books, out = Library.sortNow(books, "added") }
    end
    local out, rest = {}, {}
    for _i, p in ipairs(last_added.out) do
        if opened[p] then out[#out + 1] = p else rest[#rest + 1] = p end
    end
    local place = {}   -- (books opened in the same second stay as they were)
    for i, p in ipairs(out) do place[p] = i end
    table.sort(out, function(x, y)
        if opened[x] ~= opened[y] then return opened[x] > opened[y] end
        return place[x] < place[y]
    end)
    for _i, p in ipairs(rest) do out[#out + 1] = p end
    return out
end

-- Sort without looking at the last answer.
function Library.sortNow(books, order, reverse)
    if not SORTS[order] then order = "recent" end
    if order == "recent" and not reverse then return sortRecent(books) end
    local key = SORTS[order]
    local opened = History.openedMap()
    local kc = keysFor(order, generation .. "/" .. Books.revision .. "/" .. History.stamp())
    local ka, kb = kc.a, kc.b
    local out = {}
    for i, p in ipairs(books) do
        if ka[p] == nil then ka[p], kb[p] = key(p, opened) end
        out[i] = p
    end
    local desc = reverse == true
    table.sort(out, function(x, y)
        local ax, ay = ka[x], ka[y]
        if ax ~= ay then return (ax < ay) ~= desc end
        local bx, by = kb[x], kb[y]
        if bx ~= by then return (bx < by) ~= desc end
        return x < y
    end)
    return out
end

-- Reading-state filters: which statuses each one keeps.
local FILTERS = {
    all = nil,
    reading = { reading = true },
    unread = { new = true },
    done = { complete = true },
}
Library.FILTERS = { "all", "reading", "unread", "done" }

-- The books matching a filter, and how many books each filter keeps.
function Library.filter(books, filter)
    local counts = { all = #books, reading = 0, unread = 0, done = 0 }
    local keep = FILTERS[filter]
    local out = {}
    for _i, p in ipairs(books) do
        local status = Books.status(p)
        if status == "reading" then counts.reading = counts.reading + 1
        elseif status == "new" then counts.unread = counts.unread + 1
        elseif status == "complete" then counts.done = counts.done + 1 end
        if not keep or keep[status] then out[#out + 1] = p end
    end
    return out, counts
end

-- Books whose title, author or file name contain every word of `query`.
function Library.search(query)
    local words = {}
    for w in query:lower():gmatch("%S+") do words[#words + 1] = w end
    if #words == 0 then return {} end
    local out = {}
    for _i, p in ipairs(Library.all()) do
        local info = Books.info(p)
        local hay = (info.title .. " " .. (info.authors or "") .. " " .. (info.series or "") .. " " .. p):lower()
        local all = true
        for _j, w in ipairs(words) do
            if not hay:find(w, 1, true) then all = false; break end
        end
        if all then out[#out + 1] = p end
    end
    return out
end

return Library
