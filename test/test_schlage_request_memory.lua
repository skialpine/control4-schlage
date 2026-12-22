-- Director keeps a transfer's callbacks for as long as Lua can reach the transfer. A finished or cancelled request
-- whose callbacks still lead back to its transfer is never freed: measured at about 10 KB for each poll.
require("c4_shim")
local T = require("testlib")
local kept, live = {}, {}

-- The transfer is a userdata whose callbacks sit outside it, in `kept`, until it is collected, as in Director.
function C4:url()
  local transfer = newproxy(true)
  local meta, callbacks = getmetatable(transfer), {}
  local key = tostring(callbacks)
  kept[key] = callbacks
  live[#live + 1] = callbacks
  local methods = { SetOptions = function() end }
  for _, name in ipairs({ "OnHeaders", "OnBodyChunk", "OnDone" }) do
    methods[name] = function(_, callback)
      callbacks[name] = callback
    end
  end
  for _, name in ipairs({ "Get", "Post", "Put", "Delete", "Cancel" }) do
    methods[name] = function() end
  end
  meta.__index = methods
  meta.__gc = function()
    kept[key] = nil
  end
  return transfer
end

local Transport = require("schlage.transport")
local Client = require("schlage.client")
local account = { generation = 0 }
function account:ensure(callback)
  callback({ access_token = "test-token" })
end
local client = Client.new(account, Transport.new(require("schlage.config")))

local function count_kept()
  live = {}
  -- Twice: the first runs the transfers' finalizers, the second frees what they held.
  collectgarbage("collect")
  collectgarbage("collect")
  local n = 0
  for _ in pairs(kept) do
    n = n + 1
  end
  return n
end

--- Answers the newest request with `body`.
local function answer(body)
  local callbacks = live[#live]
  local headers = { ["Content-Type"] = "application/json" }
  if callbacks.OnBodyChunk then
    callbacks.OnBodyChunk(nil, nil, body)
  end
  callbacks.OnDone(nil, { { code = 200, headers = headers, body = body } }, 0)
end

local answered = 0
local function count()
  answered = answered + 1
end

T.section("Nothing of a request stays in memory once it is over")
client:discover(count)
T.eq("a request under way is kept", count_kept(), 1)
kept = {}

for _ = 1, 20 do
  client:discover(count)
  answer("[]")
end
T.eq("every poll was answered", answered, 20)
T.eq("finished polls", count_kept(), 0)

for _ = 1, 20 do
  client:read_management("lock", "users", count)
  answer("[]")
end
T.eq("every management read was answered", answered, 40)
T.eq("finished management reads", count_kept(), 0)

local handles = {}
for _ = 1, 20 do
  handles[#handles + 1] = client:read_management("lock", "users", count)
  handles[#handles].cancel()
end
T.eq("cancelled reads, their handles still held", count_kept(), 0)

-- Answered inside Get, before the caller has the transfer.
local new_url = C4.url
function C4:url()
  local transfer = new_url(self)
  getmetatable(transfer).__index.Get = function()
    answer("[]")
  end
  return transfer
end
answered = 0
for _ = 1, 20 do
  client:discover(count)
end
T.eq("every poll was answered while being sent", answered, 20)
T.eq("polls answered while being sent", count_kept(), 0)
T.finish()
