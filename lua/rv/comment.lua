local config = require("rv.config")
local util = require("rv.util")
local store = require("rv.comment.store")
local float = require("rv.comment.float")
local export = require("rv.comment.export")

local M = {}

local NS = vim.api.nvim_create_namespace("rv_comments")

---@type integer|nil review buffer to decorate
local review_bufnr = nil

---@alias rv.CommentLocator fun(bufnr: integer, line1: integer, line2: integer): rv.CommentLocation

---@class rv.CommentLocation
---@field file string
---@field start_line number
---@field end_line number
---@field side "new"|"old"|nil
---@field repo string|nil
---@field ref string|nil
---@field target_id string|nil
---@field code string|nil

---@type rv.CommentLocator|nil
local locator = nil

---Default locator: buffer name + visual line numbers + line text.
---@param bufnr integer
---@param line1 integer
---@param line2 integer
---@return rv.CommentLocation
local function default_locator(bufnr, line1, line2)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" then
    name = "[No Name]"
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, line1 - 1, line2, false)
  return {
    file = name,
    start_line = line1,
    end_line = line2,
    side = "new",
    repo = nil,
    ref = nil,
    target_id = nil,
    code = table.concat(lines, "\n"),
  }
end

---Diff render hooks this to map buffer lines -> real file locations.
---@param fn rv.CommentLocator
function M.set_locator(fn)
  locator = fn
end

---@return rv.CommentLocator
function M.get_locator()
  return locator or default_locator
end

---Track which buffer receives comment signs / virtual text.
---@param bufnr integer|nil
function M.set_review_buf(bufnr)
  review_bufnr = bufnr
end

---@return integer|nil
function M.get_review_buf()
  return review_bufnr
end

---@param loc rv.CommentLocation
---@param body string
---@param existing rv.Comment|nil
---@return rv.Comment
local function build_comment(loc, body, existing)
  local now = os.time()
  return {
    id = existing and existing.id or store.new_id(),
    repo = loc.repo,
    ref = loc.ref,
    target_id = loc.target_id,
    file = loc.file,
    start_line = loc.start_line,
    end_line = loc.end_line,
    side = loc.side or "new",
    code = loc.code or "",
    body = body,
    created_at = existing and existing.created_at or now,
    updated_at = now,
  }
end

---@param bufnr integer
---@param c rv.Comment
---@param file_line number
---@return integer|nil
local function lookup_buf_line(bufnr, c, file_line)
  local ok, render = pcall(require, "rv.diff.render")
  if not ok or type(render) ~= "table" then
    return file_line
  end

  local all = type(render.get_all_meta) == "function" and render.get_all_meta(bufnr) or nil
  if not all or next(all) == nil then
    -- Non-diff buffer: treat file lines as buffer lines.
    return file_line
  end

  if type(render.lookup_line) == "function" then
    return render.lookup_line(bufnr, {
      target_id = c.target_id,
      file = c.file,
      side = c.side == "old" and "old" or "new",
      line = file_line,
    })
  end

  local want_old = c.side == "old"
  for lnum, meta in pairs(all) do
    if meta.kind == "line" and meta.file == c.file then
      if not c.target_id or not meta.target_id or meta.target_id == c.target_id then
        local fl = want_old and meta.old_line or meta.new_line
        if fl == file_line then
          return lnum
        end
      end
    end
  end
  return nil
end

---Map a comment's start file line → review buffer line.
---@param bufnr integer
---@param c rv.Comment
---@return integer|nil
local function buffer_line_for_comment(bufnr, c)
  return lookup_buf_line(bufnr, c, c.start_line)
end

---All review-buffer lines covered by a comment's file line range (ordered, unique).
---@param bufnr integer
---@param c rv.Comment
---@return integer[]
local function buffer_lines_for_comment(bufnr, c)
  local start_f = c.start_line or 1
  local end_f = c.end_line or start_f
  if end_f < start_f then
    start_f, end_f = end_f, start_f
  end
  ---@type integer[]
  local lines = {}
  ---@type table<integer, boolean>
  local seen = {}
  for fl = start_f, end_f do
    local bl = lookup_buf_line(bufnr, c, fl)
    if bl and not seen[bl] then
      seen[bl] = true
      lines[#lines + 1] = bl
    end
  end
  table.sort(lines)
  return lines
end

---Wrap comment body into virt_lines chunks (annotate-style, below the block).
---@param body string
---@param prefix string
---@param wrap_at number
---@param hl string
---@return string[][]
local function wrap_virt_lines(body, prefix, wrap_at, hl)
  local text = (body or ""):gsub("\n", " ")
  local cont = string.rep(" ", #prefix)
  ---@type string[][]
  local out = {}
  if wrap_at <= 0 or #prefix + #text <= wrap_at then
    out[#out + 1] = { { prefix .. text, hl } }
    return out
  end
  local remaining = text
  local first = true
  while #remaining > 0 do
    local p = first and prefix or cont
    local avail = math.max(8, wrap_at - #p)
    if #remaining <= avail then
      out[#out + 1] = { { p .. remaining, hl } }
      break
    end
    local break_at = avail
    local space = remaining:sub(1, avail):match(".*()%s")
    if space and space > avail / 2 then
      break_at = space - 1
    end
    out[#out + 1] = { { p .. remaining:sub(1, break_at), hl } }
    remaining = remaining:sub(break_at + 1):gsub("^%s+", "")
    first = false
  end
  return out
end

---Refresh signs (every covered line) + gray virt_lines under the block.
function M.refresh_decorations()
  local bufnr = review_bufnr
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  vim.api.nvim_buf_clear_namespace(bufnr, NS, 0, -1)

  local cfg = config.get().comment
  local sign_text = cfg.sign_text or ">>"
  local show_vt = cfg.virtual_text ~= false
  local prefix = cfg.virt_prefix or "  > "
  local wrap_at = cfg.wrap_at or 80
  local line_count = vim.api.nvim_buf_line_count(bufnr)

  ---@type table<integer, boolean> lines that already have a sign
  local signed = {}
  ---@type table<integer, rv.Comment[]> virt_lines anchored at end buffer line
  local below = {}

  for _, c in ipairs(store.all()) do
    local buf_lines = buffer_lines_for_comment(bufnr, c)
    if #buf_lines > 0 then
      for _, bl in ipairs(buf_lines) do
        if bl >= 1 and bl <= line_count and not signed[bl] then
          signed[bl] = true
          vim.api.nvim_buf_set_extmark(bufnr, NS, bl - 1, 0, {
            sign_text = sign_text,
            sign_hl_group = "DiagnosticInfo",
            priority = 10,
          })
        end
      end
      local end_bl = buf_lines[#buf_lines]
      below[end_bl] = below[end_bl] or {}
      below[end_bl][#below[end_bl] + 1] = c
    end
  end

  if show_vt then
    for end_bl, group in pairs(below) do
      if end_bl >= 1 and end_bl <= line_count then
        ---@type string[][]
        local virt = {}
        for i, c in ipairs(group) do
          local body = c.body or ""
          if body ~= "" then
            local chunks = wrap_virt_lines(body, prefix, wrap_at, "Comment")
            for _, row in ipairs(chunks) do
              virt[#virt + 1] = row
            end
            if i < #group then
              virt[#virt + 1] = { { "", "Comment" } }
            end
          end
        end
        if #virt > 0 then
          vim.api.nvim_buf_set_extmark(bufnr, NS, end_bl - 1, 0, {
            virt_lines = virt,
            virt_lines_above = false,
            priority = 20,
          })
        end
      end
    end
  end
end

local function after_change()
  store.persist()
  M.refresh_decorations()
end

---Programmatic add for agents/tests (skips float).
---@param opts table
---@return rv.Comment
function M.add(opts)
  opts = opts or {}
  local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()
  local line1 = opts.start_line or opts.line1 or 1
  local line2 = opts.end_line or opts.line2 or line1

  local loc
  if opts.file then
    loc = {
      file = opts.file,
      start_line = line1,
      end_line = line2,
      side = opts.side or "new",
      repo = opts.repo,
      ref = opts.ref,
      target_id = opts.target_id,
      code = opts.code,
    }
    if not loc.code then
      local resolved = M.get_locator()(bufnr, line1, line2)
      loc.code = resolved.code
      loc.repo = loc.repo or resolved.repo
      loc.ref = loc.ref or resolved.ref
      loc.target_id = loc.target_id or resolved.target_id
    end
  else
    loc = M.get_locator()(bufnr, line1, line2)
    loc.side = opts.side or loc.side or "new"
    loc.repo = opts.repo or loc.repo
    loc.ref = opts.ref or loc.ref
    loc.target_id = opts.target_id or loc.target_id
    if opts.code then
      loc.code = opts.code
    end
  end

  local body = opts.body or ""
  local comment = build_comment(loc, body, nil)
  if opts.id then
    comment.id = opts.id
  end
  store.upsert(comment)
  after_change()
  return comment
end

---@param opts {force_cursor?: boolean}|nil
---@return integer, integer visual line1, line2 (1-indexed, ordered)
local function visual_range(opts)
  opts = opts or {}
  if opts.force_cursor then
    local cur = vim.fn.line(".")
    return cur, cur
  end
  local mode = vim.fn.mode()
  if mode == "v" or mode == "V" or mode == "\22" then
    local a = vim.fn.getpos("v")[2]
    local b = vim.fn.getpos(".")[2]
    if a > b then
      a, b = b, a
    end
    return a, b
  end
  -- Ignore stale '< / '> marks outside visual mode — use cursor line only.
  local cur = vim.fn.line(".")
  return cur, cur
end

---Open float under selection; on save store comment and refresh decorations.
---@param opts {force_cursor?: boolean}|nil
function M.add_visual(opts)
  opts = opts or {}
  local bufnr = vim.api.nvim_get_current_buf()
  if not review_bufnr then
    M.set_review_buf(bufnr)
  end

  local line1, line2 = visual_range(opts)
  -- Leave visual mode if active
  if vim.fn.mode():find("[vV\22]") then
    vim.cmd("normal! \27") -- ESC
  end

  local loc = M.get_locator()(bufnr, line1, line2)
  float.open({
    title = string.format("comment %s:%d-%d", loc.file, loc.start_line, loc.end_line),
    anchor_line = line2,
    body = "",
    on_save = function(body)
      if body == "" then
        util.notify("empty comment discarded", vim.log.levels.WARN)
        return
      end
      local comment = build_comment(loc, body, nil)
      store.upsert(comment)
      after_change()
      util.notify("comment saved (" .. comment.id .. ")")
    end,
  })
end

---Normal-mode add: always the cursor line (never stale visual marks).
function M.add_cursor_line()
  return M.add_visual({ force_cursor = true })
end

---Restore comments from the active session (call before first persist on open).
function M.load_from_session()
  store.load_from_session()
  M.refresh_decorations()
end

---@return rv.Comment[]
function M.list()
  return vim.deepcopy(store.all())
end

---Find comments covering the review-buffer cursor line (file/line from meta).
---@param bufnr integer|nil
---@return rv.Comment[]
function M.find_at_cursor(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local lnum = vim.fn.line(".")
  local ok, render = pcall(require, "rv.diff.render")
  local meta = ok and type(render.get_meta) == "function" and render.get_meta(bufnr, lnum) or nil

  local file, target_id, file_line, side
  if meta and meta.kind == "line" then
    file = meta.file
    target_id = meta.target_id
    if meta.new_line then
      file_line, side = meta.new_line, "new"
    elseif meta.old_line then
      file_line, side = meta.old_line, "old"
    end
  end

  ---@type rv.Comment[]
  local hits = {}
  for _, c in ipairs(store.all()) do
    local match = false
    if file and file_line and c.file == file then
      if (not target_id or not c.target_id or c.target_id == target_id)
        and file_line >= c.start_line
        and file_line <= c.end_line
        and (not side or not c.side or c.side == side)
      then
        match = true
      end
    end
    -- Also match when cursor sits on any decorated buffer line for this comment.
    if not match then
      for _, bl in ipairs(buffer_lines_for_comment(bufnr, c)) do
        if bl == lnum then
          match = true
          break
        end
      end
    end
    if match then
      hits[#hits + 1] = c
    end
  end

  table.sort(hits, function(a, b)
    local ra = (a.end_line or a.start_line) - a.start_line
    local rb = (b.end_line or b.start_line) - b.start_line
    if ra ~= rb then
      return ra < rb
    end
    return (a.updated_at or 0) > (b.updated_at or 0)
  end)
  return hits
end

---@param id string
function M.edit(id)
  local existing = store.get(id)
  if not existing then
    util.notify("comment not found: " .. tostring(id), vim.log.levels.ERROR)
    return
  end
  local bufnr = review_bufnr or vim.api.nvim_get_current_buf()
  local anchor = buffer_line_for_comment(bufnr, existing) or vim.fn.line(".")
  float.open({
    title = string.format("edit %s", id),
    anchor_line = anchor,
    body = existing.body or "",
    on_save = function(body)
      existing.body = body
      existing.updated_at = os.time()
      store.upsert(existing)
      after_change()
      util.notify("comment updated (" .. id .. ")")
    end,
  })
end

---Edit the comment under the cursor (tightest matching range if several).
---@return boolean
function M.edit_under_cursor()
  local hits = M.find_at_cursor()
  if #hits == 0 then
    util.notify("no comment under cursor", vim.log.levels.WARN)
    return false
  end
  if #hits > 1 then
    util.notify(string.format("editing nearest of %d comments", #hits))
  end
  M.edit(hits[1].id)
  return true
end

---@param id string
---@return boolean
function M.remove(id)
  local ok = store.remove(id)
  if ok then
    after_change()
    util.notify("comment removed (" .. id .. ")")
  else
    util.notify("comment not found: " .. tostring(id), vim.log.levels.ERROR)
  end
  return ok
end

function M.clear()
  store.clear()
  after_change()
  util.notify("comments cleared")
end

---@return string
function M.to_markdown()
  return export.to_markdown(store.all())
end

---Yank markdown to + and * registers; notify count.
---@return string
function M.yank_markdown()
  local md = M.to_markdown()
  vim.fn.setreg("+", md)
  vim.fn.setreg("*", md)
  local n = store.count()
  util.notify(string.format("yanked %d comment(s) as markdown", n))
  return md
end

---Open all comments in the quickfix list (jump to review buffer lines).
function M.open_list()
  local comments = store.all()
  if #comments == 0 then
    util.notify("no comments", vim.log.levels.INFO)
    return
  end
  local bufnr = review_bufnr
  ---@type table[]
  local items = {}
  for _, c in ipairs(comments) do
    local lnum = 1
    if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
      lnum = buffer_line_for_comment(bufnr, c) or 1
    end
    local preview = (c.body or ""):gsub("\n", " ")
    if #preview > 80 then
      preview = preview:sub(1, 77) .. "..."
    end
    local loc = string.format("%s:%d-%d", c.file or "?", c.start_line or 0, c.end_line or 0)
    if c.repo and c.repo ~= "" then
      loc = c.repo .. " " .. loc
    end
    items[#items + 1] = {
      bufnr = bufnr,
      filename = (bufnr and vim.api.nvim_buf_is_valid(bufnr)) and vim.api.nvim_buf_get_name(bufnr)
        or nil,
      lnum = lnum,
      col = 1,
      text = string.format("%s  %s", loc, preview),
    }
  end
  vim.fn.setqflist({}, " ", { title = "rv comments", items = items })
  vim.cmd("copen")
end

---@param dir integer 1 next, -1 prev
local function jump_comment(dir)
  local bufnr = review_bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  ---@type integer[]
  local starts = {}
  ---@type table<integer, rv.Comment>
  local by_start = {}
  for _, c in ipairs(store.all()) do
    local bl = buffer_line_for_comment(bufnr, c)
    if bl then
      if not by_start[bl] or ((c.updated_at or 0) > (by_start[bl].updated_at or 0)) then
        by_start[bl] = c
      end
    end
  end
  for bl in pairs(by_start) do
    starts[#starts + 1] = bl
  end
  table.sort(starts)
  if #starts == 0 then
    util.notify("no comments", vim.log.levels.INFO)
    return
  end
  local cur = vim.fn.line(".")
  local target
  if dir > 0 then
    for _, bl in ipairs(starts) do
      if bl > cur then
        target = bl
        break
      end
    end
    target = target or starts[1]
  else
    for i = #starts, 1, -1 do
      if starts[i] < cur then
        target = starts[i]
        break
      end
    end
    target = target or starts[#starts]
  end
  local win = vim.fn.bufwinid(bufnr)
  if win == -1 then
    vim.api.nvim_set_current_buf(bufnr)
    win = 0
  end
  vim.api.nvim_win_set_cursor(win == -1 and 0 or win, { target, 0 })
end

function M.next()
  jump_comment(1)
end

function M.prev()
  jump_comment(-1)
end

-- Re-export store helpers useful for tests / session restore
M._store = store
M._NS = NS
M._buffer_lines_for_comment = buffer_lines_for_comment

return M
