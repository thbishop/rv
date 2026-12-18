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

---Shared template bare path. Creates parent dirs only (not the .git path itself).
---@param host string
---@param owner string
---@param repo string
---@return string
function M.template_repo(host, owner, repo)
  local parent = util.join_path(M.cache_root(), "templates", host, owner)
  util.ensure_dir(parent)
  return util.join_path(parent, repo .. ".git")
end

---Advisory lock file for a template (fetch + COW snapshot).
---@param host string
---@param owner string
---@param repo string
---@return string
function M.template_lock(host, owner, repo)
  local parent = util.join_path(M.cache_root(), "locks", host, owner)
  util.ensure_dir(parent)
  return util.join_path(parent, repo .. ".lock")
end

---Per-session private bare path. Creates parent dirs only (not the .git path itself).
---@param session_id string
---@param host string
---@param owner string
---@param repo string
---@return string
function M.session_repo(session_id, host, owner, repo)
  local parent = util.join_path(M.cache_root(), "sessions", session_id, "repos", host, owner)
  util.ensure_dir(parent)
  return util.join_path(parent, repo .. ".git")
end

---Deprecated alias for template_repo (shared template bare).
---@param host string
---@param owner string
---@param repo string
---@return string
function M.repo_cache(host, owner, repo)
  return M.template_repo(host, owner, repo)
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

---Filesystem-safe session id: keep [A-Za-z0-9._-], replace the rest with `_`.
---@param id string
---@return string
function M.sanitize_session_id(id)
  return (tostring(id):gsub("[^A-Za-z0-9._-]", "_"))
end

-- macOS sockaddr_un.sun_path is ~104 bytes (incl. NUL); keep paths shorter.
local SUN_PATH_MAX = 104

---@param id string
---@return string
function M.session_state(id)
  id = M.sanitize_session_id(id)
  local dir = util.join_path(M.state_root(), "sessions")
  util.ensure_dir(dir)
  return util.join_path(dir, id .. ".json")
end

---@param id string
---@return string
function M.session_sock(id)
  id = M.sanitize_session_id(id)
  local sock = util.join_path(M.runtime_root(), id .. ".sock")
  if #sock < SUN_PATH_MAX then
    return sock
  end
  local hash = vim.fn.sha256(id):sub(1, 16)
  return "/tmp/rv-" .. hash .. ".sock"
end

return M
