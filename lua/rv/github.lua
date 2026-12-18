local util = require("rv.util")

local M = {}

local PR_JSON_FIELDS =
  "number,title,baseRefName,headRefName,headRefOid,baseRefOid,url,headRepositoryOwner,headRepository"

---@return boolean, string|nil
local function gh_available()
  local stdout, stderr, code = util.system({ "gh", "--version" })
  if code ~= 0 then
    return false, util.trim(stderr ~= "" and stderr or stdout)
  end
  return true, nil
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

---Fetch PR metadata via `gh pr view`.
---@param owner string
---@param repo string
---@param number number|string
---@return table
function M.pr_view(owner, repo, number)
  local ok, err = gh_available()
  if not ok then
    error("rv: gh CLI not available: " .. tostring(err))
  end
  local repo_slug = owner .. "/" .. repo
  local stdout, stderr, code = util.system({
    "gh",
    "pr",
    "view",
    tostring(number),
    "--repo",
    repo_slug,
    "--json",
    PR_JSON_FIELDS,
  })
  if code ~= 0 then
    fail_gh(stderr, stdout, code, "pr view " .. repo_slug .. "#" .. tostring(number))
  end
  local data = util.json_decode(stdout)
  if not data then
    error("rv: gh pr view returned invalid JSON")
  end
  return data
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

  local data = M.pr_view(target.owner, target.repo, target.number)
  target.base = data.baseRefOid or data.baseRefName
  target.head = data.headRefOid or data.headRefName
  target.meta = vim.tbl_extend("force", target.meta or {}, {
    title = data.title,
    url = data.url,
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

---Compare two refs via GitHub compare API.
---@param owner string
---@param repo string
---@param base string
---@param head string
---@return table
function M.compare_api(owner, repo, base, head)
  local ok, err = gh_available()
  if not ok then
    error("rv: gh CLI not available: " .. tostring(err))
  end
  -- Encode base...head path segment; gh api accepts the three-dot form.
  local path = string.format("repos/%s/%s/compare/%s...%s", owner, repo, base, head)
  local stdout, stderr, code = util.system({ "gh", "api", path })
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
