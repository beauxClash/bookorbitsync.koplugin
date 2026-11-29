--- Drives the real sync plugin inside the KOReader emulator against a real
-- BookOrbit server, together with KOReader's own statistics and Progress sync
-- plugins: menus, sign-in, reading, closing the book, going offline.
-- Results go to $BOSYNC_EMU_OUT/results.txt, screenshots next to it.
local OUT = os.getenv("BOSYNC_EMU_OUT")
if not OUT then return { disabled = true } end

local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local LuaSettings = require("luasettings")
local DataStorage = require("datastorage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")

local Driver = WidgetContainer:extend{ name = "bookorbitsynctest", is_doc_only = false }

local SERVER = os.getenv("BOSYNC_EMU_SERVER")
-- Not the book the headless test uses, so the two never meet on the server.
local BOOK = "/out/books/Mara Lind/A Field Guide to Rain/A Field Guide to Rain.epub"
local results = assert(io.open(OUT .. "/results.txt", "w"))
local failures = 0

local function report(line)
    results:write(line, "\n")
    results:flush()
    logger.info("BookOrbitSyncTest:", line)
end

local function check(name, ok, detail)
    if not ok then failures = failures + 1 end
    report((ok and "PASS  " or "FAIL  ") .. name
        .. ((not ok and detail ~= nil) and ("  -> " .. tostring(detail)) or ""))
    return ok
end

local script

local function sleep(seconds)
    UIManager:scheduleIn(seconds, function() assert(coroutine.resume(script)) end)
    coroutine.yield()
end

local function waitFor(seconds, fn)
    local deadline = os.time() + seconds
    while true do
        local value = fn()
        if value or os.time() >= deadline then return value end
        sleep(0.25)
    end
end

local function reader() return require("apps/reader/readerui").instance end

local function top()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget
end

local function topText()
    local w = top()
    return w and tostring(w.text or w.title or "") or ""
end

local shots = 0
local function shoot(name)
    UIManager:forceRePaint()
    shots = shots + 1
    local path = string.format("%s/%02d-%s.png", OUT, shots, name)
    Device.screen:shot(path)
    check("screenshot " .. name, io.open(path) ~= nil, path)
end

local function findButton(widget, label, seen)
    seen = seen or {}
    if type(widget) ~= "table" or seen[widget] then return nil end
    seen[widget] = true
    if widget.text == label and type(widget.callback) == "function" and widget.onTapSelectButton then
        return widget
    end
    for k, v in pairs(widget) do
        if type(v) == "table" and k ~= "show_parent" and k ~= "parent" and k ~= "ui" and k ~= "dialog" then
            local found = findButton(v, label, seen)
            if found then return found end
        end
    end
end

local function tap(label)
    local button = findButton(top(), label)
    check("tap \"" .. label .. "\"", button ~= nil)
    if button then button.callback() end
    sleep(0.5)
end

local function fill(...)
    local dialog = top()
    for i, value in ipairs({ ... }) do dialog.input_fields[i]:setText(value) end
end

local function dismiss()
    if top() and top().text then UIManager:close(top()) end
    sleep(0.3)
end

local function openBook()
    require("apps/reader/readerui"):showReader(BOOK)
    return waitFor(15, function() local r = reader() return r and r.document and r.bookorbitsync end)
end

-- The test books are one page long: reading is time spent on that page,
-- which the statistics plugin saves when the book closes.
local function read(seconds) sleep(seconds) end

-- The plugin's own state file, as saved on disk.
local function syncState()
    return LuaSettings:open(DataStorage:getSettingsDir() .. "/bookorbitsync.lua")
end

-- What BookOrbit has for the test book, through the plugin's own client.
local function serverBook(plugin)
    local client = plugin:client()
    local page = client:json("GET", "/koreader/plugin/catalog/books?q=Field%20Guide")
    local id = page and page.items and page.items[1] and page.items[1].id
    return id and client:json("GET", "/koreader/plugin/catalog/books/" .. tostring(id))
end

local function run()
    sleep(2)
    -- The setting a Kindle needs for quiet syncing; Progress sync checks it.
    G_reader_settings:saveSetting("wifi_enable_action", "turn_on")

    check("the book opens", openBook())
    local plugin = reader().bookorbitsync
    check("plugin loaded in the reader", plugin ~= nil)
    check("not signed in yet", plugin:client() == nil)
    -- Reading statistics count pages read for 5 seconds or more; shorten that.
    reader().statistics.settings.min_sec = 1

    -- An entry in Tools, no button in the menu bar.
    local menu = reader().menu
    menu:onShowMenu()
    sleep(0.5)
    local touchmenu = menu.menu_container[1]
    local extra_tab, entry = false, nil
    for i, tab in ipairs(touchmenu.tab_item_table) do
        if tostring(tab.id):find("bookorbit") then extra_tab = true end
        if tab.id == "tools" then
            touchmenu:switchMenuTab(i)
            for j, item in ipairs(tab) do
                if item.text == "Sync for BookOrbit" then
                    entry = item
                    check("right below Progress sync", tab[j - 1] and tab[j - 1].text == "Progress sync",
                          tab[j - 1] and tab[j - 1].text)
                end
            end
        end
    end
    check("no button in the menu bar", not extra_tab)
    check("Sync for BookOrbit is in Tools", entry ~= nil)
    sleep(0.3)
    shoot("tools-menu")
    touchmenu:onMenuSelect(entry)
    sleep(0.5)
    shoot("sync-menu")
    menu:onCloseReaderMenu()
    sleep(0.3)

    -- Sign in: a wrong password first.
    plugin:showSignIn()
    sleep(0.5)
    fill(SERVER, "kobo", "wrong")
    tap("Sign in")
    check("a wrong password is reported", waitFor(5, function() return topText():find("did not accept", 1, true) end), topText())
    dismiss()
    plugin:showSignIn()
    sleep(0.5)
    fill(SERVER .. "/", "kobo", "kopass")
    shoot("sign-in")
    tap("Sign in")
    check("signed in", waitFor(5, function() return plugin:client() ~= nil end))
    dismiss()
    local shared = G_reader_settings:readSetting("bookorbit") or {}
    check("the login is saved where the other BookOrbit plugins read it",
          shared.server_url == SERVER and shared.username == "kobo", shared.server_url)

    -- Progress sync: one tap.
    plugin:useForProgressSync()
    sleep(1)
    while top() and top().text do dismiss() end
    local kosync = reader().kosync.settings
    check("Progress sync points at BookOrbit", kosync.custom_server == SERVER .. "/api/v1/koreader", kosync.custom_server)
    check("Progress sync has the login", kosync.username == "kobo" and kosync.userkey == shared.userkey)
    check("Progress sync syncs automatically", kosync.auto_sync == true)
    check("the menu shows it as set", plugin:progressSyncUsesBookOrbit())

    -- Read a few pages, mark the book, close it: everything goes out quietly.
    read(3)
    reader().doc_settings:saveSetting("summary", { status = "complete", modified = os.date("%Y-%m-%d"), rating = 5 })
    reader():onHome() -- "Go to file browser"
    check("back in the file browser", waitFor(10, function() return reader() == nil end))
    sleep(1)
    check("nothing popped up on close", top() and top().text == nil, topText())
    local last = syncState():readSetting("last") or {}
    check("close sent the reading and the status", tostring(last.text):find("^Sent 1 reading event and the book's status"), last.text)

    check("the book opens again", openBook())
    plugin = reader().bookorbitsync
    local book = serverBook(plugin) or {}
    check("BookOrbit has the book as read", book.readStatus == "read", book.readStatus)
    check("BookOrbit has the rating", book.rating == 5, book.rating)
    check("Progress sync sent the position", book.progress and (book.progress.percentage or 0) > 0,
          book.progress and book.progress.percentage)

    -- Offline: going to sleep keeps the book for later; Wi-Fi coming back sends it.
    reader().statistics.settings.min_sec = 1
    read(2)
    local isOnline = NetworkMgr.isOnline
    NetworkMgr.isOnline = function() return false end
    plugin:onSuspend()
    local pending = syncState():readSetting("pending") or {}
    check("offline sleep keeps the book for later", next(pending) ~= nil)
    NetworkMgr.isOnline = isOnline
    UIManager:broadcastEvent(Event:new("NetworkConnected"))
    check("Wi-Fi coming back sends it", waitFor(10, function()
        return next(syncState():readSetting("pending") or {}) == nil
    end))

    -- The gesture action says what happened.
    Dispatcher:execute({ bookorbitsync_sync_book = true })
    check("the gesture action reports", waitFor(10, function()
        return topText():find("Up to date", 1, true) or topText():find("^Sent", 1)
    end), topText())
    shoot("gesture-sync")
    dismiss()

    menu = reader().menu
    menu:onShowMenu()
    sleep(0.5)
    touchmenu = menu.menu_container[1]
    for i, tab in ipairs(touchmenu.tab_item_table) do
        if tab.id == "tools" then
            touchmenu:switchMenuTab(i)
            for _j, item in ipairs(tab) do
                if item.text == "Sync for BookOrbit" then touchmenu:onMenuSelect(item) end
            end
        end
    end
    sleep(0.5)
    shoot("sync-menu-signed-in")
    menu:onCloseReaderMenu()

    report(failures == 0 and "ALL PASSED" or (failures .. " FAILED"))
    results:close()
    UIManager:quit()
end

function Driver:init()
    if UIManager._bosync_test_started then return end
    UIManager._bosync_test_started = true
    script = coroutine.create(function()
        local ok, err = xpcall(run, debug.traceback)
        if not ok then
            check("scenario ran to the end", false, err)
            report(failures .. " FAILED (in emulator)")
            results:close()
            UIManager:quit()
        end
    end)
    UIManager:scheduleIn(1, function() assert(coroutine.resume(script)) end)
end

return Driver
