local util = require("rv.util")

local M = {}

local PR_JSON_FIELDS =
  "number,title,baseRefName,headRefName,headRefOid,baseRefOid,url,headRepositoryOwner,headRepository"

-- Cache gh availability for the process; after a failure, allow one retry.
local gh_ok ---@type boolean|nil
local gh_err ---@type string|nil
local gh_retry_pending = false

---@return boolean, string|nil
local function gh_available()
  if gh_ok == true then
    return true, nil
  end
  if gh_ok == false and not gh_retry_pending then
    return false, gh_err
  end
  local was_retry = gh_retry_pending
  gh_retry_pending = false
  local stdout, stderr, code = util.system({ "gh", "--version" })
  if code ~= 0 then
    gh_ok = false
    gh_err = util.trim(stderr ~= "" and stderr or stdout)
    -- Allow one retry on the next call after the first failure.
    if not was_retry then
      gh_retry_pending = true
    end
    return false, gh_err
  end
  gh_ok = true
  gh_err = nil
  return true, nil
end

---@param host string|nil
---@return string
local function resolve_host(host)
  if host and host ~= "" then
    return host
  end
  return util.gh_host()
end

---`--repo` value: `HOST/OWNER/REPO` (Enterprise + github.com).
---@param host string|nil
---@param owner string
---@param repo string
---@return string
local function repo_selector(host, owner, repo)
  return string.format("%s/%s/%s", resolve_host(host), owner, repo)
end

---@param stderr string
---@param stdout string
---@param code number
---@param what string
local function fail_gh(stderr, stdout, code, what)
  local detail = util.trim(stderr)
  if detail == "" then
    detail = util.trim(stdout)
  end
  if detail == "" then
    detail = "exit " .. tostring(code)
  end
  error(string.format("rv: gh %s failed: %s", what, detail))
end

---@param data table
---@param target rv.Target
---@param host string
local function apply_pr_view(data, target, host)
  target.base = data.baseRefOid or data.baseRefName
  target.head = data.headRefOid or data.headRefName
  target.meta = vim.tbl_extend("force", target.meta or {}, {
    title = data.title,
    url = data.url,
    host = host,
    baseRefName = data.baseRefName,
    headRefName = data.headRefName,
    baseRefOid = data.baseRefOid,
    headRefOid = data.headRefOid,
    headRepositoryOwner = data.headRepositoryOwner,
    headRepository = data.headRepository,
    number = data.number,
  })
  if data.title and data.title ~= "" then
    target.label = string.format("%s/%s#%d: %s", target.owner, target.repo, target.number, data.title)
  end
  return target
end

---Fetch PR metadata via `gh pr view`.
---Uses `--repo HOST/OWNER/REPO` so `GH_HOST` / Enterprise hosts work (no `--hostname`;
---`pr view` rejects that flag).
---@param owner string
---@param repo string
---@param number number|string
---@param host string|nil
---@return table
function M.pr_view(owner, repo, number, host)
  local ok, err = gh_available()
  if not ok then
    error("rv: gh CLI not available: " .. tostring(err))
  end
  local selector = repo_selector(host, owner, repo)
  local stdout, stderr, code = util.system({
    "gh",
    "pr",
    "view",
    tostring(number),
    "--repo",
    selector,
    "--json",
    PR_JSON_FIELDS,
  })
  if code ~= 0 then
    fail_gh(stderr, stdout, code, "pr view " .. selector .. "#" .. tostring(number))
  end
  local data = util.json_decode(stdout)
  if not data then
    error("rv: gh pr view returned invalid JSON")
  end
  return data
end

---Async `gh pr view`. Callback: `cb(ok, data_or_err)`.
---@param owner string
---@param repo string
---@param number number|string
---@param host string|nil
---@param cb fun(ok: boolean, data_or_err: table|string)
function M.pr_view_async(owner, repo, number, host, cb)
  local selector = repo_selector(host, owner, repo)
  local what = "pr view " .. selector .. "#" .. tostring(number)
  util.system_async({
    "gh",
    "pr",
    "view",
    tostring(number),
    "--repo",
    selector,
    "--json",
    PR_JSON_FIELDS,
  }, {
    on_exit = function(stdout, stderr, code)
      if code ~= 0 then
        local detail = util.trim(stderr)
        if detail == "" then
          detail = util.trim(stdout)
        end
        if detail == "" then
          detail = "exit " .. tostring(code)
        end
        cb(false, string.format("rv: gh %s failed: %s", what, detail))
        return
      end
      local data = util.json_decode(stdout)
      if not data then
        cb(false, "rv: gh pr view returned invalid JSON")
        return
      end
      cb(true, data)
    end,
  })
end

---Fill base/head/meta on a PR target from GitHub.
---@param target rv.Target
---@return rv.Target
function M.resolve_pr_target(target)
  if type(target) ~= "table" or target.kind ~= "pr" then
    error("rv: resolve_pr_target expects a PR target")
  end
  if not target.owner or not target.repo or not target.number then
    error("rv: PR target missing owner/repo/number")
  end

  local host = resolve_host(target.host)
  target.host = host

  local data = M.pr_view(target.owner, target.repo, target.number, host)
  return apply_pr_view(data, target, host)
end

---Async resolve PR target. Callback: `cb(ok, target_or_err)`.
---@param target rv.Target
---@param cb fun(ok: boolean, target_or_err: rv.Target|string)
function M.resolve_pr_target_async(target, cb)
  if type(target) ~= "table" or target.kind ~= "pr" then
    vim.schedule(function()
      cb(false, "rv: resolve_pr_target expects a PR target")
    end)
    return
  end
  if not target.owner or not target.repo or not target.number then
    vim.schedule(function()
      cb(false, "rv: PR target missing owner/repo/number")
    end)
    return
  end

  local host = resolve_host(target.host)
  target.host = host

  M.pr_view_async(target.owner, target.repo, target.number, host, function(ok, data_or_err)
    if not ok then
      cb(false, data_or_err)
      return
    end
    cb(true, apply_pr_view(data_or_err, target, host))
  end)
end

---Compare two refs via GitHub compare API.
---`gh api` accepts `--hostname` (unlike `pr view`).
---@param owner string
---@param repo string
---@param base string
---@param head string
---@param host string|nil
---@return table
function M.compare_api(owner, repo, base, head, host)
  local ok, err = gh_available()
  if not ok then
    error("rv: gh CLI not available: " .. tostring(err))
  end
  local h = resolve_host(host)
  local path = string.format("repos/%s/%s/compare/%s...%s", owner, repo, base, head)
  local stdout, stderr, code = util.system({
    "gh",
    "api",
    "--hostname",
    h,
    path,
  })
  if code ~= 0 then
    fail_gh(stderr, stdout, code, "api " .. path)
  end
  local data = util.json_decode(stdout)
  if not data then
    error("rv: gh api compare returned invalid JSON")
  end
  return data
end

return M
