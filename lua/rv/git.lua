local util = require("rv.util")
local cache = require("rv.cache")

local M = {}

---@class rv.Hunk
---@field old_start number
---@field old_count number
---@field new_start number
---@field new_count number
---@field header string
---@field lines string[]

---@class rv.FileDiff
---@field old_path string|nil
---@field new_path string|nil
---@field status string
---@field hunks rv.Hunk[]

---Ensure session-private bare clone exists; returns session cache path.
---@param repo {host: string, owner: string, repo: string, force?: boolean, session_id?: string, url?: string}
---@return string
function M.ensure_repo(repo)
  local path, err = cache.ensure(repo)
  if err then
    error("rv.git.ensure_repo: " .. err)
  end
  return path
end

---Async ensure_repo. Callback: `cb(ok, path_or_err)`.
---@param repo {host: string, owner: string, repo: string, force?: boolean, session_id?: string, url?: string}
---@param cb fun(ok: boolean, path_or_err: string)
function M.ensure_repo_async(repo, cb)
  cache.ensure_async(repo, function(path, err)
    if err then
      cb(false, "rv.git.ensure_repo: " .. err)
      return
    end
    cb(true, path)
  end)
end

---Fetch PR head and ensure base/head objects exist in a shallow clone.
---@param repo_path string
---@param number number|string
---@param opts {base_ref?: string, base_oid?: string, head_oid?: string}|nil
---@return boolean, string
function M.fetch_pr(repo_path, number, opts)
  opts = opts or {}
  local ref = string.format("+pull/%s/head:refs/rv/pr/%s", number, number)

  -- Prefer branch tip under refs/rv/base/… so later deepen can extend it.
  local base_spec = nil
  local base_ref = opts.base_ref
  if type(base_ref) == "string" and base_ref ~= "" then
    local safe = base_ref:gsub("/", "-")
    base_spec = string.format("+refs/heads/%s:refs/rv/base/%s", base_ref, safe)
  end

  if base_spec then
    -- One network round-trip for PR head + base branch when both needed.
    local ok = cache.fetch(repo_path, { "origin", ref, base_spec })
    if not ok then
      -- Combined fetch can fail if base branch is missing; head is required, base soft.
      local okh, errh = cache.fetch(repo_path, { "origin", ref })
      if not okh then
        return false, errh
      end
      cache.fetch(repo_path, { "origin", base_spec })
    end
  else
    local ok, err = cache.fetch(repo_path, { "origin", ref })
    if not ok then
      return false, err
    end
  end

  if opts.base_oid and not cache.has_object(repo_path, opts.base_oid) then
    local okb, errb = cache.ensure_object(repo_path, opts.base_oid)
    if not okb then
      return false, errb
    end
  end
  if opts.head_oid and not cache.has_object(repo_path, opts.head_oid) then
    local okh, errh = cache.ensure_object(repo_path, opts.head_oid)
    if not okh then
      return false, errh
    end
  end
  return true, ""
end

---Async fetch_pr. Callback: `cb(ok, err)`.
---@param repo_path string
---@param number number|string
---@param opts {base_ref?: string, base_oid?: string, head_oid?: string}|nil
---@param cb fun(ok: boolean, err: string)
function M.fetch_pr_async(repo_path, number, opts, cb)
  opts = opts or {}
  local ref = string.format("+pull/%s/head:refs/rv/pr/%s", number, number)

  local base_spec = nil
  local base_ref = opts.base_ref
  if type(base_ref) == "string" and base_ref ~= "" then
    local safe = base_ref:gsub("/", "-")
    base_spec = string.format("+refs/heads/%s:refs/rv/base/%s", base_ref, safe)
  end

  local function ensure_oids()
    local function ensure_head()
      if not opts.head_oid or cache.has_object(repo_path, opts.head_oid) then
        cb(true, "")
        return
      end
      cache.ensure_object_async(repo_path, opts.head_oid, function(okh, errh)
        if not okh then
          cb(false, errh)
          return
        end
        cb(true, "")
      end)
    end

    if opts.base_oid and not cache.has_object(repo_path, opts.base_oid) then
      cache.ensure_object_async(repo_path, opts.base_oid, function(okb, errb)
        if not okb then
          cb(false, errb)
          return
        end
        ensure_head()
      end)
    else
      ensure_head()
    end
  end

  local function after_head_fetch(ok, err)
    if not ok then
      cb(false, err)
      return
    end
    ensure_oids()
  end

  if base_spec then
    cache.fetch_async(repo_path, { "origin", ref, base_spec }, function(ok)
      if ok then
        after_head_fetch(true, "")
        return
      end
      -- Combined fetch can fail if base branch is missing; head is required, base soft.
      cache.fetch_async(repo_path, { "origin", ref }, function(okh, errh)
        if not okh then
          after_head_fetch(false, errh)
          return
        end
        cache.fetch_async(repo_path, { "origin", base_spec }, function()
          after_head_fetch(true, "")
        end)
      end)
    end)
  else
    cache.fetch_async(repo_path, { "origin", ref }, after_head_fetch)
  end
end

---@param repo_path string
---@param refs string[]
---@return boolean, string
function M.fetch_refs(repo_path, refs)
  local args = { "origin" }
  for _, r in ipairs(refs) do
    args[#args + 1] = r
  end
  return cache.fetch(repo_path, args)
end

---@param repo_path string
---@param rev string
---@return boolean
function M.has_object(repo_path, rev)
  return cache.has_object(repo_path, rev)
end

---@param repo_path string
---@param rev string
---@return boolean, string
function M.ensure_object(repo_path, rev)
  return cache.ensure_object(repo_path, rev)
end

---Async ensure_object. Callback: `cb(ok, err, oid)`.
---@param repo_path string
---@param rev string
---@param cb fun(ok: boolean, err: string, oid: string|nil)
function M.ensure_object_async(repo_path, rev, cb)
  cache.ensure_object_async(repo_path, rev, cb)
end

---@param err string
---@return boolean
local function is_missing_object_err(err)
  if not err or err == "" then
    return false
  end
  local lower = err:lower()
  return lower:find("bad object", 1, true) ~= nil
    or lower:find("not a valid object", 1, true) ~= nil
    or lower:find("unknown revision", 1, true) ~= nil
    or lower:find("invalid revision range", 1, true) ~= nil
    or lower:find("invalid symmetric difference", 1, true) ~= nil
    or lower:find("no merge base", 1, true) ~= nil
    or lower:find("not a valid object name", 1, true) ~= nil
    or lower:find("ambiguous argument", 1, true) ~= nil
end

---Fetch revs at shallow depth and deepen once (no full unshallow).
---Re-fetching present tips expands their ancestry so three-dot merge-base can resolve.
---@param repo_path string
---@param revs string[]
---@return boolean, string
local function fetch_missing_once(repo_path, revs)
  for _, rev in ipairs(revs) do
    if rev and rev ~= "" then
      local ok, err = cache.fetch(repo_path, { "origin", rev })
      if not ok then
        -- Fall back to ensure_object (no-op if already present) when tip fetch fails.
        local ok2, err2 = cache.ensure_object(repo_path, rev)
        if not ok2 then
          return false, err ~= "" and err or err2
        end
      end
    end
  end
  return cache.deepen(repo_path)
end

---@param repo_path string
---@param revs string[]
---@param cb fun(ok: boolean, err: string)
local function fetch_missing_once_async(repo_path, revs, cb)
  local i = 1
  local function next_rev()
    while i <= #revs and (not revs[i] or revs[i] == "") do
      i = i + 1
    end
    if i > #revs then
      cache.deepen_async(repo_path, nil, cb)
      return
    end
    local rev = revs[i]
    i = i + 1
    cache.fetch_async(repo_path, { "origin", rev }, function(ok, err)
      if not ok then
        cache.ensure_object_async(repo_path, rev, function(ok2, err2)
          if not ok2 then
            cb(false, err ~= "" and err or err2)
            return
          end
          next_rev()
        end)
        return
      end
      next_rev()
    end)
  end
  next_rev()
end

---@param base string
---@param head string
---@param opts {three_dot?: boolean}|nil
---@return string[]
local function build_diff_cmd(base, head, opts)
  opts = opts or {}
  local three = opts.three_dot ~= false
  local cmd = {
    "git",
    "-c",
    "core.quotePath=false",
    "diff",
    "--no-color",
    "--no-ext-diff",
    "--src-prefix=a/",
    "--dst-prefix=b/",
  }
  if three then
    cmd[#cmd + 1] = base .. "..." .. head
  else
    cmd[#cmd + 1] = base
    cmd[#cmd + 1] = head
  end
  return cmd
end

---@param repo_path string
---@param base string
---@param head string
---@param opts {three_dot?: boolean, cwd?: string, fetch_missing?: boolean}|nil
---@return string
function M.diff(repo_path, base, head, opts)
  opts = opts or {}
  local cmd = build_diff_cmd(base, head, opts)
  local cwd = opts.cwd or repo_path
  local stdout, stderr, code = util.system(cmd, { cwd = cwd })
  if code ~= 0 and stdout == "" then
    if opts.fetch_missing and is_missing_object_err(stderr) then
      local okf, errf = fetch_missing_once(repo_path, { base, head })
      if not okf then
        error("rv.git.diff: " .. stderr .. " (fetch retry: " .. tostring(errf) .. ")")
      end
      stdout, stderr, code = util.system(cmd, { cwd = cwd })
      if code ~= 0 and stdout == "" then
        error("rv.git.diff: " .. stderr)
      end
      return stdout
    end
    error("rv.git.diff: " .. stderr)
  end
  return stdout
end

---Async diff. Callback: `cb(ok, stdout_or_err)`.
---@param repo_path string
---@param base string
---@param head string
---@param opts {three_dot?: boolean, cwd?: string, fetch_missing?: boolean}|nil
---@param cb fun(ok: boolean, stdout_or_err: string)
function M.diff_async(repo_path, base, head, opts, cb)
  opts = opts or {}
  local cmd = build_diff_cmd(base, head, opts)
  local cwd = opts.cwd or repo_path

  local function run_once(after_fetch)
    util.system_async(cmd, {
      cwd = cwd,
      on_exit = function(stdout, stderr, code)
        if code ~= 0 and stdout == "" then
          if not after_fetch and opts.fetch_missing and is_missing_object_err(stderr) then
            fetch_missing_once_async(repo_path, { base, head }, function(okf, errf)
              if not okf then
                cb(false, "rv.git.diff: " .. stderr .. " (fetch retry: " .. tostring(errf) .. ")")
                return
              end
              run_once(true)
            end)
            return
          end
          cb(false, "rv.git.diff: " .. stderr)
          return
        end
        cb(true, stdout)
      end,
    })
  end

  run_once(false)
end

---@param repo_path string
---@param base string
---@param head string
---@return {status: string, path: string}[]
function M.diff_name_status(repo_path, base, head)
  local cmd = { "git", "diff", "--name-status", "--no-color", base .. "..." .. head }
  local stdout, stderr, code = util.system(cmd, { cwd = repo_path })
  if code ~= 0 and stdout == "" then
    error("rv.git.diff_name_status: " .. stderr)
  end
  local out = {}
  for _, line in ipairs(util.split_lines(stdout)) do
    local status, path = line:match("^(%S+)%s+(.+)$")
    if status and path then
      -- renames: R100\told\tnew — take new path; status letter only
      local letter = status:sub(1, 1)
      if letter == "R" or letter == "C" then
        local oldp, newp = path:match("^(.+)\t(.+)$")
        out[#out + 1] = { status = letter, path = newp or path, old_path = oldp }
      else
        out[#out + 1] = { status = letter, path = path }
      end
    end
  end
  return out
end

---@param repo_path string
---@param rev string
---@param path string
---@return string|nil
function M.show_file(repo_path, rev, path)
  local cmd = { "git", "show", rev .. ":" .. path }
  local stdout, _, code = util.system(cmd, { cwd = repo_path })
  if code ~= 0 then
    return nil
  end
  return stdout
end

---@param cwd string
---@param base string
---@param head string
---@param opts {three_dot?: boolean, fetch_missing?: boolean}|nil
---@return string
function M.local_diff(cwd, base, head, opts)
  opts = opts or {}
  local three_dot = opts.three_dot
  if three_dot == nil then
    three_dot = true
  end
  return M.diff(cwd, base, head, {
    cwd = cwd,
    three_dot = three_dot,
    fetch_missing = opts.fetch_missing,
  })
end

---Async local_diff. Callback: `cb(ok, stdout_or_err)`.
---@param cwd string
---@param base string
---@param head string
---@param opts {three_dot?: boolean, fetch_missing?: boolean}|nil
---@param cb fun(ok: boolean, stdout_or_err: string)
function M.local_diff_async(cwd, base, head, opts, cb)
  opts = opts or {}
  local three_dot = opts.three_dot
  if three_dot == nil then
    three_dot = true
  end
  M.diff_async(cwd, base, head, {
    cwd = cwd,
    three_dot = three_dot,
    fetch_missing = opts.fetch_missing,
  }, cb)
end

---@param path string|nil
---@return string|nil
local function strip_ab_prefix(path)
  if not path or path == "/dev/null" then
    return nil
  end
  return path:gsub("^[ab]/", "")
end

---@param file rv.FileDiff
local function infer_status(file)
  if file.status and file.status ~= "" then
    return
  end
  if not file.old_path and file.new_path then
    file.status = "A"
  elseif file.old_path and not file.new_path then
    file.status = "D"
  else
    file.status = "M"
  end
end

---Parse unified diff text into FileDiff list.
---@param diff_text string
---@return rv.FileDiff[]
function M.parse_unified_diff(diff_text)
  local files = {}
  ---@type rv.FileDiff|nil
  local cur = nil
  ---@type rv.Hunk|nil
  local hunk = nil

  local function finish_file()
    if cur then
      infer_status(cur)
      files[#files + 1] = cur
    end
    cur = nil
    hunk = nil
  end

  for _, line in ipairs(util.split_lines(diff_text)) do
    local a_path, b_path = line:match("^diff %-%-git a/(.+) b/(.+)$")
    if a_path then
      finish_file()
      cur = {
        old_path = a_path,
        new_path = b_path,
        status = "",
        hunks = {},
      }
      hunk = nil
    elseif cur and line:sub(1, 2) == "@@" then
      -- New hunk (also resets so later ---/+++ headers are file-level again).
      local o_s, o_c, n_s, n_c = line:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@")
      if o_s then
        hunk = {
          old_start = tonumber(o_s),
          old_count = tonumber(o_c ~= "" and o_c or "1"),
          new_start = tonumber(n_s),
          new_count = tonumber(n_c ~= "" and n_c or "1"),
          header = line,
          lines = {},
        }
        cur.hunks[#cur.hunks + 1] = hunk
      end
    elseif hunk and (line:sub(1, 1) == " " or line:sub(1, 1) == "+" or line:sub(1, 1) == "-" or line:sub(1, 1) == "\\") then
      -- Prefer hunk body when inside a hunk: a deleted Lua comment "-- foo"
      -- becomes "--- foo" and must not be treated as a --- path header.
      hunk.lines[#hunk.lines + 1] = line
    elseif cur and hunk == nil and line:match("^new file mode") then
      cur.status = "A"
      cur.old_path = nil
    elseif cur and hunk == nil and line:match("^deleted file mode") then
      cur.status = "D"
      cur.new_path = nil
    elseif cur and hunk == nil and line:match("^rename from ") then
      cur.status = "R"
      cur.old_path = line:match("^rename from (.+)$")
    elseif cur and hunk == nil and line:match("^rename to ") then
      cur.status = "R"
      cur.new_path = line:match("^rename to (.+)$")
    elseif cur and hunk == nil and line:match("^%-%-%- ") then
      local p = line:match("^%-%-%- (.+)$")
      if p == "/dev/null" then
        cur.old_path = nil
        if cur.status == "" then
          cur.status = "A"
        end
      else
        cur.old_path = strip_ab_prefix(p) or cur.old_path
      end
    elseif cur and hunk == nil and line:match("^%+%+%+ ") then
      local p = line:match("^%+%+%+ (.+)$")
      if p == "/dev/null" then
        cur.new_path = nil
        if cur.status == "" then
          cur.status = "D"
        end
      else
        cur.new_path = strip_ab_prefix(p) or cur.new_path
      end
    end
  end

  finish_file()
  return files
end

return M
