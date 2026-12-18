local util = require("rv.util")
local config = require("rv.config")
local paths = require("rv.paths")

local M = {}

---@param path string
---@return boolean
function M.is_bare(path)
  return vim.fn.filereadable(util.join_path(path, "HEAD")) == 1
end

---@param host string
---@param owner string
---@param repo string
---@return string
function M.remote_url(host, owner, repo)
  return string.format("https://%s/%s/%s.git", host, owner, repo)
end

---@param host string
---@param owner string
---@param repo string
---@return table
function M.read_meta(host, owner, repo)
  local path = paths.repo_meta(host, owner, repo)
  local data = util.read_file(path)
  if not data then
    return {}
  end
  return util.json_decode(data) or {}
end

---@param host string
---@param owner string
---@param repo string
---@param meta table
function M.write_meta(host, owner, repo, meta)
  local path = paths.repo_meta(host, owner, repo)
  util.write_file(path, util.json_encode(meta) .. "\n")
end

---@param host string
---@param owner string
---@param repo string
---@param force boolean|nil
---@return boolean
function M.needs_fetch(host, owner, repo, force)
  if force then
    return true
  end
  local meta = M.read_meta(host, owner, repo)
  local last = meta.last_fetch
  if type(last) ~= "number" then
    return true
  end
  local ttl = config.get().cache.fetch_ttl_seconds
  return (os.time() - last) >= ttl
end

---@param repo_path string
---@param args string[]|nil
---@return boolean, string
function M.fetch(repo_path, args)
  local depth = config.get().cache.shallow_depth
  local cmd = { "git", "-C", repo_path, "fetch", "--depth", tostring(depth) }
  if args then
    for _, a in ipairs(args) do
      cmd[#cmd + 1] = a
    end
  else
    cmd[#cmd + 1] = "origin"
  end
  local _, stderr, code = util.system(cmd)
  if code ~= 0 then
    return false, stderr
  end
  return true, ""
end

---True if rev resolves to an object in the local repo (commit preferred).
---@param repo_path string
---@param rev string
---@return boolean
function M.has_object(repo_path, rev)
  if not rev or rev == "" then
    return false
  end
  local _, _, code = util.system({ "git", "-C", repo_path, "cat-file", "-e", rev })
  return code == 0
end

---Fetch a single object/rev into a shallow clone without unshallowing.
---@param repo_path string
---@param rev string
---@return boolean, string
function M.ensure_object(repo_path, rev)
  if not rev or rev == "" then
    return true, ""
  end
  if M.has_object(repo_path, rev) then
    return true, ""
  end
  return M.fetch(repo_path, { "origin", rev })
end

---Deepen shallow history by N commits (default: config shallow_depth). Not a full unshallow.
---@param repo_path string
---@param amount number|nil
---@return boolean, string
function M.deepen(repo_path, amount)
  local n = amount or config.get().cache.shallow_depth
  local _, stderr, code = util.system({
    "git",
    "-C",
    repo_path,
    "fetch",
    "--deepen",
    tostring(n),
    "origin",
  })
  if code ~= 0 then
    return false, stderr
  end
  return true, ""
end

---Ensure a bare clone exists and is fresh enough. Returns cache path.
---@param repo {host: string, owner: string, repo: string, force?: boolean}
---@return string, string|nil
function M.ensure(repo)
  local host, owner, name = repo.host, repo.owner, repo.repo
  local path = paths.repo_cache(host, owner, name)
  local depth = config.get().cache.shallow_depth
  local url = M.remote_url(host, owner, name)

  if not M.is_bare(path) then
    -- paths.repo_cache may have created an empty dir; clone into it
    local cmd = {
      "git",
      "clone",
      "--bare",
      "--depth",
      tostring(depth),
      url,
      path,
    }
    local _, stderr, code = util.system(cmd)
    if code ~= 0 then
      return path, stderr
    end
    M.write_meta(host, owner, name, {
      last_fetch = os.time(),
      url = url,
    })
    return path, nil
  end

  if M.needs_fetch(host, owner, name, repo.force) then
    local ok, err = M.fetch(path)
    if not ok then
      return path, err
    end
    local meta = M.read_meta(host, owner, name)
    meta.last_fetch = os.time()
    meta.url = meta.url or url
    M.write_meta(host, owner, name, meta)
  end

  return path, nil
end

return M
