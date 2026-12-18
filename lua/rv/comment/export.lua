local M = {}

---@param file string|nil
---@return string
local function fence_lang(file)
  if not file or file == "" then
    return ""
  end
  local ext = file:match("%.([%w]+)$")
  if not ext then
    return ""
  end
  local map = {
    lua = "lua",
    py = "python",
    rs = "rust",
    go = "go",
    ts = "typescript",
    tsx = "tsx",
    js = "javascript",
    jsx = "jsx",
    c = "c",
    h = "c",
    cpp = "cpp",
    cc = "cpp",
    hpp = "cpp",
    md = "markdown",
    sh = "bash",
    bash = "bash",
    zsh = "zsh",
    vim = "vim",
    json = "json",
    yaml = "yaml",
    yml = "yaml",
    toml = "toml",
  }
  return map[ext] or ext
end

---@param value string|nil
---@return string
local function field(value)
  if not value or value == "" then
    return "(none)"
  end
  return value
end

---Human/agent-scannable heading: index, file:lines, optional repo @ ref.
---@param i integer
---@param c rv.Comment
---@return string
local function comment_heading(i, c)
  local file = field(c.file)
  local lines = string.format("%d-%d", c.start_line or 0, c.end_line or 0)
  local loc = string.format("%s:%s", file, lines)
  local repo = c.repo
  local ref = c.ref
  if repo and repo ~= "" and ref and ref ~= "" then
    return string.format("## %d. %s (%s @ %s)", i, loc, repo, ref)
  elseif repo and repo ~= "" then
    return string.format("## %d. %s (%s)", i, loc, repo)
  elseif ref and ref ~= "" then
    return string.format("## %d. %s (@ %s)", i, loc, ref)
  end
  return string.format("## %d. %s", i, loc)
end

---Format comments as markdown for clipboard / agents.
---@param comments rv.Comment[]
---@return string
function M.to_markdown(comments)
  local parts = { "# rv review comments", "" }
  for i, c in ipairs(comments or {}) do
    local lang = fence_lang(c.file)
    local code = c.code or ""
    local body = c.body or ""
    table.insert(parts, comment_heading(i, c))
    table.insert(parts, "")
    table.insert(parts, "- repo: " .. field(c.repo))
    table.insert(parts, "- ref: " .. field(c.ref))
    table.insert(parts, "- file: " .. field(c.file))
    table.insert(parts, string.format("- lines: %d-%d", c.start_line or 0, c.end_line or 0))
    table.insert(parts, "")
    table.insert(parts, "### code")
    table.insert(parts, "```" .. lang)
    table.insert(parts, code)
    table.insert(parts, "```")
    table.insert(parts, "")
    table.insert(parts, "### comment")
    table.insert(parts, body)
    table.insert(parts, "")
    table.insert(parts, "---")
    table.insert(parts, "")
  end
  -- trim trailing blank
  while #parts > 0 and parts[#parts] == "" do
    table.remove(parts)
  end
  return table.concat(parts, "\n") .. "\n"
end

return M
