---@mod rv.diff.render Unified review buffer rendering
local M = {}

local NS = vim.api.nvim_create_namespace("rv_diff")
local META_NS = vim.api.nvim_create_namespace("rv_diff_meta")

---@class rv.LineMeta
---@field target_id string|nil
---@field file string|nil
---@field new_line number|nil
---@field old_line number|nil
---@field hunk_id string|nil
---@field kind "header_target"|"header_file"|"hunk_header"|"line"|"placeholder"|"empty"
---@field target_idx number|nil
---@field file_idx number|nil
---@field hunk_idx number|nil

---@type table<number, rv.LineMeta[]>
local buf_meta = {}

local function hl_exists(name)
  return vim.fn.hlexists(name) == 1
end

local function set_hl(bufnr, line0, hl)
  if not hl or not hl_exists(hl) then
    return
  end
  vim.api.nvim_buf_add_highlight(bufnr, NS, hl, line0, 0, -1)
end

---@param bufnr number
function M.clear(bufnr)
  vim.api.nvim_buf_clear_namespace(bufnr, NS, 0, -1)
  vim.api.nvim_buf_clear_namespace(bufnr, META_NS, 0, -1)
  buf_meta[bufnr] = nil
end

---@param bufnr number
---@param lnum number 1-based
---@return rv.LineMeta|nil
function M.get_meta(bufnr, lnum)
  local map = buf_meta[bufnr]
  if not map then
    return nil
  end
  return map[lnum]
end

---@param bufnr number
---@return table<number, rv.LineMeta>
function M.get_all_meta(bufnr)
  return buf_meta[bufnr] or {}
end

---Find first buffer line for a hunk id (1-based).
---@param bufnr number
---@param hunk_id string
---@return number|nil
function M.find_hunk_line(bufnr, hunk_id)
  local map = buf_meta[bufnr] or {}
  for lnum, meta in pairs(map) do
    if meta.hunk_id == hunk_id and (meta.kind == "hunk_header" or meta.kind == "line") then
      return lnum
    end
  end
  return nil
end

---Find first buffer line for a file under a target.
---@param bufnr number
---@param target_id string
---@param path string|nil
---@return number|nil
function M.find_file_line(bufnr, target_id, path)
  local map = buf_meta[bufnr] or {}
  local best = nil
  for lnum, meta in pairs(map) do
    if meta.target_id == target_id and meta.kind == "header_file" then
      if not path or meta.file == path then
        if not best or lnum < best then
          best = lnum
        end
      end
    end
  end
  return best
end

---Find first buffer line for a target header.
---@param bufnr number
---@param target_id string
---@return number|nil
function M.find_target_line(bufnr, target_id)
  local map = buf_meta[bufnr] or {}
  for lnum, meta in pairs(map) do
    if meta.target_id == target_id and meta.kind == "header_target" then
      return lnum
    end
  end
  return nil
end

---@param lines string[]
---@param meta_list rv.LineMeta[]
---@param text string
---@param meta rv.LineMeta
local function push(lines, meta_list, text, meta)
  -- nvim_buf_set_lines rejects any array item that contains "\n"
  text = tostring(text or "")
  local parts = vim.split(text, "\n", { plain = true })
  if #parts == 0 then
    parts = { "" }
  end
  for _, part in ipairs(parts) do
    if part:sub(-1) == "\r" then
      part = part:sub(1, -2)
    end
    lines[#lines + 1] = part
    meta_list[#meta_list + 1] = meta
  end
end

---Render a DiffModel into a unified review buffer.
---@param bufnr number
---@param model rv.DiffModel
---@param opts {title?: string}|nil
---@return number line_count
function M.render(bufnr, model, opts)
  opts = opts or {}
  M.clear(bufnr)

  local lines = {}
  local meta_list = {}

  if opts.title then
    push(lines, meta_list, opts.title, { kind = "empty" })
    push(lines, meta_list, "", { kind = "empty" })
  end

  local targets = (model and model.targets) or {}
  if #targets == 0 then
    push(lines, meta_list, "# (no targets)", { kind = "placeholder" })
    push(lines, meta_list, "", { kind = "empty" })
    push(lines, meta_list, "Add targets with :Rv add …", { kind = "placeholder" })
  end

  for ti, td in ipairs(targets) do
    local target = td.target or {}
    local tid = target.id or ("t" .. ti)
    local label = target.label or tid
    push(lines, meta_list, "# " .. label, {
      kind = "header_target",
      target_id = tid,
      target_idx = ti,
    })

    if td.status == "loading" then
      push(lines, meta_list, "", { kind = "empty", target_id = tid, target_idx = ti })
      push(lines, meta_list, "  loading…", {
        kind = "placeholder",
        target_id = tid,
        target_idx = ti,
      })
      push(lines, meta_list, "", { kind = "empty", target_id = tid, target_idx = ti })
    elseif td.status == "error" then
      push(lines, meta_list, "", { kind = "empty", target_id = tid, target_idx = ti })
      push(lines, meta_list, "  error: " .. tostring(td.error or "unknown"), {
        kind = "placeholder",
        target_id = tid,
        target_idx = ti,
      })
      push(lines, meta_list, "", { kind = "empty", target_id = tid, target_idx = ti })
    elseif not td.files or #td.files == 0 then
      push(lines, meta_list, "", { kind = "empty", target_id = tid, target_idx = ti })
      push(lines, meta_list, "  (no changes)", {
        kind = "placeholder",
        target_id = tid,
        target_idx = ti,
      })
      push(lines, meta_list, "", { kind = "empty", target_id = tid, target_idx = ti })
    else
      for fi, file in ipairs(td.files) do
        push(lines, meta_list, "", { kind = "empty", target_id = tid, target_idx = ti })
        push(lines, meta_list, "## " .. file.path, {
          kind = "header_file",
          target_id = tid,
          target_idx = ti,
          file = file.path,
          file_idx = fi,
        })

        for hi, hunk in ipairs(file.hunks or {}) do
          local hid = hunk.id or string.format("%s:%s:%d", tid, file.path, hi)
          push(lines, meta_list, hunk.header or "@@", {
            kind = "hunk_header",
            target_id = tid,
            target_idx = ti,
            file = file.path,
            file_idx = fi,
            hunk_id = hid,
            hunk_idx = hi,
            old_line = hunk.old_start,
            new_line = hunk.new_start,
          })
          for _, hl in ipairs(hunk.lines or {}) do
            local prefix = hl.type or " "
            local text = (hl.text ~= nil) and hl.text or ""
            push(lines, meta_list, prefix .. text, {
              kind = "line",
              target_id = tid,
              target_idx = ti,
              file = file.path,
              file_idx = fi,
              hunk_id = hid,
              hunk_idx = hi,
              old_line = hl.old_line,
              new_line = hl.new_line,
            })
          end
        end
      end
      push(lines, meta_list, "", { kind = "empty", target_id = tid, target_idx = ti })
    end
  end

  local bo = vim.bo[bufnr]
  bo.modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)

  local map = {}
  for i, meta in ipairs(meta_list) do
    map[i] = meta
    local line0 = i - 1
    local kind = meta.kind
    if kind == "header_target" then
      set_hl(bufnr, line0, "Title")
    elseif kind == "header_file" then
      set_hl(bufnr, line0, "Directory")
    elseif kind == "hunk_header" then
      set_hl(bufnr, line0, "DiffText")
    elseif kind == "line" then
      local text = lines[i] or ""
      local ch = text:sub(1, 1)
      if ch == "+" then
        set_hl(bufnr, line0, "DiffAdd")
      elseif ch == "-" then
        set_hl(bufnr, line0, "DiffDelete")
      end
    elseif kind == "placeholder" then
      set_hl(bufnr, line0, "Comment")
    end
    -- Store meta on an extmark for durable lookup
    vim.api.nvim_buf_set_extmark(bufnr, META_NS, line0, 0, {
      end_col = 0,
      right_gravity = false,
    })
  end
  buf_meta[bufnr] = map

  bo.modifiable = false
  bo.modified = false
  return #lines
end

M.ns = NS
M.meta_ns = META_NS

return M
