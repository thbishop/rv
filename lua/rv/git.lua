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

---Ensure bare clone exists; returns cache path.
---@param repo {host: string, owner: string, repo: string, force?: boolean}
---@return string
function M.ensure_repo(repo)
  local path, err = cache.ensure(repo)
  if err then
    error("rv.git.ensure_repo: " .. err)
  end
  return path
end

---@param repo_path string
---@param number number|string
---@return boolean, string
function M.fetch_pr(repo_path, number)
  local ref = string.format("pull/%s/head:refs/rv/pr/%s", number, number)
  local ok, err = cache.fetch(repo_path, { "origin", ref })
  return ok, err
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
---@param base string
---@param head string
---@param opts {three_dot?: boolean, cwd?: string}|nil
---@return string
function M.diff(repo_path, base, head, opts)
  opts = opts or {}
  local three = opts.three_dot ~= false
  local range = three and (base .. "..." .. head) or nil
  local cmd = { "git", "diff", "--no-color" }
  if three then
    cmd[#cmd + 1] = range
  else
    cmd[#cmd + 1] = base
    cmd[#cmd + 1] = head
  end
  local cwd = opts.cwd or repo_path
  local stdout, stderr, code = util.system(cmd, { cwd = cwd })
  if code ~= 0 and stdout == "" then
    error("rv.git.diff: " .. stderr)
  end
  return stdout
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
---@return string
function M.local_diff(cwd, base, head)
  return M.diff(cwd, base, head, { cwd = cwd, three_dot = true })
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
    elseif cur and line:match("^new file mode") then
      cur.status = "A"
      cur.old_path = nil
    elseif cur and line:match("^deleted file mode") then
      cur.status = "D"
      cur.new_path = nil
    elseif cur and line:match("^rename from ") then
      cur.status = "R"
      cur.old_path = line:match("^rename from (.+)$")
    elseif cur and line:match("^rename to ") then
      cur.status = "R"
      cur.new_path = line:match("^rename to (.+)$")
    elseif cur and line:match("^%-%-%- ") then
      local p = line:match("^%-%-%- (.+)$")
      if p == "/dev/null" then
        cur.old_path = nil
        if cur.status == "" then
          cur.status = "A"
        end
      else
        cur.old_path = strip_ab_prefix(p) or cur.old_path
      end
    elseif cur and line:match("^%+%+%+ ") then
      local p = line:match("^%+%+%+ (.+)$")
      if p == "/dev/null" then
        cur.new_path = nil
        if cur.status == "" then
          cur.status = "D"
        end
      else
        cur.new_path = strip_ab_prefix(p) or cur.new_path
      end
    elseif cur and line:sub(1, 2) == "@@" then
      local o_s, o_c, n_s, n_c, header =
        line:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@(.*)$")
      if o_s then
        hunk = {
          old_start = tonumber(o_s),
          old_count = tonumber(o_c ~= "" and o_c or "1"),
          new_start = tonumber(n_s),
          new_count = tonumber(n_c ~= "" and n_c or "1"),
          header = util.trim(header or ""),
          lines = {},
        }
        cur.hunks[#cur.hunks + 1] = hunk
      end
    elseif hunk and (line:sub(1, 1) == " " or line:sub(1, 1) == "+" or line:sub(1, 1) == "-" or line == "\\ No newline at end of file") then
      hunk.lines[#hunk.lines + 1] = line
    end
  end

  finish_file()
  return files
end

return M
