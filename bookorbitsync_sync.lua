--[[--
Sends one book's reading statistics and status to BookOrbit.

Statistics come from KOReader's own statistics.sqlite3 (read only; the
statistics plugin owns it). BookOrbit ignores page events it already has, so
a lost or reset watermark only costs a re-send, never a duplicate. Status,
rating and review come from the book's settings file ("summary") and are
sent only when they changed since the last send.

State lives in a small settings file:
  books[hash]   = { watermark = <start_time of the newest event sent>,
                    sent = { status, rating, review } }
  pending[hash] = { hash, file, title, authors }  -- waiting for the network
]]

local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")
local lfs = require("libs/libkoreader-lfs")

local Sync = {}

-- BookOrbit takes at most 500 events per request. Ten rounds a sync keeps a
-- first sync of a long-read book bounded; the rest follows next time.
local CHUNK = 500
local MAX_ROUNDS = 10
local STATUSES = { reading = true, complete = true, abandoned = true }

local EVENTS_SQL = [[
    SELECT page, start_time, duration, total_pages
    FROM page_stat_data JOIN book ON book.id = page_stat_data.id_book
    WHERE book.md5 = ? AND start_time > ? AND duration > 0 AND total_pages > 0
    ORDER BY start_time LIMIT ?;
]]

function Sync.statisticsDb()
    return DataStorage:getSettingsDir() .. "/statistics.sqlite3"
end

-- Page events of the book with this partial MD5, newer than `after`.
function Sync.readEvents(db_path, hash, after, limit)
    if lfs.attributes(db_path, "mode") ~= "file" then return {} end
    local ok, conn = pcall(SQ3.open, db_path, "ro")
    if not ok or not conn then return {} end
    local events = {}
    local stmt_ok, err = pcall(function()
        conn:set_busy_timeout(1000)
        local stmt = conn:prepare(EVENTS_SQL)
        stmt:bind(hash, after, limit)
        for row in stmt:rows() do
            table.insert(events, {
                page = tonumber(row[1]),
                startTime = tonumber(row[2]),
                durationSeconds = tonumber(row[3]),
                totalPages = tonumber(row[4]),
            })
        end
        stmt:close()
    end)
    conn:close()
    if not stmt_ok then error(err) end
    return events
end

local function dateOnly(value)
    return type(value) == "string" and value:match("^%d%d%d%d%-%d%d%-%d%d$") and value or nil
end

-- What the book's summary says, in BookOrbit's terms.
function Sync.currentState(summary)
    summary = type(summary) == "table" and summary or {}
    local rating = tonumber(summary.rating)
    rating = rating and rating >= 1 and rating <= 5 and math.floor(rating) or nil
    local review = type(summary.note) == "string" and summary.note ~= "" and summary.note:sub(1, 10000) or nil
    return {
        status = STATUSES[summary.status] and summary.status or nil,
        rating = rating,
        review = review,
        modified = dateOnly(summary.modified),
    }
end

-- The book-states payload for what changed since `sent`, or nil.
-- BookOrbit keeps its own value when it changed on a later day.
function Sync.statePayload(hash, current, sent)
    sent = sent or {}
    local payload, changed = { hash = hash }, false
    if current.status and current.status ~= sent.status then
        payload.status, changed = current.status, true
    end
    if current.rating ~= sent.rating then
        if current.rating then payload.rating = current.rating else payload.ratingCleared = true end
        changed = true
    end
    if current.review ~= sent.review then
        if current.review then payload.reviewNote = current.review else payload.reviewCleared = true end
        payload.reviewModified = current.modified
        changed = true
    end
    if not changed then return nil end
    payload.statusModified = current.modified
    return payload
end

--[[--
Syncs one book. book: { hash, title, authors, summary }.
Returns { matched, events, state } or nil, err. Saves progress in `store`
(a LuaSettings) after each acknowledged request, so an interrupted sync
picks up where it stopped.
]]
function Sync.syncBook(client, store, book, db_path)
    local match, err = client:matchBook(book)
    if match == nil then return nil, err end
    if not match then return { matched = false, events = 0 } end

    local books = store:readSetting("books", {})
    local record = books[book.hash] or {}
    books[book.hash] = record
    local result = { matched = true, events = 0, state = false }

    for _round = 1, MAX_ROUNDS do
        local events = Sync.readEvents(db_path or Sync.statisticsDb(), book.hash, record.watermark or 0, CHUNK)
        if #events == 0 then break end
        local body, perr = client:uploadPageStats(book.hash, match.bookFileId, events)
        if not body then return nil, perr end
        local newest = events[#events].startTime
        local ack = body.results and body.results[1]
        record.watermark = math.max(record.watermark or 0, ack and tonumber(ack.watermark) or newest)
        store:flush()
        result.events = result.events + (ack and tonumber(ack.accepted) or 0)
        if #events < CHUNK then break end
    end

    local current = Sync.currentState(book.summary)
    local payload = Sync.statePayload(book.hash, current, record.sent)
    if payload then
        local body, serr = client:uploadBookState(payload)
        if not body then return nil, serr end
        record.sent = { status = current.status or (record.sent and record.sent.status),
                        rating = current.rating, review = current.review }
        store:flush()
        result.state = true
    end
    return result
end

return Sync
