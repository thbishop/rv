---@mod rv Multi-target Neovim code review
local M = {}

local config = require("rv.config")
local session = require("rv.session")
local target = require("rv.target")
local review = require("rv.review")
local comment = require("rv.comment")

---@class rv.OpenOpts
---@field targets string[]|rv.TargetSpec[]|nil
---@field session string|nil
---@field mode "unified"|"tree"|nil

local setup_done = false

---@param opts rv.Config|nil
function M.setup(opts)
  config.setup(opts)
  if not setup_done then
    require("rv.ui.keymaps").setup()
    setup_done = true
  end
end

---Open or replace the current review session with targets.
---@param opts rv.OpenOpts|string[]|nil
function M.open(opts)
  M.setup()
  if type(opts) == "table" and opts[1] ~= nil and opts.targets == nil then
    opts = { targets = opts }
  end
  opts = opts or {}
  local sess = session.ensure(opts.session)
  local targets = target.parse_many(opts.targets or {})
  review.open({
    session = sess,
    targets = targets,
    mode = opts.mode or config.get().mode,
  })
  return sess
end

---Add targets to the active session.
---@param specs string[]|rv.TargetSpec[]|string
function M.add(specs)
  M.setup()
  if type(specs) == "string" then
    specs = { specs }
  end
  local targets = target.parse_many(specs)
  review.add(targets)
end

---Remove targets by id or raw spec string.
---@param ids string[]|string
function M.remove(ids)
  M.setup()
  if type(ids) == "string" then
    ids = { ids }
  end
  review.remove(ids)
end

---@return rv.Target[]
function M.list_targets()
  return review.list_targets()
end

---Comment API surface for agents / commands.
M.comments = {
  add_visual = function()
    return comment.add_visual()
  end,
  list = function()
    return comment.list()
  end,
  edit = function(id)
    return comment.edit(id)
  end,
  remove = function(id)
    return comment.remove(id)
  end,
  clear = function()
    return comment.clear()
  end,
  yank = function()
    return comment.yank_markdown()
  end,
  export_markdown = function()
    return comment.to_markdown()
  end,
}

function M.mode(mode)
  review.set_mode(mode)
end

function M.refresh()
  review.refresh()
end

return M
