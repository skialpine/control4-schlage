-- Schlage protocol boundary over the template's shared asynchronous URL library.
-- Raw requests/responses are never handed to the logger or to a companion.
require("drivers-common-public.global.url")
-- Shared URL parsing uses this strict codec, retaining [] versus {}.
JSON = require("JSON"):new({ strictTypes = true })
local log = require("lib.logging")
local retry_after = require("schlage.retry_after")
local Transport = {}
Transport.__index = Transport

function Transport.quiet()
  DEBUGPRINT, DEBUG_URL, DEBUG_RFN, DEBUG_WEBSOCKET, DEBUG_TIMER = false, false, false, false, false
end

function Transport.new(config)
  Transport.quiet()
  return setmetatable({ config = config }, Transport)
end

local permanent = {
  NotAuthorizedException = true,
  InvalidPasswordException = true,
  PasswordResetRequiredException = true,
  UserNotFoundException = true,
  UserNotConfirmedException = true,
}

-- Management bodies can contain PINs. Use a cancellable transfer directly
-- because urlDo retains raw responses in a shared, URL-keyed ETag cache.
local function private_request(method, url, encoded, headers, callback, settings)
  local chunks, bytes = {}, 0
  local max_bytes = 1024 * 1024
  local transfer = C4:url()
  transfer:SetOptions(settings)
  transfer:OnHeaders(function()
    chunks, bytes = {}, 0
    return false
  end)
  transfer:OnBodyChunk(function(_, _, chunk)
    bytes = bytes + #chunk
    if bytes > max_bytes then
      return true
    end
    chunks[#chunks + 1] = chunk
    return false
  end)
  transfer:OnDone(function(_, responses, error_code)
    local response = responses and responses[#responses] or {}
    local oversized = bytes > max_bytes
    local body = not oversized and (tonumber(error_code) or 0) == 0 and table.concat(chunks) or nil
    chunks = {}
    callback((tonumber(error_code) or 0) ~= 0, response.code, response.headers or {}, body, oversized)
  end)
  if method == "POST" then
    transfer:Post(url, encoded, headers)
  elseif method == "PUT" then
    transfer:Put(url, encoded, headers)
  elseif method == "DELETE" then
    transfer:Delete(url, headers)
  else
    transfer:Get(url, headers)
  end
  return transfer
end

function Transport:request(method, url, body, headers, callback, management)
  Transport.quiet()
  -- Director keeps the transfer's callbacks while the transfer can be reached, and they lead to the caller's handle
  -- below. So the transfer is let go once the request is over: otherwise none of it is ever freed.
  local finished, transfer = false, nil
  local function done(data, err)
    if finished then
      return
    end
    finished, transfer = true, nil
    local ok = pcall(callback, data, err)
    if not ok then
      log:error("Schlage response handling failed")
    end
  end
  local ok = pcall(function()
    -- Encode here: shared urlDo otherwise overwrites Cognito's content type.
    local encoded = body and JSON:encode(body) or nil
    local function response(network_error, code, response_headers, data, oversized)
      Transport.quiet()
      if finished then
        return
      end
      code = tonumber(code) or 0
      if oversized then
        return done(nil, { category = "malformed_response", code = code })
      end
      local parsed = data
      if type(data) == "string" then
        -- Preserve null array positions so validation rejects a malformed list.
        local decoded, value = pcall(JSON.decode, JSON, data, nil, management and { null = false } or nil)
        parsed = decoded and value or nil
      end
      local kind = type(parsed) == "table" and parsed.__type
      kind = type(kind) == "string" and kind:match("([^#]+)$") or nil
      if network_error or code == 0 then
        done(nil, { category = "transport_error", code = code })
      elseif code < 200 or code >= 300 then
        local category = "http_error"
        if permanent[kind] then
          category = "sign_in_required"
        elseif code == 401 then
          category = "unauthorized"
        elseif code == 429 or kind == "TooManyRequestsException" then
          category = "rate_limited"
        elseif code >= 500 then
          category = "transient_error"
        end
        local retry
        for name, value in pairs(response_headers or {}) do
          if type(name) == "string" and name:lower() == "retry-after" then
            retry = retry_after(value, os.time())
          end
        end
        done(nil, { category = category, code = code, retry_after = retry })
      elseif method ~= "GET" and (data == nil or data == "") then
        done({})
      elseif type(parsed) ~= "table" then
        done(nil, { category = "malformed_response", code = code })
      else
        done(parsed)
      end
    end
    local settings =
      { timeout = self.config.timeout, connect_timeout = 5, ssl_verify_host = true, cookies_enable = false }
    if management then
      headers["Cache-Control"] = "no-cache, no-store"
      settings.fail_on_error = false
      transfer = private_request(method, url, encoded, headers, response, settings)
    else
      transfer = urlDo(method, url, encoded, headers, function(network_error, code, response_headers, data)
        response(network_error, code, response_headers, data)
      end, nil, settings)
    end
    if finished then
      transfer = nil
    end
  end)
  if not ok then
    done(nil, { category = "transport_error" })
  end
  return {
    cancel = function()
      finished = true
      if transfer and type(transfer.Cancel) == "function" then
        pcall(transfer.Cancel, transfer)
      end
      transfer = nil
    end,
  }
end

function Transport:cognito(action, body, callback)
  return self:request("POST", self.config.cognito_url, body, {
    ["Content-Type"] = "application/x-amz-json-1.1",
    ["X-Amz-Target"] = "AWSCognitoIdentityProviderService." .. action,
  }, callback)
end

function Transport:devices(token, callback)
  return self:request("GET", self.config.api_url .. "/devices?archetype=lock", nil, {
    Authorization = "Bearer " .. token,
    ["X-Api-Key"] = self.config.api_key,
  }, callback)
end

local function segment(id)
  assert(type(id) == "string" and id ~= "", "Device ID required")
  return (id:gsub("[^%w%-%._~]", function(c)
    return string.format("%%%02X", c:byte())
  end))
end

function Transport:device(token, id, callback)
  return self:request("GET", self.config.api_url .. "/devices/" .. segment(id), nil, {
    Authorization = "Bearer " .. token,
    ["X-Api-Key"] = self.config.api_key,
  }, callback)
end

local management_paths = {
  history = "/logs?limit=50&sort=desc",
  users = "/storage/accesscode",
}

function Transport:management(token, id, kind, callback)
  local suffix = assert(management_paths[kind], "Unsupported lock management read")
  return self:request("GET", self.config.api_url .. "/devices/" .. segment(id) .. suffix, nil, {
    Authorization = "Bearer " .. token,
    ["X-Api-Key"] = self.config.api_key,
  }, callback, true)
end

function Transport:keypad(token, id, operation, data, callback)
  if operation == "users" then
    return self:management(token, id, "users", callback)
  end
  local device_path = "/devices/" .. segment(id)
  local notification_path = "/notifications?deviceId=" .. segment(id)
  local method, path = "GET", nil
  if operation == "identity" then
    path = "/users/@me"
  elseif operation == "notifications" then
    path = notification_path
  elseif operation == "rename_notification" then
    method, path = "PUT", notification_path
  elseif operation == "delete_notification" then
    method, path, data = "DELETE", "/notifications/" .. segment(data.notificationId), nil
  else
    assert(operation == "addaccesscode" or operation == "updateaccesscode" or operation == "deleteaccesscode")
    method, path, data = "POST", device_path .. "/commands", { name = operation, data = data }
  end
  return self:request(method, self.config.api_url .. path, data, {
    Authorization = "Bearer " .. token,
    ["X-Api-Key"] = self.config.api_key,
    ["Content-Type"] = "application/json",
  }, callback, true)
end

function Transport:write(token, id, locked, callback)
  assert(type(locked) == "boolean", "Explicit lock intent required")
  return self:request(
    "PUT",
    self.config.api_url .. "/devices/" .. segment(id),
    { attributes = { lockState = locked and 1 or 0 } },
    {
      Authorization = "Bearer " .. token,
      ["X-Api-Key"] = self.config.api_key,
      ["Content-Type"] = "application/json",
    },
    callback
  )
end

return Transport
