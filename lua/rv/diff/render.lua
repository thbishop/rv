---@mod rv.diff.render Unified review buffer rendering
local M = {}

local NS = vim.api.nvim_create_namespace("rv_diff")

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

---O(1) reverse index: index[target_id][file][side][file_line] = buf_lnum
---@type table<number, table<string, table<string, {new: table<number, number>, old: table<number, number>}>>>
local buf_index = {}

---@type table<number, table<string, number>>
local buf_hunk_index = {}

---@type table<number, table<string, table<string, number>>>
local buf_file_index = {}

---@type table<number, table<string, number>>
local buf_target_index = {}

---@type table<number, boolean>
local cleanup_registered = {}

local cleanup_augroup ---@type number|nil

---Cached hlexists results (never call vim.fn.hlexists per line).
---@type table<string, boolean>
local hl_cache = {}

local function hl_exists(name)
  local cached = hl_cache[name]
  if cached ~= nil then
    return cached
  end
  local exists = vim.fn.hlexists(name) == 1
  hl_cache[name] = exists
  return exists
end

---@param bufnr number
local function drop_buf_state(bufnr)
  buf_meta[bufnr] = nil
  buf_index[bufnr] = nil
  buf_hunk_index[bufnr] = nil
  buf_file_index[bufnr] = nil
  buf_target_index[bufnr] = nil
  cleanup_registered[bufnr] = nil
end

---Register BufWipeout/BufDelete cleanup once per buffer.
---@param bufnr number
local function ensure_buf_cleanup(bufnr)
  if cleanup_registered[bufnr] then
    return
  end
  cleanup_registered[bufnr] = true
  if not cleanup_augroup then
    cleanup_augroup = vim.api.nvim_create_augroup("rv_diff_render_cleanup", { clear = true })
  end
  vim.api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
    group = cleanup_augroup,
    buffer = bufnr,
    once = true,
    callback = function(args)
      drop_buf_state(args.buf)
    end,
  })
end

---@param bufnr number
---@param line0 number
---@param end_col number
---@param hl string|nil
local function set_hl(bufnr, line0, end_col, hl)
  if not hl or not hl_exists(hl) then
    return
  end
  vim.api.nvim_buf_set_extmark(bufnr, NS, line0, 0, {
    end_row = line0,
    end_col = end_col,
    hl_group = hl,
  })
end

---@param bufnr number
function M.clear(bufnr)
  vim.api.nvim_buf_clear_namespace(bufnr, NS, 0, -1)
  buf_meta[bufnr] = nil
  buf_index[bufnr] = nil
  buf_hunk_index[bufnr] = nil
  buf_file_index[bufnr] = nil
  buf_target_index[bufnr] = nil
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

---O(1) lookup: file line → review buffer line.
---@param bufnr number
---@param opts {target_id?: string, file: string, side?: "new"|"old", line: number}
---@return number|nil buf_lnum
function M.lookup_line(bufnr, opts)
  opts = opts or {}
  local index = buf_index[bufnr]
  if not index then
    return nil
  end
  local file = opts.file
  local line = opts.line
  if not file or line == nil then
    return nil
  end
  local side = opts.side == "old" and "old" or "new"

  if opts.target_id then
    local by_file = index[opts.target_id] and index[opts.target_id][file]
    return by_file and by_file[side] and by_file[side][line] or nil
  end

  -- No target_id: first match across targets.
  for _, by_files in pairs(index) do
    local by_file = by_files[file]
    local lnum = by_file and by_file[side] and by_file[side][line]
    if lnum then
      return lnum
    end
  end
  return nil
end

---Find first buffer line for a hunk id (1-based).
---@param bufnr number
---@param hunk_id string
---@return number|nil
function M.find_hunk_line(bufnr, hunk_id)
  local indexed = buf_hunk_index[bufnr]
  if indexed and indexed[hunk_id] then
    return indexed[hunk_id]
  end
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
  local indexed = buf_file_index[bufnr] and buf_file_index[bufnr][target_id]
  if indexed then
    if path then
      return indexed[path]
    end
    local best = nil
    for _, lnum in pairs(indexed) do
      if not best or lnum < best then
        best = lnum
      end
    end
    return best
  end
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
  local indexed = buf_target_index[bufnr]
  if indexed and indexed[target_id] then
    return indexed[target_id]
  end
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
  -- Fast path: single line (no split)
  if not text:find("\n", 1, true) then
    if text:sub(-1) == "\r" then
      text = text:sub(1, -2)
    end
    lines[#lines + 1] = text
    meta_list[#meta_list + 1] = meta
    return
  end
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
  ensure_buf_cleanup(bufnr)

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
  local index = {}
  local hunk_first = {}
  local file_first = {}
  local target_first = {}

  for i, meta in ipairs(meta_list) do
    map[i] = meta
    local line0 = i - 1
    local line_text = lines[i] or ""
    local end_col = #line_text
    local kind = meta.kind
    if kind == "header_target" then
      set_hl(bufnr, line0, end_col, "Title")
    elseif kind == "header_file" then
      set_hl(bufnr, line0, end_col, "Directory")
    elseif kind == "hunk_header" then
      set_hl(bufnr, line0, end_col, "DiffText")
    elseif kind == "line" then
      local ch = line_text:sub(1, 1)
      if ch == "+" then
        set_hl(bufnr, line0, end_col, "DiffAdd")
      elseif ch == "-" then
        set_hl(bufnr, line0, end_col, "DiffDelete")
      end
    elseif kind == "placeholder" then
      set_hl(bufnr, line0, end_col, "Comment")
    end

    -- Reverse index for file-line → buffer-line lookup
    if kind == "line" and meta.target_id and meta.file then
      local by_tid = index[meta.target_id]
      if not by_tid then
        by_tid = {}
        index[meta.target_id] = by_tid
      end
      local by_file = by_tid[meta.file]
      if not by_file then
        by_file = { new = {}, old = {} }
        by_tid[meta.file] = by_file
      end
      if meta.new_line then
        by_file.new[meta.new_line] = i
      end
      if meta.old_line then
        by_file.old[meta.old_line] = i
      end
    end

    -- Secondary indexes for nav helpers
    if meta.hunk_id and not hunk_first[meta.hunk_id] and (kind == "hunk_header" or kind == "line") then
      hunk_first[meta.hunk_id] = i
    end
    if kind == "header_file" and meta.target_id and meta.file then
      local t = file_first[meta.target_id]
      if not t then
        t = {}
        file_first[meta.target_id] = t
      end
      if not t[meta.file] then
        t[meta.file] = i
      end
    end
    if kind == "header_target" and meta.target_id and not target_first[meta.target_id] then
      target_first[meta.target_id] = i
    end
  end

  buf_meta[bufnr] = map
  buf_index[bufnr] = index
  buf_hunk_index[bufnr] = hunk_first
  buf_file_index[bufnr] = file_first
  buf_target_index[bufnr] = target_first

  bo.modifiable = false
  bo.modified = false
  return #lines
end

M.ns = NS

return M
