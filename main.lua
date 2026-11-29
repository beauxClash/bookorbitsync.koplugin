--[[--
Sync for BookOrbit: sends reading statistics and each book's status, rating and
review to BookOrbit, quietly, the way KOReader's own Progress sync works.

When a book closes or the device goes to sleep, the open book is sent if
the device is online; otherwise it waits and goes out when Wi-Fi comes up or
the next book opens. It never turns Wi-Fi on by itself and shows nothing,
except for actions started from the menu or a gesture.

Reading progress is left to KOReader's Progress sync (kosync), which works
with BookOrbit's server. "Use BookOrbit for Progress sync" fills in its
server and login.

The login is shared with the other BookOrbit plugins, in
G_reader_settings "bookorbit" (server_url, username, userkey).
]]

local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local DocSettings = require("docsettings")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local md5 = require("ffi/sha2").md5
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local Client = require("bookorbitsync_client")
local Sync = require("bookorbitsync_sync")

local BookOrbitSync = WidgetContainer:extend{
    name = "bookorbitsync",
    is_doc_only = true,
}

function BookOrbitSync:init()
    self.store = LuaSettings:open(DataStorage:getSettingsDir() .. "/bookorbitsync.lua")
    self.network_task = function() self:syncQuietly(nil) end
    self:onDispatcherRegisterActions()
    self:placeAfterProgressSync()
    self.ui.menu:registerToMainMenu(self)
end

-- Puts the menu entry right below Progress sync in Tools, where KOReader
-- keeps its own syncing. Falls back to the end of Tools.
function BookOrbitSync:placeAfterProgressSync()
    local tools = require("ui/elements/reader_menu_order").tools
    if not tools then return end
    for i, id in ipairs(tools) do
        if id == "bookorbit_sync" then return end
        if id == "progress_sync" then
            table.insert(tools, i + 1, "bookorbit_sync")
            return
        end
    end
end

function BookOrbitSync:onDispatcherRegisterActions()
    Dispatcher:registerAction("bookorbitsync_sync_book", {
        category = "none", event = "BookOrbitSyncBook", title = _("Sync book with BookOrbit"), reader = true,
    })
end

function BookOrbitSync:autoSync() return self.store:nilOrTrue("auto_sync") end

-- Login (shared) -------------------------------------------------------------

function BookOrbitSync:login()
    local shared = G_reader_settings:readSetting("bookorbit") or {}
    return { server_url = shared.server_url, username = shared.username, userkey = shared.userkey }
end

-- Keeps whatever else another BookOrbit plugin stores under the same key.
function BookOrbitSync:saveLogin(login)
    local shared = G_reader_settings:readSetting("bookorbit") or {}
    shared.server_url, shared.username, shared.userkey = login.server_url, login.username, login.userkey
    G_reader_settings:saveSetting("bookorbit", shared)
    G_reader_settings:flush()
end

function BookOrbitSync:client()
    local client = Client.new(self:login(), {
        id = G_reader_settings:readSetting("device_id"),
        model = Device.model,
    })
    if not client:hasLogin() or not client.device.id then return nil end
    return client
end

function BookOrbitSync:showSignIn()
    local login = self:login()
    local dialog
    dialog = MultiInputDialog:new{
        title = _("Sign in to BookOrbit"),
        fields = {
            { text = login.server_url or "https://", hint = _("Server address") },
            { text = login.username or "", hint = _("KOReader username") },
            { text = "", hint = _("KOReader password"), text_type = "password" },
        },
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Sign in"), callback = function()
                local url, username, password = unpack(dialog:getFields())
                if not Client.normalizeServerUrl(url) or username == "" or password == "" then
                    UIManager:show(InfoMessage:new{ text = _("Enter the server address (https://…), username and password.") })
                    return
                end
                UIManager:close(dialog)
                self:signIn({ server_url = url, username = username, userkey = md5(password) })
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function BookOrbitSync:signIn(login)
    NetworkMgr:runWhenOnline(function()
        local _ok, err = Client.new(login):checkLogin()
        if err then
            UIManager:show(InfoMessage:new{ text = self:errorText(err) })
            return
        end
        login.server_url = Client.normalizeServerUrl(login.server_url):gsub("/api/v1$", "")
        -- What was sent belongs to one account; another one starts fresh.
        local old = self:login()
        if old.server_url ~= login.server_url or old.username ~= login.username then
            self.store:delSetting("books")
            self.store:delSetting("pending")
            self.store:flush()
        end
        self:saveLogin(login)
        UIManager:show(InfoMessage:new{ text = T(_("Signed in to BookOrbit as %1."), login.username), timeout = 3 })
    end)
end

function BookOrbitSync:errorText(err)
    if err == 401 or err == 403 then
        return _("BookOrbit did not accept the username or password. Use the KOReader login from BookOrbit's settings.")
    end
    return T(_("Could not reach BookOrbit (%1)."), tostring(err))
end

-- KOReader's Progress sync ---------------------------------------------------

function BookOrbitSync:useForProgressSync()
    local kosync = self.ui.kosync
    local client = self:client()
    if not kosync or not client then return end
    kosync.settings.custom_server = client:progressSyncUrl()
    kosync.settings.username = client.username
    kosync.settings.userkey = client.userkey
    kosync.updated = true
    kosync:onFlushSettings()
    -- Turns on auto sync through Progress sync itself, so its own checks
    -- (Wi-Fi action) and first pull run as if done from its menu.
    if not kosync.settings.auto_sync then kosync:onKOSyncToggleAutoSync(true, true) end
    Notification:notify(_("Progress sync now uses BookOrbit."))
end

function BookOrbitSync:progressSyncUsesBookOrbit()
    local kosync, client = self.ui.kosync, self:client()
    return kosync and client and kosync.settings.custom_server == client:progressSyncUrl()
        and kosync.settings.username == client.username and kosync.settings.userkey == client.userkey
end

-- Syncing --------------------------------------------------------------------

function BookOrbitSync:openBook()
    local doc_settings = self.ui.doc_settings
    local hash = doc_settings and doc_settings:readSetting("partial_md5_checksum")
    if not hash then return nil end
    local props = self.ui.doc_props or {}
    return {
        hash = hash,
        file = self.ui.document and self.ui.document.file,
        title = props.display_title or props.title,
        authors = props.authors,
        summary = doc_settings:readSetting("summary"),
    }
end

-- Writes the statistics plugin's in-memory page times to its database, so
-- the sync sees the reading that just happened. Harmless if it runs again.
function BookOrbitSync:flushStatistics()
    local stats = self.ui.statistics
    if stats and stats.settings and stats.settings.is_enabled then
        local ok, err = pcall(stats.insertDB, stats)
        if not ok then logger.warn("BookOrbitSync: statistics flush failed:", err) end
    end
end

function BookOrbitSync:remember(text)
    self.store:saveSetting("last", { time = os.time(), text = text })
    self.store:flush()
end

-- Returns a short summary for the user, or nil, err.
function BookOrbitSync:send(client, book)
    local ok, result, err = pcall(Sync.syncBook, client, self.store, book)
    if not ok then return nil, result end
    if not result then return nil, err end
    if not result.matched then
        return _("This book isn't in your BookOrbit library. BookOrbit lists it under KOReader books to review, where you can link it.")
    end
    if result.events == 0 and not result.state then return _("Up to date.") end
    local events = T(N_("Sent %1 reading event", "Sent %1 reading events", result.events), result.events)
    return result.state and T(_("%1 and the book's status."), events) or (events .. ".")
end

function BookOrbitSync:markPending(book)
    local pending = self.store:readSetting("pending", {})
    pending[book.hash] = { hash = book.hash, file = book.file, title = book.title, authors = book.authors }
    self.store:flush()
end

-- Books that closed while offline. Their status is read from their settings
-- file now, so the newest state goes out.
function BookOrbitSync:sendPending(client)
    local pending = self.store:readSetting("pending", {})
    for hash, entry in pairs(pending) do
        local book = { hash = hash, title = entry.title, authors = entry.authors }
        if entry.file and DocSettings:hasSidecarFile(entry.file) then
            book.summary = DocSettings:open(entry.file):readSetting("summary")
        end
        local text, err = self:send(client, book)
        if not text then
            logger.warn("BookOrbitSync: pending sync failed:", err)
            return
        end
        pending[hash] = nil
        self.store:flush()
    end
end

-- The quiet path: close, sleep, network up.
function BookOrbitSync:syncQuietly(book)
    local client = self:client()
    if not client then return end
    if not NetworkMgr:isOnline() then
        if book then self:markPending(book) end
        return
    end
    self:sendPending(client)
    if book then
        local text, err = self:send(client, book)
        if text then
            self:remember(text)
        else
            logger.warn("BookOrbitSync: sync failed:", err)
            self:remember(T(_("Failed: %1"), type(err) == "number" and self:errorText(err) or tostring(err)))
            self:markPending(book)
        end
    end
end

-- From the menu or a gesture: may turn Wi-Fi on, and says what happened.
function BookOrbitSync:syncInteractively()
    local client = self:client()
    if not client then
        UIManager:show(InfoMessage:new{ text = _("Sign in to BookOrbit first: Tools → Sync for BookOrbit → Sign in.") })
        return
    end
    self:flushStatistics()
    local book = self:openBook()
    NetworkMgr:runWhenOnline(function()
        self:sendPending(client)
        local text, err = nil, "no book open"
        if book then text, err = self:send(client, book) end
        if not text then
            text = type(err) == "number" and self:errorText(err) or T(_("Could not sync with BookOrbit (%1)."), tostring(err))
        end
        self:remember(text)
        UIManager:show(InfoMessage:new{ text = text, timeout = 4 })
    end)
end

function BookOrbitSync:onBookOrbitSyncBook()
    self:syncInteractively()
    return true
end

function BookOrbitSync:onReaderReady()
    if self:autoSync() and next(self.store:readSetting("pending", {})) then
        UIManager:nextTick(function() self:syncQuietly(nil) end)
    end
end

-- Sends one tick later: the statistics plugin saves the time on the last
-- page while the book closes, after this handler may already have run.
function BookOrbitSync:onCloseDocument()
    if not self:autoSync() then return end
    local book = self:openBook()
    UIManager:nextTick(function() self:syncQuietly(book) end)
end

function BookOrbitSync:onSuspend()
    if not self:autoSync() then return end
    self:flushStatistics()
    self:syncQuietly(self:openBook())
end

function BookOrbitSync:onNetworkConnected()
    if not self:autoSync() or not next(self.store:readSetting("pending", {})) then return end
    UIManager:scheduleIn(1, self.network_task)
end

function BookOrbitSync:onCloseWidget()
    UIManager:unschedule(self.network_task)
end

-- Menu -----------------------------------------------------------------------

function BookOrbitSync:addToMainMenu(menu_items)
    menu_items.bookorbit_sync = {
        text = _("Sync for BookOrbit"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text_func = function()
                    local login = self:login()
                    if login.username and login.server_url then
                        return T(_("Signed in as %1"), login.username)
                    end
                    return _("Sign in")
                end,
                keep_menu_open = true,
                callback = function() self:showSignIn() end,
            },
            {
                text = _("Sync automatically"),
                help_text = _("Send statistics and the book's status when a book closes and when the device goes to sleep, if it's online. Books closed offline go out when Wi-Fi comes back."),
                checked_func = function() return self:autoSync() end,
                callback = function()
                    self.store:saveSetting("auto_sync", not self:autoSync())
                    self.store:flush()
                end,
            },
            {
                text = _("Sync this book now"),
                enabled_func = function() return self:client() ~= nil end,
                callback = function() self:syncInteractively() end,
            },
            {
                text = _("Use BookOrbit for Progress sync"),
                help_text = _("Sets KOReader's Progress sync (in Tools) to this BookOrbit server and login, and turns on its automatic sync."),
                enabled_func = function() return self.ui.kosync ~= nil and self:client() ~= nil end,
                checked_func = function() return self:progressSyncUsesBookOrbit() end,
                keep_menu_open = true,
                callback = function(touchmenu)
                    self:useForProgressSync()
                    if touchmenu then touchmenu:updateItems() end
                end,
            },
            {
                text_func = function()
                    local last = self.store:readSetting("last")
                    if not last then return _("Not synced yet") end
                    return T(_("Last sync %1: %2"), os.date("%Y-%m-%d %H:%M", last.time), last.text)
                end,
                enabled_func = function() return false end,
            },
        },
    }
end

return BookOrbitSync
