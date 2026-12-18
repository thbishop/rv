local util = require("rv.util")

local M = {}

local DEFAULT_HOST = "github.com"

---@class rv.Target
---@field id string
---@field kind "pr"|"compare"|"local_branch"|"commit"|"range"
---@field raw string
---@field label string
---@field host string|nil
---@field owner string|nil
---@field repo string|nil
---@field number number|nil
---@field base string|nil
---@field head string|nil
---@field local_path string|nil
---@field meta table|nil

---@class rv.TargetSpec
---@field kind string|nil
---@field raw string|nil
---@field label string|nil
---@field host string|nil
---@field owner string|nil
---@field repo string|nil
---@field number number|nil
---@field base string|nil
---@field head string|nil
---@field local_path string|nil
---@field meta table|nil

---Return git toplevel for path (or cwd). Errors if not a git work tree.
---@param path string|nil
---@return string
function M.git_root(path)
  local opts = path and { cwd = path } or nil
  local stdout, stderr, code = util.system({ "git", "rev-parse", "--show-toplevel" }, opts)
  if code ~= 0 then
    error(string.format("rv: not a git repository%s: %s", path and (" (" .. path .. ")") or "", util.trim(stderr)))
  end
  return util.trim(stdout)
end

---@param t rv.Target
---@return rv.Target
local function with_id_and_label(t)
  if t.kind == "pr" then
    local host = t.host or DEFAULT_HOST
    t.host = host
    t.id = string.format("pr:%s/%s/%s#%d", host, t.owner, t.repo, t.number)
    t.label = t.label or string.format("%s/%s#%d", t.owner, t.repo, t.number)
  elseif t.kind == "compare" then
    local host = t.host or DEFAULT_HOST
    t.host = host
    t.id = string.format("compare:%s/%s/%s:%s...%s", host, t.owner, t.repo, t.base, t.head)
    t.label = t.label or string.format("%s/%s:%s...%s", t.owner, t.repo, t.base, t.head)
  elseif t.kind == "local_branch" then
    t.id = string.format("local:%s...%s", t.base, t.head)
    t.label = t.label or string.format("%s...%s", t.base, t.head)
  elseif t.kind == "commit" then
    t.id = "commit:" .. t.head
    t.label = t.label or t.head
  elseif t.kind == "range" then
    t.id = string.format("range:%s..%s", t.base, t.head)
    t.label = t.label or string.format("%s..%s", t.base, t.head)
  else
    error("rv: unknown target kind: " .. tostring(t.kind))
  end
  return t
end

---@param owner string
---@param repo string
---@param number number
---@param raw string
---@param host string|nil
---@return rv.Target
local function make_pr(owner, repo, number, raw, host)
  if not owner or owner == "" or not repo or repo == "" then
    error("rv: PR target requires owner and repo")
  end
  if type(number) ~= "number" or number < 1 or number ~= math.floor(number) then
    error("rv: PR number must be a positive integer")
  end
  return with_id_and_label({
    kind = "pr",
    raw = raw,
    host = host or DEFAULT_HOST,
    owner = owner,
    repo = repo,
    number = number,
  })
end

---@param owner string
---@param repo string
---@param base string
---@param head string
---@param raw string
---@param host string|nil
---@return rv.Target
local function make_compare(owner, repo, base, head, raw, host)
  if base == "" or head == "" then
    error("rv: compare target requires base and head")
  end
  return with_id_and_label({
    kind = "compare",
    raw = raw,
    host = host or DEFAULT_HOST,
    owner = owner,
    repo = repo,
    base = base,
    head = head,
  })
end

---@param base string
---@param head string
---@param raw string
---@return rv.Target
local function make_local_branch(base, head, raw)
  if base == "" or head == "" then
    error("rv: local branch target requires base and head")
  end
  local root = M.git_root()
  return with_id_and_label({
    kind = "local_branch",
    raw = raw,
    base = base,
    head = head,
    local_path = root,
  })
end

---@param sha string
---@param raw string
---@return rv.Target
local function make_commit(sha, raw)
  return with_id_and_label({
    kind = "commit",
    raw = raw,
    head = sha:lower(),
    local_path = M.git_root(),
  })
end

---@param base string
---@param head string
---@param raw string
---@return rv.Target
local function make_range(base, head, raw)
  if base == "" or head == "" then
    error("rv: range target requires base and head")
  end
  return with_id_and_label({
    kind = "range",
    raw = raw,
    base = base,
    head = head,
    local_path = M.git_root(),
  })
end

---@param spec rv.TargetSpec
---@return rv.Target
local function parse_table(spec)
  local kind = spec.kind
  local raw = spec.raw or vim.inspect(spec)

  if kind == "pr" or (not kind and spec.number) then
    return make_pr(spec.owner, spec.repo, tonumber(spec.number), raw, spec.host)
  end

  if kind == "compare" or (not kind and spec.owner and spec.repo and spec.base and spec.head) then
    return make_compare(spec.owner, spec.repo, spec.base, spec.head, raw, spec.host)
  end

  if kind == "local_branch" then
    local t = make_local_branch(spec.base, spec.head, raw)
    if spec.local_path then
      t.local_path = spec.local_path
    end
    if spec.label then
      t.label = spec.label
    end
    return t
  end

  if kind == "commit" then
    local sha = spec.head or spec.base
    if not sha or not sha:match("^%x%x%x%x%x%x%x+$") then
      error("rv: commit target requires a 7+ hex sha")
    end
    local t = make_commit(sha, raw)
    if spec.local_path then
      t.local_path = spec.local_path
    end
    if spec.label then
      t.label = spec.label
    end
    return t
  end

  if kind == "range" then
    local t = make_range(spec.base, spec.head, raw)
    if spec.local_path then
      t.local_path = spec.local_path
    end
    if spec.label then
      t.label = spec.label
    end
    return t
  end

  error("rv: unrecognized table target spec")
end

---@param s string
---@return rv.Target
local function parse_string(s)
  local spec = util.trim(s)
  if spec == "" then
    error("rv: empty target spec")
  end

  -- https://github.com/owner/repo/pull/123 (optional trailing slash / query)
  local host, owner, repo, number = spec:match("^https?://([^/]+)/([^/]+)/([^/]+)/pull/(%d+)/?.*$")
  if host then
    return make_pr(owner, repo, tonumber(number), spec, host)
  end

  -- owner/repo#123
  owner, repo, number = spec:match("^([^/#]+)/([^/#]+)#(%d+)$")
  if owner then
    return make_pr(owner, repo, tonumber(number), spec, DEFAULT_HOST)
  end

  -- owner/repo:base...head  or  owner/repo@base...head
  local base, head
  owner, repo, base, head = spec:match("^([^/:@]+)/([^/:@]+)[:@](.+)%.%.%.(.+)$")
  if owner then
    return make_compare(owner, repo, base, head, spec, DEFAULT_HOST)
  end

  -- range: base..head (two dots, not three) — e.g. abc123~3..abc123 or sha1..sha2
  if not spec:find("...", 1, true) then
    base, head = spec:match("^(.+)%.%.(.+)$")
    if base then
      return make_range(base, head, spec)
    end
  end

  -- local branch: base...head
  base, head = spec:match("^([^/]+)%.%.%.([^/]+)$")
  if base then
    return make_local_branch(base, head, spec)
  end

  -- commit sha (7+ hex)
  if spec:match("^%x%x%x%x%x%x%x+$") then
    return make_commit(spec, spec)
  end

  error("rv: unrecognized target spec: " .. spec)
end

---Parse a single review target from a string or table.
---@param spec string|rv.TargetSpec
---@return rv.Target
function M.parse(spec)
  if type(spec) == "table" then
    return parse_table(spec)
  end
  if type(spec) == "string" then
    return parse_string(spec)
  end
  error("rv: target spec must be a string or table")
end

---Parse many target specs.
---@param specs string[]|rv.TargetSpec[]|string|rv.TargetSpec
---@return rv.Target[]
function M.parse_many(specs)
  if type(specs) == "string" then
    specs = { specs }
  elseif type(specs) == "table" and specs[1] == nil then
    -- {} is an empty list; a TargetSpec has named fields
    local empty = true
    for _ in pairs(specs) do
      empty = false
      break
    end
    if empty then
      return {}
    end
    specs = { specs }
  end
  if type(specs) ~= "table" then
    error("rv: parse_many expects a list of specs")
  end
  local out = {}
  for i, spec in ipairs(specs) do
    local ok, result = pcall(M.parse, spec)
    if not ok then
      error(string.format("rv: target[%d]: %s", i, tostring(result)))
    end
    out[#out + 1] = result
  end
  return out
end

return M
