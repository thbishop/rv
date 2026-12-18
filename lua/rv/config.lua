local M = {}

---@class rv.Config
---@field mode "unified"|"tree"
---@field session_persist boolean
---@field keymaps boolean|table
---@field comment rv.CommentConfig
---@field cache rv.CacheConfig
---@field diff rv.DiffConfig

---@class rv.CommentConfig
---@field float_width number
---@field float_height number
---@field sign_text string
---@field virtual_text boolean
---@field virt_prefix string
---@field wrap_at number

---@class rv.CacheConfig
---@field shallow_depth number
---@field fetch_ttl_seconds number

---@class rv.DiffConfig
---@field context_lines number
---@field expand_lines number
---@field split boolean open Diffview-style old|new side-by-side for a selected file

local defaults = {
  mode = "unified",
  session_persist = true,
  keymaps = true,
  comment = {
    float_width = 72,
    float_height = 8,
    sign_text = ">>",
    virtual_text = true,
    virt_prefix = "  > ",
    wrap_at = 80,
  },
  cache = {
    shallow_depth = 50,
    fetch_ttl_seconds = 300,
  },
  diff = {
    context_lines = 3,
    expand_lines = 10,
    split = true,
  },
}

---@type rv.Config
local current = vim.deepcopy(defaults)

---@param opts rv.Config|nil
function M.setup(opts)
  current = vim.tbl_deep_extend("force", defaults, opts or {})
end

---@return rv.Config
function M.get()
  return current
end

function M.defaults()
  return vim.deepcopy(defaults)
end

return M
