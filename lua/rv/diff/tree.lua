---@mod rv.diff.tree Diffview-like left file list
local render = require("rv.diff.render")

local M = {}

---@class rv.TreeState
---@field tree_bufnr number|nil
---@field detail_bufnr number|nil
---@field win_tree number|nil
---@field win_detail number|nil
---@field entries {line: number, target_id: string, path: string|nil, kind: string}[]

---@type rv.TreeState
local state = {
  tree_bufnr = nil,
  detail_bufnr = nil,
  win_tree = nil,
  win_detail = nil,
  entries = {},
}

---@return number
local function ensure_tree_buf()
  if state.tree_bufnr and vim.api.nvim_buf_is_valid(state.tree_bufnr) then
    return state.tree_bufnr
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "rv-tree"
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_set_name(buf, "rv://tree")
  state.tree_bufnr = buf
  return buf
end

---Strip CR/LF so nvim_buf_set_lines never sees embedded newlines.
---@param s string
---@return string
local function clean_line(s)
  return (tostring(s):gsub("[\r\n]", " "))
end

---@param model rv.DiffModel
---@return string[], {line: number, target_id: string, path: string|nil, kind: string}[]
local function build_tree_lines(model)
  local lines = {}
  local entries = {}
  for _, td in ipairs(model.targets or {}) do
    local t = td.target or {}
    local tid = t.id or "?"
    local label = clean_line(t.label or tid)
    local status = td.status or ""
    local suffix = ""
    if status == "loading" then
      suffix = " …"
    elseif status == "error" then
      suffix = " !"
    end
    lines[#lines + 1] = label .. suffix
    entries[#entries + 1] = {
      line = #lines,
      target_id = tid,
      path = nil,
      kind = "target",
    }
    for _, file in ipairs(td.files or {}) do
      local mark = "  "
      if file.status == "added" or file.status == "A" then
        mark = "+ "
      elseif file.status == "deleted" or file.status == "D" then
        mark = "- "
      else
        mark = "  "
      end
      lines[#lines + 1] = mark .. clean_line(file.path or "")
      entries[#entries + 1] = {
        line = #lines,
        target_id = tid,
        path = file.path,
        kind = "file",
      }
    end
    if status == "loading" and #(td.files or {}) == 0 then
      lines[#lines + 1] = "  (loading…)"
      entries[#entries + 1] = {
        line = #lines,
        target_id = tid,
        path = nil,
        kind = "placeholder",
      }
    elseif status == "error" and #(td.files or {}) == 0 then
      lines[#lines + 1] = "  (error)"
      entries[#entries + 1] = {
        line = #lines,
        target_id = tid,
        path = nil,
        kind = "placeholder",
      }
    elseif #(td.files or {}) == 0 and status == "ready" then
      lines[#lines + 1] = "  (no changes)"
      entries[#entries + 1] = {
        line = #lines,
        target_id = tid,
        path = nil,
        kind = "placeholder",
      }
    end
  end
  if #lines == 0 then
    lines[1] = "(no targets)"
  end
  return lines, entries
end

---Render the left tree buffer from model.
---@param model rv.DiffModel
---@return number bufnr
function M.render(model)
  local buf = ensure_tree_buf()
  local lines, entries = build_tree_lines(model)
  state.entries = entries
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  return buf
end

---@return {target_id: string, path: string|nil, kind: string}|nil
function M.entry_at_cursor()
  if not state.tree_bufnr or not vim.api.nvim_buf_is_valid(state.tree_bufnr) then
    return nil
  end
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  for _, e in ipairs(state.entries) do
    if e.line == lnum then
      return e
    end
  end
  return nil
end

---Jump detail buffer to selected file/target (cursor only; does not open split).
---Side-by-side split is opened via tree_select / `<CR>` in review keymaps.
---@param detail_bufnr number
---@param model rv.DiffModel
function M.sync_detail(detail_bufnr, model)
  local entry = M.entry_at_cursor()
  if not entry or not detail_bufnr or not vim.api.nvim_buf_is_valid(detail_bufnr) then
    return
  end
  local lnum
  if entry.path then
    lnum = render.find_file_line(detail_bufnr, entry.target_id, entry.path)
  else
    lnum = render.find_target_line(detail_bufnr, entry.target_id)
  end
  if not lnum then
    return
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == detail_bufnr then
      pcall(vim.api.nvim_win_set_cursor, win, { lnum, 0 })
      vim.api.nvim_win_call(win, function()
        vim.cmd("normal! zz")
      end)
      break
    end
  end
end

---Open tree+detail layout in current tab. Returns tree and detail bufnrs.
---@param model rv.DiffModel
---@param detail_bufnr number
---@return number tree_bufnr, number detail_bufnr
function M.open_layout(model, detail_bufnr)
  local tree_buf = M.render(model)
  state.detail_bufnr = detail_bufnr

  -- Use current window for detail; open tree on the left
  local detail_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(detail_win, detail_bufnr)
  state.win_detail = detail_win

  vim.cmd("topleft 28vsplit")
  local tree_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(tree_win, tree_buf)
  -- winfixwidth is boolean; width via nvim_win_set_width (winwidth is global)
  vim.wo[tree_win].winfixwidth = true
  pcall(vim.api.nvim_win_set_width, tree_win, 28)
  vim.wo[tree_win].number = false
  vim.wo[tree_win].relativenumber = false
  vim.wo[tree_win].signcolumn = "no"
  state.win_tree = tree_win

  vim.api.nvim_set_current_win(detail_win)
  return tree_buf, detail_bufnr
end

---@return number|nil
function M.tree_bufnr()
  return state.tree_bufnr
end

---@return rv.TreeState
function M.state()
  return state
end

function M.close()
  if state.win_tree and vim.api.nvim_win_is_valid(state.win_tree) then
    pcall(vim.api.nvim_win_close, state.win_tree, true)
  end
  state.win_tree = nil
  if state.tree_bufnr and vim.api.nvim_buf_is_valid(state.tree_bufnr) then
    pcall(vim.api.nvim_buf_delete, state.tree_bufnr, { force = true })
  end
  state.tree_bufnr = nil
  state.entries = {}
end

return M
