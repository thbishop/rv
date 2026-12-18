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

---Map a comment's file line → review buffer line using render metadata when present.
---@param bufnr integer
---@param c rv.Comment
---@return integer|nil
local function buffer_line_for_comment(bufnr, c)
  local ok, render = pcall(require, "rv.diff.render")
  if not ok or type(render) ~= "table" then
    return c.start_line
  end

  local all = type(render.get_all_meta) == "function" and render.get_all_meta(bufnr) or nil
  if not all or next(all) == nil then
    -- Non-diff / no metadata: start_line is already a buffer line.
    return c.start_line
  end

  -- Prefer O(1) reverse index when available.
  if type(render.lookup_line) == "function" then
    return render.lookup_line(bufnr, {
      target_id = c.target_id,
      file = c.file,
      side = c.side == "old" and "old" or "new",
      line = c.start_line,
    })
  end

  -- Fallback: linear scan over meta (older render without lookup_line).
  local want_old = c.side == "old"
  for lnum, meta in pairs(all) do
    if meta.kind == "line" and meta.file == c.file then
      if not c.target_id or not meta.target_id or meta.target_id == c.target_id then
        local fl = want_old and meta.old_line or meta.new_line
        if fl == c.start_line then
          return lnum
        end
      end
    end
  end
  return nil
end

---Refresh signs and optional virtual text on the review buffer.
function M.refresh_decorations()
  local bufnr = review_bufnr
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  vim.api.nvim_buf_clear_namespace(bufnr, NS, 0, -1)

  local cfg = config.get().comment
  local sign_text = cfg.sign_text or ">>"
  local show_vt = cfg.virtual_text ~= false

  -- Group comments by review-buffer line for signs
  ---@type table<number, rv.Comment[]>
  local by_line = {}
  for _, c in ipairs(store.all()) do
    local line = buffer_line_for_comment(bufnr, c)
    if line then
      by_line[line] = by_line[line] or {}
      table.insert(by_line[line], c)
    end
  end

  local line_count = vim.api.nvim_buf_line_count(bufnr)
  for line, group in pairs(by_line) do
    if line >= 1 and line <= line_count then
      local first = group[1]
      local vt = nil
      if show_vt and first.body and first.body ~= "" then
        local preview = first.body:gsub("\n", " ")
        if #preview > 40 then
          preview = preview:sub(1, 37) .. "..."
        end
        local extra = #group > 1 and (" (+" .. (#group - 1) .. ")") or ""
        vt = { { " " .. sign_text .. " " .. preview .. extra, "Comment" } }
      end
      vim.api.nvim_buf_set_extmark(bufnr, NS, line - 1, 0, {
        sign_text = sign_text,
        sign_hl_group = "DiagnosticInfo",
        virt_text = vt,
        virt_text_pos = vt and "eol" or nil,
      })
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

---@param id string
function M.edit(id)
  local existing = store.get(id)
  if not existing then
    util.notify("comment not found: " .. tostring(id), vim.log.levels.ERROR)
    return
  end
  float.open({
    title = string.format("edit %s", id),
    anchor_line = existing.end_line or existing.start_line,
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

-- Re-export store helpers useful for tests / session restore
M._store = store
M._NS = NS

return M
