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

---Return whether nvim already has a useful listen address.
---@return boolean
local function already_listening()
  local addrs = vim.fn.serverlist()
  return type(addrs) == "table" and #addrs > 0
end

---@param session_id string|nil
---@return rv.Session
function M.ensure(session_id)
  local id = session_id or vim.env.RV_SESSION
  if not id or id == "" then
    id = util.uuid_short()
  end

  vim.env.RV_SESSION = id
  paths.runtime_root()
  local sock = paths.session_sock(id)

  if not already_listening() then
    pcall(vim.fn.serverstart, sock)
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
