--[[
Runs the sync plugin's client and sync logic against a real BookOrbit server,
with KOReader's own LuaJIT, LuaSocket, SQLite and rapidjson, and checks that
KOReader's own Progress sync client works with the address the plugin sets.
Started by test/run.sh.

Env: BO_URL, BO_KO_USER, BO_KO_PASS (KOReader login), BOOKS (test books).
]]
require("setupkoenv")
G_reader_settings = require("luasettings"):open(os.tmpname())
package.path = "/plugin/?.lua;/opt/lib/koreader/plugins/kosync.koplugin/?.lua;" .. package.path

local LuaSettings = require("luasettings")
local SQ3 = require("lua-ljsqlite3/init")
local md5 = require("ffi/sha2").md5
local util = require("util")
local Client = require("bookorbitsync_client")
local Sync = require("bookorbitsync_sync")

local failures = 0
local function check(name, ok, detail)
    if not ok then failures = failures + 1 end
    print((ok and "PASS  " or "FAIL  ") .. name .. ((not ok and detail ~= nil) and ("  -> " .. tostring(detail)) or ""))
    return ok
end

local function env(name) return assert(os.getenv(name), name .. " is not set") end

local login = { server_url = env("BO_URL"), username = env("BO_KO_USER"), userkey = md5(env("BO_KO_PASS")) }
local device = { id = "TESTDEVICE0001", model = "Emulator" }
local client = Client.new(login, device)

check("server address gets /api/v1", Client.normalizeServerUrl("https://x.example/") == "https://x.example/api/v1")
check("koreader address is folded", Client.normalizeServerUrl("https://x.example/api/v1/koreader") == "https://x.example/api/v1")
check("Progress sync address", Client.new{ server_url = "https://x.example" }:progressSyncUrl() == "https://x.example/api/v1/koreader")
check("KOReader login accepted", client:checkLogin() ~= nil)
local _, err = Client.new({ server_url = login.server_url, username = login.username, userkey = md5("nope") }, device):checkLogin()
check("wrong KOReader password answers 401", err == 401, err)

-- A library book and a book BookOrbit doesn't have.
local book_file = env("BOOKS") .. "/Mara Lind/The Quiet Lighthouse/The Quiet Lighthouse.epub"
local hash = util.partialMD5(book_file)
check("test book found", hash ~= nil, book_file)
local stranger = string.rep("ab", 16)

local match = client:matchBook{ hash = hash, title = "The Quiet Lighthouse", authors = "Mara Lind" }
check("library book matches", match and match.bookFileId ~= nil, match)
check("unknown book does not match", client:matchBook{ hash = stranger, title = "Not here" } == false)

-- A statistics database shaped like KOReader's (the parts the plugin reads).
local db = os.tmpname()
os.remove(db)
local conn = SQ3.open(db)
conn:exec([[
    CREATE TABLE book (id integer PRIMARY KEY autoincrement, title text, authors text, notes integer,
        last_open integer, highlights integer, pages integer, series text, language text, md5 text,
        total_read_time integer, total_read_pages integer);
    CREATE TABLE page_stat_data (id_book integer, page integer NOT NULL DEFAULT 0,
        start_time integer NOT NULL DEFAULT 0, duration integer NOT NULL DEFAULT 0,
        total_pages integer NOT NULL DEFAULT 0, UNIQUE (id_book, page, start_time));
]])
conn:exec(string.format("INSERT INTO book (title, authors, md5) VALUES ('The Quiet Lighthouse', 'Mara Lind', '%s');", hash))
local function addEvents(from, count, start)
    local stmt = conn:prepare("INSERT INTO page_stat_data VALUES (1, ?, ?, ?, 40);")
    for i = 0, count - 1 do
        stmt:reset():bind(from + i, start + i * 60, 45):step()
    end
    stmt:close()
end
local start = os.time() - 7 * 86400
addEvents(1, 620, start) -- more than one request's worth
-- A placeholder row KOReader never counts.
conn:exec(string.format("INSERT INTO page_stat_data VALUES (1, 999, %d, 0, 40);", start + 99999))

check("events are read in order", #Sync.readEvents(db, hash, 0, 500) == 500)
check("events after a watermark", #Sync.readEvents(db, hash, start + 619 * 60 - 1, 500) == 1)
check("missing database reads as empty", #Sync.readEvents("/nonexistent.sqlite3", hash, 0, 500) == 0)

-- State payloads.
local cur = Sync.currentState{ status = "complete", modified = "2026-11-20", rating = 4, note = "Lovely." }
local p = Sync.statePayload(hash, cur, nil)
check("first state send has everything", p and p.status == "complete" and p.rating == 4 and p.reviewNote == "Lovely."
      and p.statusModified == "2026-11-20")
check("unchanged state sends nothing", Sync.statePayload(hash, cur, { status = "complete", rating = 4, review = "Lovely." }) == nil)
local cleared = Sync.statePayload(hash, Sync.currentState{ status = "complete" }, { status = "complete", rating = 4 })
check("a removed rating is cleared", cleared and cleared.ratingCleared == true and cleared.rating == nil)
check("a new book with no state sends nothing", Sync.statePayload(hash, Sync.currentState(nil), nil) == nil)
check("unknown status is ignored", Sync.currentState{ status = "new" }.status == nil)

-- A whole sync.
local store = LuaSettings:open(os.tmpname())
local summary = { status = "reading", modified = os.date("%Y-%m-%d"), rating = 4 }
local result, serr = Sync.syncBook(client, store, { hash = hash, title = "The Quiet Lighthouse", summary = summary }, db)
check("first sync sends every event", result and result.events == 620, result and result.events or serr)
check("first sync sends the state", result and result.state == true)
check("watermark is saved", store:readSetting("books")[hash].watermark == start + 619 * 60)

result = Sync.syncBook(client, store, { hash = hash, summary = summary }, db)
check("second sync has nothing new", result and result.events == 0 and result.state == false)

addEvents(700, 3, start + 50000)
result = Sync.syncBook(client, store, { hash = hash, summary = summary }, db)
check("new reading is sent", result and result.events == 3, result and result.events)

-- A lost watermark only re-sends; BookOrbit drops what it has.
store:readSetting("books")[hash].watermark = nil
result = Sync.syncBook(client, store, { hash = hash, summary = summary }, db)
check("re-sent events are not counted twice", result and result.events == 0, result and result.events)

result = Sync.syncBook(client, store, { hash = stranger, summary = summary }, db)
check("a book not in the library is reported", result and result.matched == false)

-- What BookOrbit now has for the book.
local detail = client:json("GET", "/koreader/plugin/catalog/books/" .. tostring(match.bookId))
local flat = detail and require("rapidjson").encode(detail) or ""
check("BookOrbit shows the book as reading", flat:find('"reading"', 1, true) ~= nil, flat:sub(1, 300))
check("BookOrbit shows the rating", flat:find('"rating":4', 1, true) ~= nil)

-- KOReader's own Progress sync client, pointed where the plugin points it.
local KOSyncClient = require("KOSyncClient")
local kosync = KOSyncClient:new{ custom_url = client:progressSyncUrl(),
                                 service_spec = "/opt/lib/koreader/plugins/kosync.koplugin/api.json" }
local ok, body = kosync:authorize(login.username, login.userkey)
check("Progress sync logs in to BookOrbit", ok, body and body.message)
local pushed
kosync:update_progress(login.username, login.userkey, hash, nil, "/body/DocFragment[3]/body/p[2]/text().0",
    0.42, "Emulator", device.id, function(ok2) pushed = ok2 end)
check("Progress sync pushes to BookOrbit", pushed == true)
local pulled
kosync:get_progress(login.username, login.userkey, hash, function(ok3, res) pulled = ok3 and res end)
check("Progress sync pulls from BookOrbit", pulled and math.abs((pulled.percentage or 0) - 0.42) < 0.001,
      pulled and pulled.percentage)

conn:close()
print(failures == 0 and "ALL PASSED" or (failures .. " FAILED"))
os.exit(failures == 0 and 0 or 1)
