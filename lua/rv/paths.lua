local util = require("rv.util")

local M = {}

---@return string
function M.cache_root()
  local root = util.join_path(util.xdg_dir("cache"), "rv")
  util.ensure_dir(root)
  return root
end

---@return string
function M.state_root()
  local root = util.join_path(util.xdg_dir("state"), "rv")
  util.ensure_dir(root)
  return root
end

---@return string
function M.runtime_root()
  local root = util.join_path(util.xdg_dir("runtime"), "rv")
  util.ensure_dir(root)
  return root
end

---@param host string
---@param owner string
---@param repo string
---@return string
function M.repo_cache(host, owner, repo)
  local dir = util.join_path(M.cache_root(), "repos", host, owner, repo)
  util.ensure_dir(dir)
  return dir
end

---@param host string
---@param owner string
---@param repo string
---@return string
function M.repo_meta(host, owner, repo)
  local dir = util.join_path(M.cache_root(), "meta", host, owner)
  util.ensure_dir(dir)
  return util.join_path(dir, repo .. ".json")
end

---@param id string
---@return string
function M.session_state(id)
  local dir = util.join_path(M.state_root(), "sessions")
  util.ensure_dir(dir)
  return util.join_path(dir, id .. ".json")
end

---@param id string
---@return string
function M.session_sock(id)
  return util.join_path(M.runtime_root(), id .. ".sock")
end

return M
