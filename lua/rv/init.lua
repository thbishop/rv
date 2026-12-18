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
---@field cwd string|nil agent/worktree path for local targets (unpushed commits)
---@field local_path string|nil alias for cwd

local setup_done = false

---@param opts rv.Config|nil
function M.setup(opts)
  config.setup(opts)
  if not setup_done then
    require("rv.ui.keymaps").setup()
    setup_done = true
  end
end

---@param opts rv.OpenOpts
---@return string|nil
local function opts_local_path(opts)
  if type(opts.local_path) == "string" and opts.local_path ~= "" then
    return opts.local_path
  end
  if type(opts.cwd) == "string" and opts.cwd ~= "" then
    return opts.cwd
  end
  return nil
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
  local local_path = opts_local_path(opts)
  local targets = target.parse_many(opts.targets or {}, { local_path = local_path })
  review.open({
    session = sess,
    targets = targets,
    mode = opts.mode or config.get().mode,
  })
  return sess
end

---Add targets to the active session.
---Accepts a list of specs, a single string, or opts like open (`cwd` / `local_path` + `targets`).
---@param specs string[]|rv.TargetSpec[]|string|rv.OpenOpts
function M.add(specs)
  M.setup()
  local local_path
  if type(specs) == "string" then
    specs = { specs }
  elseif type(specs) == "table" and (specs.targets ~= nil or specs.cwd ~= nil or specs.local_path ~= nil) and specs[1] == nil then
    local_path = opts_local_path(specs)
    specs = specs.targets or {}
  end
  local targets = target.parse_many(specs, { local_path = local_path })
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
  edit_under_cursor = function()
    return comment.edit_under_cursor()
  end,
  list_ui = function()
    return comment.open_list()
  end,
  next = function()
    return comment.next()
  end,
  prev = function()
    return comment.prev()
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

---@param mode "unified"|"tree"|"toggle"|nil
function M.mode(mode)
  if mode == nil or mode == "toggle" then
    return review.toggle_mode()
  end
  review.set_mode(mode)
end

function M.refresh()
  review.refresh()
end

return M
