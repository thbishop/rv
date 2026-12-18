---@mod rv.ui.keymaps Buffer-local review keymaps
local config = require("rv.config")

local M = {}

local setup_done = false

---Global setup hook (called from rv.setup). Buffer maps applied via apply().
function M.setup()
  setup_done = true
end

---@return boolean
local function keymaps_enabled()
  local km = config.get().keymaps
  if km == false then
    return false
  end
  return true
end

---@param bufnr number
---@param mode string
---@param lhs string
---@param rhs string|function
---@param desc string
local function map(bufnr, mode, lhs, rhs, desc)
  vim.keymap.set(mode, lhs, rhs, {
    buffer = bufnr,
    silent = true,
    noremap = true,
    desc = desc,
  })
end

---@param mod string
---@param fn string
---@param ... any
local function call(mod, fn, ...)
  local ok, m = pcall(require, mod)
  if not ok then
    return
  end
  local f = m[fn]
  if type(f) == "function" then
    return f(...)
  end
end

---Apply buffer-local review keymaps when config.keymaps is enabled.
---@param bufnr number
---@param opts {is_tree?: boolean}|nil
function M.apply(bufnr, opts)
  if not keymaps_enabled() then
    return
  end
  opts = opts or {}

  if opts.is_tree then
    map(bufnr, "n", "<CR>", function()
      call("rv.review", "tree_select")
    end, "rv: open side-by-side split for file")
    map(bufnr, "n", "gf", function()
      call("rv.review", "tree_select")
    end, "rv: open side-by-side split for file")
    map(bufnr, "n", "T", function()
      call("rv.review", "toggle_mode")
    end, "rv: toggle tree/unified")
    map(bufnr, "n", "q", function()
      call("rv.review", "close")
    end, "rv: close review")
    return
  end

  map(bufnr, "n", "]h", function()
    call("rv.ui.nav", "next_hunk", bufnr)
    -- Only sync preview if already open — do not open on every hunk nav (perf).
    local ok, review = pcall(require, "rv.review")
    if ok and type(review.preview_is_open) == "function" and review.preview_is_open() then
      call("rv.review", "sync_preview")
    end
  end, "rv: next hunk")
  map(bufnr, "n", "[h", function()
    call("rv.ui.nav", "prev_hunk", bufnr)
    local ok, review = pcall(require, "rv.review")
    if ok and type(review.preview_is_open) == "function" and review.preview_is_open() then
      call("rv.review", "sync_preview")
    end
  end, "rv: prev hunk")
  map(bufnr, "n", "gp", function()
    call("rv.review", "sync_preview")
  end, "rv: sync side-by-side split")
  map(bufnr, "n", "]f", function()
    call("rv.ui.nav", "next_file", bufnr)
  end, "rv: next file")
  map(bufnr, "n", "[f", function()
    call("rv.ui.nav", "prev_file", bufnr)
  end, "rv: prev file")
  map(bufnr, "n", "]t", function()
    call("rv.ui.nav", "next_target", bufnr)
  end, "rv: next target")
  map(bufnr, "n", "[t", function()
    call("rv.ui.nav", "prev_target", bufnr)
  end, "rv: prev target")

  map(bufnr, "n", "za", function()
    call("rv.review", "expand_context")
  end, "rv: expand context")
  map(bufnr, "n", "<leader>re", function()
    call("rv.review", "expand_context")
  end, "rv: expand context")

  map(bufnr, "n", "gf", function()
    call("rv.review", "open_split_at_cursor")
  end, "rv: open side-by-side split")
  map(bufnr, "n", "<CR>", function()
    call("rv.review", "open_split_at_cursor")
  end, "rv: open side-by-side split")

  map(bufnr, "n", "c", function()
    local ok, comment = pcall(require, "rv.comment")
    if not ok then
      return
    end
    if type(comment.add_cursor_line) == "function" then
      comment.add_cursor_line()
    elseif type(comment.add_visual) == "function" then
      comment.add_visual({ force_cursor = true })
    end
  end, "rv: add comment on cursor line")
  map(bufnr, "v", "c", function()
    local ok, comment = pcall(require, "rv.comment")
    if ok and type(comment.add_visual) == "function" then
      comment.add_visual()
    end
  end, "rv: add comment on visual selection")

  map(bufnr, "n", "gy", function()
    local ok, comment = pcall(require, "rv.comment")
    if ok and type(comment.yank_markdown) == "function" then
      comment.yank_markdown()
    elseif ok and type(comment.yank) == "function" then
      comment.yank()
    end
  end, "rv: yank comments")

  map(bufnr, "n", "e", function()
    local ok, comment = pcall(require, "rv.comment")
    if ok and type(comment.edit_under_cursor) == "function" then
      comment.edit_under_cursor()
    end
  end, "rv: edit comment under cursor")

  map(bufnr, "n", "gl", function()
    local ok, comment = pcall(require, "rv.comment")
    if ok and type(comment.open_list) == "function" then
      comment.open_list()
    end
  end, "rv: comment quickfix list")

  map(bufnr, "n", "]c", function()
    local ok, comment = pcall(require, "rv.comment")
    if ok and type(comment.next) == "function" then
      comment.next()
    end
  end, "rv: next comment")
  map(bufnr, "n", "[c", function()
    local ok, comment = pcall(require, "rv.comment")
    if ok and type(comment.prev) == "function" then
      comment.prev()
    end
  end, "rv: prev comment")

  map(bufnr, "n", "T", function()
    call("rv.review", "toggle_mode")
  end, "rv: toggle tree/unified")

  map(bufnr, "n", "q", function()
    call("rv.review", "close")
  end, "rv: close review")
end

---Keymaps for Diffview-style old|new split buffers.
---`q` closes the split and returns to unified/tree (does not close the review).
---@param bufnr number
function M.apply_split(bufnr)
  if not keymaps_enabled() then
    return
  end
  map(bufnr, "n", "q", function()
    call("rv.review", "close_split")
  end, "rv: close side-by-side split")
  map(bufnr, "n", "T", function()
    call("rv.review", "close_split")
    call("rv.review", "toggle_mode")
  end, "rv: toggle tree/unified")
end

function M.is_setup()
  return setup_done
end

return M
