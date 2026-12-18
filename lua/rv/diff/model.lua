---@mod rv.diff.model Flat hunk index across review targets
local util = require("rv.util")

local M = {}

---@class rv.HunkLine
---@field type " "|"+"|"-"
---@field text string
---@field old_line number|nil
---@field new_line number|nil

---@class rv.Hunk
---@field id string
---@field header string
---@field old_start number
---@field old_count number
---@field new_start number
---@field new_count number
---@field lines rv.HunkLine[]

---@class rv.FileDiff
---@field path string
---@field old_path string|nil
---@field status string|nil
---@field hunks rv.Hunk[]

---@class rv.TargetDiff
---@field target rv.Target
---@field files rv.FileDiff[]
---@field status "loading"|"ready"|"error"
---@field error string|nil
---@field repo_path string|nil
---@field base string|nil
---@field head string|nil

---@class rv.IndexedFile
---@field target_id string
---@field target_idx number
---@field file_idx number
---@field path string
---@field label string
---@field status string|nil
---@field hunk_count number

---@class rv.IndexedHunk
---@field id string
---@field target_id string
---@field target_idx number
---@field file_idx number
---@field hunk_idx number
---@field path string
---@field label string
---@field hunk rv.Hunk

---@class rv.DiffModel
---@field targets rv.TargetDiff[]
---@field files rv.IndexedFile[]
---@field hunks rv.IndexedHunk[]

---@param hunk rv.Hunk
---@param seed string
---@return string
local function ensure_hunk_id(hunk, seed)
  if hunk.id and hunk.id ~= "" then
    return hunk.id
  end
  hunk.id = seed .. ":" .. util.uuid_short()
  return hunk.id
end

---Rebuild flat file/hunk indexes from target diffs.
---@param model rv.DiffModel
function M.rebuild_index(model)
  model.files = {}
  model.hunks = {}
  for ti, td in ipairs(model.targets or {}) do
    local target = td.target or {}
    local tid = target.id or ("t" .. ti)
    local tlabel = target.label or tid
    for fi, file in ipairs(td.files or {}) do
      model.files[#model.files + 1] = {
        target_id = tid,
        target_idx = ti,
        file_idx = fi,
        path = file.path,
        label = tlabel,
        status = file.status or td.status,
        hunk_count = #(file.hunks or {}),
      }
      for hi, hunk in ipairs(file.hunks or {}) do
        local id = ensure_hunk_id(hunk, string.format("%s:%s:%d", tid, file.path, hi))
        model.hunks[#model.hunks + 1] = {
          id = id,
          target_id = tid,
          target_idx = ti,
          file_idx = fi,
          hunk_idx = hi,
          path = file.path,
          label = tlabel,
          hunk = hunk,
        }
      end
    end
  end
end

---Build a model from target diffs (already loaded or placeholders).
---@param target_diffs rv.TargetDiff[]|nil
---@return rv.DiffModel
function M.build(target_diffs)
  local model = {
    targets = target_diffs or {},
    files = {},
    hunks = {},
  }
  M.rebuild_index(model)
  return model
end

---@return rv.DiffModel
function M.empty()
  return M.build({})
end

---Create loading placeholders for targets.
---@param targets rv.Target[]
---@return rv.DiffModel
function M.placeholders(targets)
  local diffs = {}
  for _, t in ipairs(targets or {}) do
    diffs[#diffs + 1] = {
      target = t,
      files = {},
      status = "loading",
      error = nil,
    }
  end
  return M.build(diffs)
end

---@param model rv.DiffModel
---@param target_id string
---@return rv.TargetDiff|nil, number|nil
function M.find_target(model, target_id)
  for i, td in ipairs(model.targets or {}) do
    if td.target and td.target.id == target_id then
      return td, i
    end
  end
  return nil, nil
end

---@param model rv.DiffModel
---@param hunk_id string
---@return rv.IndexedHunk|nil, number|nil
function M.find_hunk(model, hunk_id)
  for i, h in ipairs(model.hunks or {}) do
    if h.id == hunk_id then
      return h, i
    end
  end
  return nil, nil
end

---@param model rv.DiffModel
---@param target_id string
---@param path string
---@return rv.FileDiff|nil, rv.TargetDiff|nil
function M.find_file(model, target_id, path)
  local td = M.find_target(model, target_id)
  if not td then
    return nil, nil
  end
  for _, file in ipairs(td.files or {}) do
    if file.path == path then
      return file, td
    end
  end
  return nil, td
end

---Replace or insert a target diff and rebuild indexes.
---@param model rv.DiffModel
---@param td rv.TargetDiff
function M.upsert_target(model, td)
  local _, idx = M.find_target(model, td.target.id)
  if idx then
    model.targets[idx] = td
  else
    model.targets[#model.targets + 1] = td
  end
  M.rebuild_index(model)
end

---Remove targets by id and rebuild.
---@param model rv.DiffModel
---@param ids string[]
function M.remove_targets(model, ids)
  local drop = {}
  for _, id in ipairs(ids or {}) do
    drop[id] = true
  end
  local kept = {}
  for _, td in ipairs(model.targets or {}) do
    local tid = td.target and td.target.id
    if not (tid and drop[tid]) then
      kept[#kept + 1] = td
    end
  end
  model.targets = kept
  M.rebuild_index(model)
end

---Normalize parse_unified_diff output into FileDiff[] with line numbers.
---@param files table[]|nil
---@return rv.FileDiff[]
function M.normalize_files(files)
  local out = {}
  for _, f in ipairs(files or {}) do
    local path = f.path or f.new_path or f.filename or f.file
    if not path and f.old_path then
      path = f.old_path
    end
    path = path or "?"
    local hunks = {}
    for hi, h in ipairs(f.hunks or {}) do
      local old_line = h.old_start or 0
      local new_line = h.new_start or 0
      local lines = {}
      for _, raw in ipairs(h.lines or {}) do
        local typ, text
        local numbered = false
        if type(raw) == "table" then
          typ = raw.type or raw.kind or " "
          text = raw.text or raw.line or ""
          -- Preserve pre-numbered entries; do not +1 again.
          if raw.old_line ~= nil or raw.new_line ~= nil then
            lines[#lines + 1] = {
              type = typ,
              text = text,
              old_line = raw.old_line,
              new_line = raw.new_line,
            }
            if typ == " " then
              if raw.old_line ~= nil then
                old_line = raw.old_line + 1
              end
              if raw.new_line ~= nil then
                new_line = raw.new_line + 1
              end
            elseif typ == "-" and raw.old_line ~= nil then
              old_line = raw.old_line + 1
            elseif typ == "+" and raw.new_line ~= nil then
              new_line = raw.new_line + 1
            end
            numbered = true
          end
        else
          local s = tostring(raw)
          typ = s:sub(1, 1)
          if typ == "\\" then
            -- "\ No newline at end of file" — not a numbered hunk line
            lines[#lines + 1] = { type = "\\", text = s:sub(2) }
            numbered = true
          elseif typ ~= "+" and typ ~= "-" and typ ~= " " then
            typ = " "
            text = s
          else
            text = s:sub(2)
          end
        end

        if not numbered then
          if typ == "\\" then
            lines[#lines + 1] = { type = "\\", text = text }
          else
            -- Assign current line numbers, then advance (first line of
            -- @@ -1,3 +1,4 @@ gets 1, not 2).
            local entry = { type = typ, text = text }
            if typ == " " then
              entry.old_line = old_line
              entry.new_line = new_line
              old_line = old_line + 1
              new_line = new_line + 1
            elseif typ == "-" then
              entry.old_line = old_line
              old_line = old_line + 1
            elseif typ == "+" then
              entry.new_line = new_line
              new_line = new_line + 1
            end
            lines[#lines + 1] = entry
          end
        end
      end
      local header = h.header
      if not header or header == "" then
        header = string.format(
          "@@ -%d,%d +%d,%d @@",
          h.old_start or 0,
          h.old_count or 0,
          h.new_start or 0,
          h.new_count or 0
        )
      end
      hunks[#hunks + 1] = {
        id = h.id,
        header = header,
        old_start = h.old_start or 0,
        old_count = h.old_count or 0,
        new_start = h.new_start or 0,
        new_count = h.new_count or 0,
        lines = lines,
      }
      ensure_hunk_id(hunks[#hunks], path .. ":" .. hi)
    end
    out[#out + 1] = {
      path = path,
      old_path = f.old_path,
      status = f.status,
      hunks = hunks,
    }
  end
  return out
end

return M
