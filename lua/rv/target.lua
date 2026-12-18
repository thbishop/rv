local util = require("rv.util")

local M = {}

---Default API/git host: `GH_HOST` when set (Enterprise), else github.com.
---@return string
local function default_host()
  return util.gh_host()
end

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
    local host = t.host or default_host()
    t.host = host
    t.id = string.format("pr:%s/%s/%s#%d", host, t.owner, t.repo, t.number)
    t.label = t.label or string.format("%s/%s#%d", t.owner, t.repo, t.number)
  elseif t.kind == "compare" then
    local host = t.host or default_host()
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
    host = host or default_host(),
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
    host = host or default_host(),
    owner = owner,
    repo = repo,
    base = base,
    head = head,
  })
end

---@param path_hint string|nil
---@return string
local function resolve_local_path(path_hint)
  if path_hint and path_hint ~= "" then
    return M.git_root(path_hint)
  end
  return M.git_root()
end

---@param t rv.Target
---@return boolean
local function is_local_kind(t)
  return t.kind == "local_branch" or t.kind == "commit" or t.kind == "range"
end

---@param base string
---@param head string
---@param raw string
---@param path_hint string|nil
---@return rv.Target
local function make_local_branch(base, head, raw, path_hint)
  if base == "" or head == "" then
    error("rv: local branch target requires base and head")
  end
  return with_id_and_label({
    kind = "local_branch",
    raw = raw,
    base = base,
    head = head,
    local_path = resolve_local_path(path_hint),
  })
end

---@param sha string
---@param raw string
---@param path_hint string|nil
---@return rv.Target
local function make_commit(sha, raw, path_hint)
  return with_id_and_label({
    kind = "commit",
    raw = raw,
    head = sha:lower(),
    local_path = resolve_local_path(path_hint),
  })
end

---@param base string
---@param head string
---@param raw string
---@param path_hint string|nil
---@return rv.Target
local function make_range(base, head, raw, path_hint)
  if base == "" or head == "" then
    error("rv: range target requires base and head")
  end
  return with_id_and_label({
    kind = "range",
    raw = raw,
    base = base,
    head = head,
    local_path = resolve_local_path(path_hint),
  })
end

---@param spec rv.TargetSpec
---@param path_hint string|nil default worktree for local kinds when spec.local_path unset
---@return rv.Target
local function parse_table(spec, path_hint)
  local kind = spec.kind
  local raw = spec.raw or vim.inspect(spec)
  -- Per-target local_path wins over opts.cwd / opts.local_path.
  local local_hint = spec.local_path or path_hint

  if kind == "pr" or (not kind and spec.number) then
    return make_pr(spec.owner, spec.repo, tonumber(spec.number), raw, spec.host)
  end

  if kind == "compare" or (not kind and spec.owner and spec.repo and spec.base and spec.head) then
    return make_compare(spec.owner, spec.repo, spec.base, spec.head, raw, spec.host)
  end

  if kind == "local_branch" then
    local t = make_local_branch(spec.base, spec.head, raw, local_hint)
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
    local t = make_commit(sha, raw, local_hint)
    if spec.label then
      t.label = spec.label
    end
    return t
  end

  if kind == "range" then
    local t = make_range(spec.base, spec.head, raw, local_hint)
    if spec.label then
      t.label = spec.label
    end
    return t
  end

  error("rv: unrecognized table target spec")
end

---@param s string
---@param path_hint string|nil
---@return rv.Target
local function parse_string(s, path_hint)
  local spec = util.trim(s)
  if spec == "" then
    error("rv: empty target spec")
  end

  -- https://github.com/owner/repo/pull/123 (optional trailing slash / query)
  local host, owner, repo, number = spec:match("^https?://([^/]+)/([^/]+)/([^/]+)/pull/(%d+)/?.*$")
  if host then
    return make_pr(owner, repo, tonumber(number), spec, host)
  end

  -- owner/repo#123 (host from GH_HOST / github.com)
  owner, repo, number = spec:match("^([^/#]+)/([^/#]+)#(%d+)$")
  if owner then
    return make_pr(owner, repo, tonumber(number), spec, default_host())
  end

  -- owner/repo:base...head  or  owner/repo@base...head
  local base, head
  owner, repo, base, head = spec:match("^([^/:@]+)/([^/:@]+)[:@](.+)%.%.%.(.+)$")
  if owner then
    return make_compare(owner, repo, base, head, spec, default_host())
  end

  -- range: base..head (two dots, not three) — e.g. abc123~3..abc123 or sha1..sha2
  if not spec:find("...", 1, true) then
    base, head = spec:match("^(.+)%.%.(.+)$")
    if base then
      return make_range(base, head, spec, path_hint)
    end
  end

  -- local branch: base...head (slashes OK: origin/main...feat/login).
  -- Matched after owner/repo:base...head so remote compare keeps priority.
  base, head = spec:match("^(.+)%.%.%.(.+)$")
  if base and base ~= "" and head and head ~= "" then
    return make_local_branch(base, head, spec, path_hint)
  end

  -- commit sha (7+ hex)
  if spec:match("^%x%x%x%x%x%x%x+$") then
    return make_commit(spec, spec, path_hint)
  end

  error("rv: unrecognized target spec: " .. spec)
end

---Bind local_path on local kinds to git_root(path). Overwrites parse-time cwd.
---Does not touch pr/compare targets. Table specs that already set local_path should
---be applied before calling this, or re-applied after; prefer parse_many opts.
---@param targets rv.Target[]
---@param path string
---@return rv.Target[]
function M.bind_local_path(targets, path)
  if not path or path == "" then
    return targets
  end
  local root = M.git_root(path)
  for _, t in ipairs(targets or {}) do
    if is_local_kind(t) then
      t.local_path = root
    end
  end
  return targets
end

---@class rv.ParseOpts
---@field local_path string|nil worktree root (or any path inside it)
---@field cwd string|nil alias for local_path

---Parse a single review target from a string or table.
---@param spec string|rv.TargetSpec
---@param opts rv.ParseOpts|nil
---@return rv.Target
function M.parse(spec, opts)
  opts = opts or {}
  local path_hint = opts.local_path or opts.cwd
  if type(spec) == "table" then
    return parse_table(spec, path_hint)
  end
  if type(spec) == "string" then
    return parse_string(spec, path_hint)
  end
  error("rv: target spec must be a string or table")
end

---Parse many target specs.
---@param specs string[]|rv.TargetSpec[]|string|rv.TargetSpec
---@param opts rv.ParseOpts|nil
---@return rv.Target[]
function M.parse_many(specs, opts)
  opts = opts or {}
  local bind_path = opts.local_path or opts.cwd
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
  local parse_opts = { local_path = bind_path }
  local out = {}
  ---@type table<number, string> indices with explicit per-target local_path
  local explicit = {}
  for i, spec in ipairs(specs) do
    if type(spec) == "table" and type(spec.local_path) == "string" and spec.local_path ~= "" then
      explicit[i] = spec.local_path
    end
    local ok, result = pcall(M.parse, spec, parse_opts)
    if not ok then
      error(string.format("rv: target[%d]: %s", i, tostring(result)))
    end
    out[#out + 1] = result
  end
  if bind_path then
    M.bind_local_path(out, bind_path)
    -- Restore per-target local_path from table specs (wins over opts.cwd).
    for i, path in pairs(explicit) do
      if out[i] and is_local_kind(out[i]) then
        out[i].local_path = M.git_root(path)
      end
    end
  end
  return out
end

return M
