---@mod rv.diff.expand Expand context lines around the current hunk
local config = require("rv.config")
local model_mod = require("rv.diff.model")
local render = require("rv.diff.render")

local M = {}

---@param text string|nil
---@return string[]
local function split_file_lines(text)
  if not text or text == "" then
    return {}
  end
  local lines = vim.split(text, "\n", { plain = true })
  if #lines > 0 and lines[#lines] == "" then
    table.remove(lines)
  end
  return lines
end

---Fetch file contents at a revision (defensive).
---@param repo_path string|nil
---@param rev string|nil
---@param path string
---@return string[]|nil
local function show_lines(repo_path, rev, path)
  if not repo_path or not rev or not path then
    return nil
  end
  local ok, git = pcall(require, "rv.git")
  if not ok or type(git.show_file) ~= "function" then
    return nil
  end
  local ok2, content = pcall(git.show_file, repo_path, rev, path)
  if not ok2 or type(content) ~= "string" then
    return nil
  end
  return split_file_lines(content)
end

---@param hunk rv.Hunk
---@param side "old"|"new"
---@return number, number  start_line, end_line (1-based inclusive in file)
local function hunk_span(hunk, side)
  if side == "old" then
    local start = hunk.old_start or 1
    local count = hunk.old_count or 0
    if count <= 0 then
      return math.max(1, start), math.max(1, start)
    end
    return start, start + count - 1
  end
  local start = hunk.new_start or 1
  local count = hunk.new_count or 0
  if count <= 0 then
    return math.max(1, start), math.max(1, start)
  end
  return start, start + count - 1
end

---Prepend/append context lines to a hunk using head (new) file when available.
---@param td rv.TargetDiff
---@param file rv.FileDiff
---@param hunk rv.Hunk
---@param n number
---@return boolean changed
local function expand_hunk(td, file, hunk, n)
  local path = file.path or file.new_path
  local new_lines = show_lines(td.repo_path, td.head, path)
  -- Only fetch base/old when head/new is unavailable.
  local old_lines = nil
  if not new_lines then
    local old_path = file.old_path or path
    old_lines = show_lines(td.repo_path, td.base, old_path)
  end

  if not new_lines and not old_lines then
    return false
  end

  local before = {}
  local after = {}

  if new_lines then
    local ns, ne = hunk_span(hunk, "new")
    local old_start = hunk.old_start or 1
    local new_start = hunk.new_start or 1
    local from = math.max(1, ns - n)
    local to = math.min(#new_lines, ne + n)
    for i = from, ns - 1 do
      local approx_old = old_start + (i - new_start)
      before[#before + 1] = {
        type = " ",
        text = new_lines[i],
        new_line = i,
        -- Approximate pairing for context outside the hunk.
        old_line = approx_old >= 1 and approx_old or nil,
      }
    end
    for i = ne + 1, to do
      local approx_old = old_start + (i - new_start)
      after[#after + 1] = {
        type = " ",
        text = new_lines[i],
        new_line = i,
        old_line = approx_old >= 1 and approx_old or nil,
      }
    end
  elseif old_lines then
    local os_, oe = hunk_span(hunk, "old")
    local from = math.max(1, os_ - n)
    local to = math.min(#old_lines, oe + n)
    for i = from, os_ - 1 do
      before[#before + 1] = {
        type = " ",
        text = old_lines[i],
        old_line = i,
        new_line = nil,
      }
    end
    for i = oe + 1, to do
      after[#after + 1] = {
        type = " ",
        text = old_lines[i],
        old_line = i,
        new_line = nil,
      }
    end
  end

  if #before == 0 and #after == 0 then
    return false
  end

  local merged = {}
  for _, l in ipairs(before) do
    merged[#merged + 1] = l
  end
  for _, l in ipairs(hunk.lines or {}) do
    merged[#merged + 1] = l
  end
  for _, l in ipairs(after) do
    merged[#merged + 1] = l
  end
  hunk.lines = merged

  -- Expand header counts roughly
  local add_before = #before
  local add_after = #after
  hunk.old_start = math.max(1, (hunk.old_start or 1) - add_before)
  hunk.new_start = math.max(1, (hunk.new_start or 1) - add_before)
  hunk.old_count = (hunk.old_count or 0) + add_before + add_after
  hunk.new_count = (hunk.new_count or 0) + add_before + add_after
  hunk.header = string.format(
    "@@ -%d,%d +%d,%d @@",
    hunk.old_start,
    hunk.old_count,
    hunk.new_start,
    hunk.new_count
  )
  return true
end

---Expand context around the hunk under the cursor. Mutates model.
---@param bufnr number
---@param model rv.DiffModel
---@param opts {lines?: number}|nil
---@return boolean
function M.expand_at_cursor(bufnr, model, opts)
  opts = opts or {}
  local n = opts.lines or config.get().diff.expand_lines or 10
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  local meta = render.get_meta(bufnr, lnum)
  if not meta or not meta.hunk_id then
    return false
  end

  local indexed = model_mod.find_hunk(model, meta.hunk_id)
  if not indexed then
    return false
  end

  local td = model.targets[indexed.target_idx]
  local file = td and td.files and td.files[indexed.file_idx]
  local hunk = file and file.hunks and file.hunks[indexed.hunk_idx]
  if not td or not file or not hunk then
    return false
  end

  local changed = expand_hunk(td, file, hunk, n)
  if changed then
    model_mod.rebuild_index(model)
  end
  return changed
end

return M
