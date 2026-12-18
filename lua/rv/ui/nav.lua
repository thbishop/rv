---@mod rv.ui.nav Hunk / file / target navigation in the review buffer
local render = require("rv.diff.render")

local M = {}

---@param bufnr number
---@return rv.LineMeta|nil
function M.meta_at_cursor(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  return render.get_meta(bufnr, lnum)
end

---@param bufnr number
---@param pred fun(meta: rv.LineMeta, lnum: number): boolean
---@param forward boolean
---@return number|nil
local function find_line(bufnr, pred, forward)
  local map = render.get_all_meta(bufnr)
  local cur = vim.api.nvim_win_get_cursor(0)[1]
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if forward then
    for lnum = cur + 1, line_count do
      local meta = map[lnum]
      if meta and pred(meta, lnum) then
        return lnum
      end
    end
    for lnum = 1, cur do
      local meta = map[lnum]
      if meta and pred(meta, lnum) then
        return lnum
      end
    end
  else
    for lnum = cur - 1, 1, -1 do
      local meta = map[lnum]
      if meta and pred(meta, lnum) then
        return lnum
      end
    end
    for lnum = line_count, cur, -1 do
      local meta = map[lnum]
      if meta and pred(meta, lnum) then
        return lnum
      end
    end
  end
  return nil
end

---@param lnum number|nil
local function goto_line(lnum)
  if not lnum then
    return false
  end
  vim.api.nvim_win_set_cursor(0, { lnum, 0 })
  vim.cmd("normal! zz")
  return true
end

---@param bufnr number|nil
---@param forward boolean
---@return boolean
function M.goto_hunk(bufnr, forward)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local lnum = find_line(bufnr, function(meta)
    return meta.kind == "hunk_header"
  end, forward)
  return goto_line(lnum)
end

---@param bufnr number|nil
---@param forward boolean
---@return boolean
function M.goto_file(bufnr, forward)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local lnum = find_line(bufnr, function(meta)
    return meta.kind == "header_file"
  end, forward)
  return goto_line(lnum)
end

---@param bufnr number|nil
---@param forward boolean
---@return boolean
function M.goto_target(bufnr, forward)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local lnum = find_line(bufnr, function(meta)
    return meta.kind == "header_target"
  end, forward)
  return goto_line(lnum)
end

function M.next_hunk(bufnr)
  return M.goto_hunk(bufnr, true)
end

function M.prev_hunk(bufnr)
  return M.goto_hunk(bufnr, false)
end

function M.next_file(bufnr)
  return M.goto_file(bufnr, true)
end

function M.prev_file(bufnr)
  return M.goto_file(bufnr, false)
end

function M.next_target(bufnr)
  return M.goto_target(bufnr, true)
end

function M.prev_target(bufnr)
  return M.goto_target(bufnr, false)
end

return M
