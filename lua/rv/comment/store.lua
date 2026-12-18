local util = require("rv.util")

local M = {}

---@type rv.Comment[]
local comments = {}

---@return rv.Comment[]
function M.all()
  return comments
end

---@param list rv.Comment[]
function M.set(list)
  comments = list or {}
end

---@param id string
---@return rv.Comment|nil, integer|nil
function M.get(id)
  for i, c in ipairs(comments) do
    if c.id == id then
      return c, i
    end
  end
  return nil, nil
end

---@param comment rv.Comment
---@return rv.Comment
function M.upsert(comment)
  local existing, idx = M.get(comment.id)
  if existing and idx then
    comments[idx] = comment
  else
    table.insert(comments, comment)
  end
  return comment
end

---@param id string
---@return boolean
function M.remove(id)
  local _, idx = M.get(id)
  if not idx then
    return false
  end
  table.remove(comments, idx)
  return true
end

function M.clear()
  comments = {}
end

---@return integer
function M.count()
  return #comments
end

---Persist comments into session state when available.
function M.persist()
  local ok, session = pcall(require, "rv.session")
  if not ok or not session then
    return
  end
  if not session.current or not session.current() then
    return
  end
  local state = nil
  if session.load_state then
    state = session.load_state()
  end
  state = state or {}
  state.comments = vim.deepcopy(comments)
  if session.save_state then
    pcall(session.save_state, state)
  end
end

---Load comments from session state when available.
function M.load_from_session()
  local ok, session = pcall(require, "rv.session")
  if not ok or not session or not session.load_state then
    return
  end
  local state = session.load_state()
  if state and type(state.comments) == "table" then
    comments = state.comments
  end
end

---@return string
function M.new_id()
  return util.uuid_short()
end

return M
