local util = require("rv.util")
local paths = require("rv.paths")
local config = require("rv.config")

local M = {}

---@class rv.Session
---@field id string
---@field sock string

---@class rv.SessionState
---@field id string
---@field targets table
---@field comments table
---@field mode "unified"|"tree"
---@field updated_at number

---@type rv.Session|nil
local current = nil

---@return boolean
function M.persist_enabled()
  return config.get().session_persist == true
end

---@param addrs string[]
---@param sock string
---@return boolean
local function list_contains(addrs, sock)
  for _, addr in ipairs(addrs) do
    if addr == sock then
      return true
    end
  end
  return false
end

---Remove a stale socket file if present (not currently in serverlist).
---@param sock string
local function unlink_stale_sock(sock)
  local uv = vim.uv or vim.loop
  local stat = uv and uv.fs_stat and uv.fs_stat(sock)
  if stat then
    pcall(vim.fn.delete, sock)
  end
end

---@param session_id string|nil
---@return rv.Session
function M.ensure(session_id)
  local id = session_id or vim.env.RV_SESSION
  if not id or id == "" then
    id = util.uuid_short()
  end
  id = paths.sanitize_session_id(id)

  vim.env.RV_SESSION = id
  paths.runtime_root()
  local sock = paths.session_sock(id)

  local addrs = vim.fn.serverlist()
  if type(addrs) ~= "table" then
    addrs = {}
  end

  -- Headless nvim often already has a default server; still bind the rv sock.
  if not list_contains(addrs, sock) then
    unlink_stale_sock(sock)
    local ok, result = pcall(vim.fn.serverstart, sock)
    if ok and type(result) == "string" and result ~= "" then
      sock = result
    end
  end

  current = { id = id, sock = sock }
  return current
end

---@return rv.Session|nil
function M.current()
  return current
end

---@return rv.SessionState|nil
function M.load_state()
  if not current then
    return nil
  end
  local path = paths.session_state(current.id)
  local data = util.read_file(path)
  if not data then
    return nil
  end
  local state = util.json_decode(data)
  if type(state) ~= "table" then
    return nil
  end
  return state
end

---@param state rv.SessionState
---@return boolean, string|nil
function M.save_state(state)
  if not current then
    return false, "no active session"
  end
  if not M.persist_enabled() then
    return false, "persist disabled"
  end
  state = state or {}
  state.id = current.id
  state.targets = state.targets or {}
  state.comments = state.comments or {}
  state.mode = state.mode or "unified"
  state.updated_at = os.time()
  local path = paths.session_state(current.id)
  return util.write_file(path, util.json_encode(state))
end

return M
