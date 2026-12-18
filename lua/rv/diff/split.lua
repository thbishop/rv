---@mod rv.diff.split Diffview-style horizontal old|new split
local M = {}

---@class rv.SplitState
---@field old_win number|nil
---@field new_win number|nil
---@field restore_bufnr number|nil
---@field tree_win number|nil
---@field old_buf number|nil
---@field new_buf number|nil

---@type rv.SplitState
local state = {
  old_win = nil,
  new_win = nil,
  restore_bufnr = nil,
  tree_win = nil,
  old_buf = nil,
  new_buf = nil,
}

---@return boolean
local function win_valid(win)
  return type(win) == "number" and vim.api.nvim_win_is_valid(win)
end

---@return boolean
local function buf_valid(buf)
  return type(buf) == "number" and vim.api.nvim_buf_is_valid(buf)
end

---Apply vim diff window options (Diffview-style).
---@param win number
local function enable_diff(win)
  if not win_valid(win) then
    return
  end
  vim.wo[win].diff = true
  vim.wo[win].scrollbind = true
  vim.wo[win].cursorbind = true
  vim.wo[win].foldmethod = "diff"
  vim.wo[win].wrap = false
  vim.wo[win].number = true
  vim.wo[win].relativenumber = false
end

---Clear diff options before closing / restoring.
---@param win number
local function disable_diff(win)
  if not win_valid(win) then
    return
  end
  pcall(function()
    vim.wo[win].diff = false
    vim.wo[win].scrollbind = false
    vim.wo[win].cursorbind = false
    vim.wo[win].foldmethod = "manual"
    vim.wo[win].winbar = ""
  end)
end

---@param win number
---@param lnum number
local function jump_zz(win, lnum)
  if not win_valid(win) then
    return
  end
  local buf = vim.api.nvim_win_get_buf(win)
  local max = vim.api.nvim_buf_line_count(buf)
  local row = math.max(1, math.min(lnum, max))
  pcall(vim.api.nvim_win_set_cursor, win, { row, 0 })
  vim.api.nvim_win_call(win, function()
    vim.cmd("normal! zz")
  end)
end

---@return boolean
function M.is_open()
  return win_valid(state.old_win) and win_valid(state.new_win)
end

---@return {old: number|nil, new: number|nil}
function M.wins()
  return { old = state.old_win, new = state.new_win }
end

---Focus both panes on the given file lines.
---@param old_line number|nil
---@param new_line number|nil
function M.focus_lines(old_line, new_line)
  if not M.is_open() then
    return
  end
  jump_zz(state.old_win, old_line or 1)
  jump_zz(state.new_win, new_line or 1)
  if win_valid(state.new_win) then
    vim.api.nvim_set_current_win(state.new_win)
  end
end

---Close side-by-side wins. Restores unified/detail buffer unless opts.restore == false.
---@param opts {restore?: boolean}|nil
function M.close(opts)
  opts = opts or {}
  local restore = opts.restore ~= false
  local restore_bufnr = state.restore_bufnr
  local tree_win = state.tree_win
  local old_win = state.old_win
  local new_win = state.new_win

  for _, win in ipairs({ old_win, new_win }) do
    if win_valid(win) then
      disable_diff(win)
    end
  end

  -- Prefer keeping one window for restore; close the other.
  if win_valid(new_win) then
    pcall(vim.api.nvim_win_close, new_win, true)
  end

  local keep = win_valid(old_win) and old_win or nil
  if not keep then
    -- old already gone; nothing to restore into
    state.old_win = nil
    state.new_win = nil
    state.old_buf = nil
    state.new_buf = nil
    state.restore_bufnr = nil
    state.tree_win = nil
    return
  end

  if restore and restore_bufnr and buf_valid(restore_bufnr) then
    pcall(vim.api.nvim_win_set_buf, keep, restore_bufnr)
    if tree_win and win_valid(tree_win) then
      -- tree | detail
      vim.api.nvim_set_current_win(keep)
    else
      vim.api.nvim_set_current_win(keep)
    end
  elseif not restore then
    -- Caller rebuilds layout; leave keep as-is or close if orphaned.
    if tree_win and win_valid(tree_win) and keep ~= tree_win then
      pcall(vim.api.nvim_win_close, keep, true)
      keep = nil
    end
  end

  state.old_win = nil
  state.new_win = nil
  state.old_buf = nil
  state.new_buf = nil
  state.restore_bufnr = nil
  state.tree_win = nil
end

---Open Diffview-style horizontal old|new split.
---Unified: full-tab OLD | NEW (unified hidden, restored on close).
---Tree: left tree stays; right becomes OLD | NEW.
---@param opts {
---  old_buf: number,
---  new_buf: number,
---  old_line?: number,
---  new_line?: number,
---  main_win?: number,
---  tree_win?: number,
---  restore_bufnr?: number,
---  old_label?: string,
---  new_label?: string,
---  on_buf?: fun(bufnr: number),
---}
function M.open(opts)
  opts = opts or {}
  local old_buf = opts.old_buf
  local new_buf = opts.new_buf
  if not buf_valid(old_buf) or not buf_valid(new_buf) then
    return
  end

  -- Tear down existing split without restoring (we replace it).
  if M.is_open() or win_valid(state.old_win) or win_valid(state.new_win) then
    M.close({ restore = false })
  end

  local tree_win = opts.tree_win
  if tree_win and not win_valid(tree_win) then
    tree_win = nil
  end

  local tab = vim.api.nvim_get_current_tabpage()
  local wins = vim.api.nvim_tabpage_list_wins(tab)

  local saved_splitright = vim.o.splitright
  vim.o.splitright = true

  local old_win, new_win

  if tree_win then
    -- Close every window except the tree, then split right twice: tree | old | new
    for _, win in ipairs(wins) do
      if win ~= tree_win and win_valid(win) then
        pcall(vim.api.nvim_win_close, win, true)
      end
    end
    vim.api.nvim_set_current_win(tree_win)
    vim.cmd("vsplit")
    old_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(old_win, old_buf)
    vim.cmd("vsplit")
    new_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(new_win, new_buf)
  else
    -- Unified: replace current/main with old|new
    local main_win = opts.main_win
    if not win_valid(main_win) then
      main_win = vim.api.nvim_get_current_win()
    end
    -- Close other wins in tab so we get a clean full-tab split
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
      if win ~= main_win and win_valid(win) then
        pcall(vim.api.nvim_win_close, win, true)
      end
    end
    vim.api.nvim_set_current_win(main_win)
    vim.api.nvim_win_set_buf(main_win, old_buf)
    old_win = main_win
    vim.cmd("vsplit")
    new_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(new_win, new_buf)
  end

  vim.o.splitright = saved_splitright

  state.old_win = old_win
  state.new_win = new_win
  state.old_buf = old_buf
  state.new_buf = new_buf
  state.restore_bufnr = opts.restore_bufnr
  state.tree_win = tree_win

  enable_diff(old_win)
  enable_diff(new_win)

  local old_label = opts.old_label or "OLD"
  local new_label = opts.new_label or "NEW"
  pcall(function()
    vim.wo[old_win].winbar = old_label
    vim.wo[new_win].winbar = new_label
  end)

  if type(opts.on_buf) == "function" then
    pcall(opts.on_buf, old_buf)
    pcall(opts.on_buf, new_buf)
  end

  M.focus_lines(opts.old_line or 1, opts.new_line or 1)
end

return M
