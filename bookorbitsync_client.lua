--[[--
HTTP client for BookOrbit's KOReader endpoints.

Uses the KOReader login (username + MD5 of the KOReader password, sent as
x-auth-user / x-auth-key), the same one KOReader's Progress sync uses.
Every plugin request also names the device, so BookOrbit can tell readers
apart.
]]

local http = require("socket.http")
local ltn12 = require("ltn12")
local rapidjson = require("rapidjson")
local socket = require("socket")
local socketutil = require("socketutil")
local util = require("util")

local VERSION = "0.1.0" -- x-release-please-version
-- Seconds; like KOReader's Progress sync.
local BLOCK_TIMEOUT, TOTAL_TIMEOUT = 5, 15

local Client = {}
Client.__index = Client

-- "https://books.example.com/" -> "https://books.example.com/api/v1"
function Client.normalizeServerUrl(input)
    local url = util.trim(input or "")
    if not url:match("^https?://[^/%s]+") or url:find("[%s%?#]") then return nil end
    url = url:gsub("/+$", ""):gsub("/api/v1/koreader$", "/api/v1")
    if not url:match("/api/v1$") then url = url .. "/api/v1" end
    return url
end

-- login: server_url, username, userkey. device: id, model.
function Client.new(login, device)
    return setmetatable({
        base = Client.normalizeServerUrl(login.server_url),
        username = login.username,
        userkey = login.userkey,
        device = device or {},
    }, Client)
end

function Client:hasLogin() return self.base ~= nil and self.username ~= nil and self.userkey ~= nil end

-- The address KOReader's Progress sync wants: BookOrbit's kosync endpoints.
function Client:progressSyncUrl() return self.base and (self.base .. "/koreader") end

-- JSON null decodes to a truthy lightuserdata; turn it into nil.
local function scrubNulls(value)
    if value == rapidjson.null then return nil end
    if type(value) == "table" then
        for k, v in pairs(value) do value[k] = scrubNulls(v) end
    end
    return value
end

-- Only follows a redirect that stays on the same server, so the login is
-- never handed to another host.
local function sameOriginRedirect(base, headers)
    local location = headers and (headers.location or headers.Location)
    if type(location) ~= "string" then return nil end
    local origin = base:match("^(https?://[^/]+)")
    if location:sub(1, 1) == "/" then return origin .. location end
    if location:sub(1, #origin + 1) == origin .. "/" then return location end
    return nil
end

-- Returns the decoded body, or nil, err (HTTP status number or a transport
-- error string). Short timeouts: this runs when a book closes or the device
-- goes to sleep, and must not hold either up for long.
function Client:json(method, path, body)
    local headers = {
        ["x-auth-user"] = self.username,
        ["x-auth-key"] = self.userkey,
        ["accept"] = "application/json",
    }
    local source
    if body ~= nil then
        local json = rapidjson.encode(body, { empty_table_as_array = true })
        source = ltn12.source.string(json)
        headers["content-type"] = "application/json"
        headers["content-length"] = tostring(#json)
    end
    local url = self.base .. path
    for _i = 1, 3 do
        local sink = {}
        socketutil:set_timeout(BLOCK_TIMEOUT, TOTAL_TIMEOUT)
        local code, resp_headers, status = socket.skip(1, http.request{
            url = url, method = method, headers = headers, source = source,
            sink = ltn12.sink.table(sink), redirect = false,
        })
        socketutil:reset_timeout()
        if type(code) ~= "number" then return nil, tostring(status or code or "network error") end
        local next_url = (code >= 300 and code < 400 and source == nil) and sameOriginRedirect(self.base, resp_headers)
        if next_url then
            url = next_url
        elseif code >= 200 and code < 300 then
            local raw = table.concat(sink)
            if raw == "" then return {} end
            local ok, decoded = pcall(rapidjson.decode, raw)
            if not ok or decoded == nil then return nil, "invalid response" end
            return scrubNulls(decoded)
        else
            return nil, code
        end
    end
    return nil, "too many redirects"
end

-- Adds the fields BookOrbit wants on every plugin request.
function Client:withDevice(payload)
    payload.deviceId = self.device.id
    payload.deviceModel = self.device.model
    payload.pluginVersion = "bookorbitsync-" .. VERSION
    payload.deviceTime = os.date("%Y-%m-%d %H:%M:%S")
    return payload
end

function Client:checkLogin()
    return self:json("GET", "/koreader/users/auth")
end

-- One book: { hash, title, authors }. Returns the match or false.
-- BookOrbit lists a book it can't match under "KOReader books to review",
-- with the title and authors sent here, so it can be linked by hand.
function Client:matchBook(book)
    local body, err = self:json("POST", "/koreader/plugin/match-check", self:withDevice{
        hashes = { book.hash },
        books = { { hash = book.hash, title = book.title, authors = book.authors, source = "current_file" } },
    })
    if not body then return nil, err end
    for _i, match in ipairs(body.matches or {}) do
        if match.hash == book.hash then return match end
    end
    return false
end

-- events: { page, startTime, durationSeconds, totalPages }, at most 500.
function Client:uploadPageStats(hash, book_file_id, events)
    return self:json("POST", "/koreader/plugin/page-stats", self:withDevice{
        books = { { hash = hash, bookFileId = book_file_id, events = events } },
    })
end

-- state: the BookStateDto fields (status, statusModified, rating, ...).
function Client:uploadBookState(state)
    return self:json("POST", "/koreader/plugin/book-states", self:withDevice{ books = { state } })
end

Client.VERSION = VERSION
return Client
