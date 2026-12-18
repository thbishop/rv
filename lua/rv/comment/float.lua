local config = require("rv.config")

local M = {}

---@class rv.CommentFloatOpts
---@field title string|nil
---@field body string|nil
---@field anchor_line number|nil  -- 1-indexed buffer line to place float under
---@field on_save fun(body: string)
---@field on_cancel fun()|nil

---Compute editor row just under anchor_line in the current window.
---@param anchor_line number
---@return number
local function row_under_line(anchor_line)
  local win = vim.api.nvim_get_current_win()
  local info = vim.fn.getwininfo(win)[1]
  if not info then
    return 0
  end
  local topline = info.topline or 1
  local winrow = (info.winrow or 1) - 1
  -- Screen row of the line relative to window content
  local relative = anchor_line - topline + 1
  return math.max(0, winrow + relative)
end

---Open a markdown float for writing/editing a comment.
---@param opts rv.CommentFloatOpts
---@return integer bufnr, integer winid
function M.open(opts)
  opts = opts or {}
  local cfg = config.get().comment
  local width = cfg.float_width or 72
  local height = cfg.float_height or 8

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "markdown"
  vim.bo[buf].modifiable = true

  local initial = opts.body or ""
  local lines = vim.split(initial, "\n", { plain = true })
  if #lines == 0 then
    lines = { "" }
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)

  local columns = vim.o.columns
  local lines_total = vim.o.lines
  local row = opts.anchor_line and row_under_line(opts.anchor_line)
    or math.floor((lines_total - height) / 2)
  if row + height + 2 > lines_total then
    row = math.max(0, lines_total - height - 2)
  end
  local col = math.max(0, math.floor((columns - width) / 2))

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = row,
    col = col,
    style = "minimal",
    border = "rounded",
    title = opts.title or "rv comment",
    title_pos = "center",
  })

  local closed = false
  local function close_win()
    if closed then
      return
    end
    closed = true
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end

  local function save()
    local body_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local body = table.concat(body_lines, "\n"):gsub("%s+$", "")
    close_win()
    if opts.on_save then
      opts.on_save(body)
    end
  end

  local function cancel()
    close_win()
    if opts.on_cancel then
      opts.on_cancel()
    end
  end

  vim.keymap.set("n", "ZZ", save, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set("n", "ZQ", cancel, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set("n", "q", cancel, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set({ "n", "i" }, "<C-s>", function()
    vim.cmd("stopinsert")
    save()
  end, { buffer = buf, nowait = true, silent = true })

  vim.api.nvim_create_autocmd("WinClosed", {
    buffer = buf,
    once = true,
    callback = function()
      if not closed and opts.on_cancel then
        closed = true
        opts.on_cancel()
      end
    end,
  })

  vim.cmd("startinsert")
  return buf, win
end

return M
