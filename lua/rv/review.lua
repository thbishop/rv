---@mod rv.review Review session orchestrator
local util = require("rv.util")
local config = require("rv.config")
local model_mod = require("rv.diff.model")
local render = require("rv.diff.render")
local expand = require("rv.diff.expand")
local tree = require("rv.diff.tree")
local keymaps = require("rv.ui.keymaps")

local M = {}

---@class rv.ReviewState
---@field targets rv.Target[]
---@field model rv.DiffModel
---@field mode "unified"|"tree"
---@field session table|nil
---@field tabpage number|nil
---@field main_bufnr number|nil
---@field preview_old number|nil
---@field preview_new number|nil
---@field loading boolean

---@type rv.ReviewState
local state = {
  targets = {},
  model = model_mod.empty(),
  mode = "unified",
  session = nil,
  tabpage = nil,
  main_bufnr = nil,
  preview_old = nil,
  preview_new = nil,
  loading = false,
}

---@return boolean
local function win_valid(win)
  return type(win) == "number" and vim.api.nvim_win_is_valid(win)
end

---@return boolean
local function buf_valid(buf)
  return type(buf) == "number" and vim.api.nvim_buf_is_valid(buf)
end

local function persist()
  local ok, session = pcall(require, "rv.session")
  if not ok or not session.current or not session.current() then
    return
  end
  local comments = {}
  local okc, comment = pcall(require, "rv.comment")
  if okc and type(comment.list) == "function" then
    comments = comment.list() or {}
  end
  if type(session.save_state) == "function" then
    pcall(session.save_state, {
      targets = state.targets,
      comments = comments,
      mode = state.mode,
    })
  end
end

---Strip unified-diff prefix (+/-/space) from a rendered buffer line.
---@param text string
---@return string
local function strip_diff_prefix(text)
  local ch = text:sub(1, 1)
  if ch == "+" or ch == "-" or ch == " " then
    return text:sub(2)
  end
  return text
end

---Map review-buffer lines → real file location via render metadata.
---@param bufnr number
---@param line1 number
---@param line2 number
---@return rv.CommentLocation
local function comment_locator(bufnr, line1, line2)
  local file, target_id
  local has_new = false
  ---@type {lnum: number, meta: rv.LineMeta, raw: string}[]
  local line_metas = {}

  for lnum = line1, line2 do
    local meta = render.get_meta(bufnr, lnum)
    local raw = (vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1]) or ""
    if meta then
      file = file or meta.file
      target_id = target_id or meta.target_id
    end
    if meta and meta.kind == "line" then
      line_metas[#line_metas + 1] = { lnum = lnum, meta = meta, raw = raw }
      if meta.new_line then
        has_new = true
      end
    end
  end

  -- Prefer new-file lines when the selection includes any; else old-side.
  local side = has_new and "new" or "old"
  local start_line, end_line
  local code_parts = {}
  for _, entry in ipairs(line_metas) do
    local fline = (side == "new") and entry.meta.new_line or entry.meta.old_line
    if fline then
      start_line = start_line or fline
      end_line = fline
      code_parts[#code_parts + 1] = strip_diff_prefix(entry.raw)
    end
  end

  -- Hunk/file header fallback when no body lines selected.
  if not start_line then
    for lnum = line1, line2 do
      local meta = render.get_meta(bufnr, lnum)
      if meta and (meta.kind == "hunk_header" or meta.kind == "header_file") then
        if meta.new_line then
          start_line, end_line, side = meta.new_line, meta.new_line, "new"
          break
        elseif meta.old_line then
          start_line, end_line, side = meta.old_line, meta.old_line, "old"
          break
        end
      end
    end
  end

  local repo, ref
  if target_id then
    local td = select(1, model_mod.find_target(state.model, target_id))
    if td then
      local t = td.target or {}
      if t.owner and t.repo then
        repo = t.owner .. "/" .. t.repo
      elseif type(t.repo) == "string" and t.repo ~= "" then
        repo = t.repo
      end
      -- Prefer readable pr#N for export; fall back to head OID/ref.
      if t.kind == "pr" and t.number then
        ref = "pr#" .. tostring(t.number)
      else
        ref = td.head or t.head
      end
    end
  end

  if not start_line then
    start_line, end_line = line1, line2
    if #code_parts == 0 then
      for lnum = line1, line2 do
        code_parts[#code_parts + 1] = (vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1]) or ""
      end
    end
  end

  return {
    file = file or vim.api.nvim_buf_get_name(bufnr),
    start_line = start_line,
    end_line = end_line or start_line,
    side = side or "new",
    repo = repo,
    ref = ref,
    target_id = target_id,
    code = table.concat(code_parts, "\n"),
  }
end

---Attach comment system to the review/detail buffer after render.
---@param bufnr number
local function wire_comments(bufnr)
  local ok, comment = pcall(require, "rv.comment")
  if not ok then
    return
  end
  if type(comment.set_review_buf) == "function" then
    comment.set_review_buf(bufnr)
  end
  if type(comment.set_locator) == "function" then
    comment.set_locator(comment_locator)
  end
  if type(comment.refresh_decorations) == "function" then
    comment.refresh_decorations()
  end
end

---@return number
local function ensure_main_buf()
  if buf_valid(state.main_bufnr) then
    return state.main_bufnr
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "rv"
  vim.bo[buf].modifiable = false
  pcall(vim.api.nvim_buf_set_name, buf, "rv://review")
  state.main_bufnr = buf
  keymaps.apply(buf)
  return buf
end

local function ensure_tab()
  if state.tabpage and vim.api.nvim_tabpage_is_valid(state.tabpage) then
    vim.api.nvim_set_current_tabpage(state.tabpage)
    return
  end
  vim.cmd("tabnew")
  state.tabpage = vim.api.nvim_get_current_tabpage()
end

local function close_preview()
  for _, win in ipairs({ state.preview_old, state.preview_new }) do
    if win_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  state.preview_old = nil
  state.preview_new = nil
end

---Render current model into the main buffer (and tree if needed).
local function re_render()
  local buf = ensure_main_buf()
  render.render(buf, state.model, { title = "rv review" })
  wire_comments(buf)
  if state.mode == "tree" then
    local tbuf = tree.render(state.model)
    keymaps.apply(tbuf, { is_tree = true })
  end
end

---@param content string|nil
---@param name string
---@return number
local function scratch_file_buf(content, name)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = true
  local lines = {}
  if content and content ~= "" then
    lines = vim.split(content, "\n", { plain = true })
    if #lines > 0 and lines[#lines] == "" then
      table.remove(lines)
    end
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  pcall(vim.api.nvim_buf_set_name, buf, name)
  local ft = vim.filetype.match({ filename = name:match("([^/]+)$") or name })
  if ft then
    vim.bo[buf].filetype = ft
  end
  return buf
end

---@param repo_path string|nil
---@param rev string|nil
---@param path string
---@return string|nil
local function show_file(repo_path, rev, path)
  if not repo_path or not rev then
    return nil
  end
  local ok, git = pcall(require, "rv.git")
  if not ok or type(git.show_file) ~= "function" then
    return nil
  end
  local ok2, content = pcall(git.show_file, repo_path, rev, path)
  if ok2 and type(content) == "string" then
    return content
  end
  return nil
end

---Open old|new vertical split for the hunk under cursor.
function M.sync_preview()
  if not buf_valid(state.main_bufnr) then
    return
  end
  local nav = require("rv.ui.nav")
  local meta = nav.meta_at_cursor(state.main_bufnr)
  if not meta or not meta.file or not meta.target_id then
    return
  end
  local td = select(1, model_mod.find_target(state.model, meta.target_id))
  if not td then
    return
  end

  local old_path = meta.file
  local file = select(1, model_mod.find_file(state.model, meta.target_id, meta.file))
  if file and file.old_path then
    old_path = file.old_path
  end

  local old_content = show_file(td.repo_path, td.base, old_path)
  local new_content = show_file(td.repo_path, td.head, meta.file)
  if not old_content and not new_content then
    return
  end

  local repo = (td.target and td.target.repo) or "repo"
  local old_name = string.format("rv://%s@%s/%s", repo, td.base or "base", old_path)
  local new_name = string.format("rv://%s@%s/%s", repo, td.head or "head", meta.file)
  local old_buf = scratch_file_buf(old_content or "", old_name)
  local new_buf = scratch_file_buf(new_content or "", new_name)

  close_preview()

  -- Open preview to the right of main review buffer
  local main_win
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(win) == state.main_bufnr then
      main_win = win
      break
    end
  end
  if not main_win then
    return
  end
  vim.api.nvim_set_current_win(main_win)
  vim.cmd("botright vsplit")
  state.preview_old = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(state.preview_old, old_buf)
  vim.cmd("belowright split")
  state.preview_new = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(state.preview_new, new_buf)

  local old_line = meta.old_line or 1
  local new_line = meta.new_line or 1
  pcall(vim.api.nvim_win_set_cursor, state.preview_old, { math.max(1, old_line), 0 })
  pcall(vim.api.nvim_win_set_cursor, state.preview_new, { math.max(1, new_line), 0 })
  vim.api.nvim_set_current_win(main_win)
end

---Open file at cursor line in a vsplit (worktree-less rv:// buffer when possible).
function M.open_file_at_cursor()
  if not buf_valid(state.main_bufnr) then
    return
  end
  local meta = require("rv.ui.nav").meta_at_cursor(state.main_bufnr)
  if not meta or not meta.file then
    util.notify("no file under cursor", vim.log.levels.WARN)
    return
  end
  local td = select(1, model_mod.find_target(state.model, meta.target_id))
  local rev = td and td.head or "HEAD"
  local repo_path = td and td.repo_path
  local content = show_file(repo_path, rev, meta.file)
  local repo = (td and td.target and td.target.repo) or "repo"
  local name = string.format("rv://%s@%s/%s", repo, rev, meta.file)
  local buf = scratch_file_buf(content or ("-- unavailable: " .. meta.file), name)
  vim.cmd("vsplit")
  vim.api.nvim_win_set_buf(0, buf)
  local lnum = meta.new_line or meta.old_line or 1
  pcall(vim.api.nvim_win_set_cursor, 0, { math.max(1, lnum), 0 })
end

function M.expand_context()
  if not buf_valid(state.main_bufnr) or not state.model then
    return
  end
  local ok = expand.expand_at_cursor(state.main_bufnr, state.model)
  if ok then
    local cursor = vim.api.nvim_win_get_cursor(0)
    re_render()
    pcall(vim.api.nvim_win_set_cursor, 0, cursor)
  else
    util.notify("could not expand context (missing git.show_file?)", vim.log.levels.WARN)
  end
end

function M.tree_select()
  if state.mode ~= "tree" then
    return
  end
  tree.sync_detail(state.main_bufnr, state.model)
end

function M.close()
  close_preview()
  tree.close()
  if state.tabpage and vim.api.nvim_tabpage_is_valid(state.tabpage) then
    local cur = vim.api.nvim_get_current_tabpage()
    if cur == state.tabpage and #vim.api.nvim_list_tabpages() > 1 then
      vim.cmd("tabclose")
    end
  end
  if buf_valid(state.main_bufnr) then
    pcall(vim.api.nvim_buf_delete, state.main_bufnr, { force = true })
  end
  state.main_bufnr = nil
  state.tabpage = nil
end

---@param td rv.TargetDiff
---@param t rv.Target
local function finish_target(td, t)
  model_mod.upsert_target(state.model, td)
  -- Keep state.targets in sync
  local found = false
  for i, existing in ipairs(state.targets) do
    if existing.id == t.id then
      state.targets[i] = t
      found = true
      break
    end
  end
  if not found then
    state.targets[#state.targets + 1] = t
  end
  vim.schedule(function()
    if buf_valid(state.main_bufnr) then
      re_render()
    end
    persist()
  end)
end

---Load a single target asynchronously (never blocks UI).
---@param t rv.Target
local function load_target_async(t)
  model_mod.upsert_target(state.model, {
    target = t,
    files = {},
    status = "loading",
  })

  vim.schedule(function()
    local function fail(err)
      finish_target({
        target = t,
        files = {},
        status = "error",
        error = err,
      }, t)
    end

    local ok_git, git = pcall(require, "rv.git")
    local ok_gh, github = pcall(require, "rv.github")

    -- Local kinds: local_branch, commit, range
    if t.kind == "local_branch" or t.kind == "commit" or t.kind == "range" then
      local cwd = t.local_path or vim.fn.getcwd()
      local base = t.base
      local head = t.head
      if t.kind == "commit" then
        base = t.head .. "^"
        head = t.head
      end
      if not ok_git then
        return fail("rv.git not available")
      end
      local diff_fn = git.local_diff or git.diff
      if type(diff_fn) ~= "function" then
        return fail("rv.git.diff unavailable")
      end
      -- Prefer async when util can wrap; git APIs may be sync — run off the hot path via schedule
      local okd, diff_text_or_files = pcall(diff_fn, cwd, base, head)
      if not okd then
        return fail(tostring(diff_text_or_files))
      end
      local files
      if type(diff_text_or_files) == "string" then
        if type(git.parse_unified_diff) == "function" then
          local okp, parsed = pcall(git.parse_unified_diff, diff_text_or_files)
          if not okp then
            return fail(tostring(parsed))
          end
          files = model_mod.normalize_files(parsed)
        else
          return fail("parse_unified_diff unavailable")
        end
      elseif type(diff_text_or_files) == "table" then
        files = model_mod.normalize_files(diff_text_or_files)
      else
        files = {}
      end
      return finish_target({
        target = t,
        files = files,
        status = "ready",
        repo_path = cwd,
        base = base,
        head = head,
      }, t)
    end

    -- Remote PR / compare
    if t.kind == "pr" or t.kind == "compare" then
      local resolved = t
      if t.kind == "pr" and ok_gh and type(github.resolve_pr_target) == "function" then
        local okr, res = pcall(github.resolve_pr_target, t)
        if not okr then
          return fail(tostring(res))
        end
        resolved = res or t
      end

      local host = resolved.host or t.host or "github.com"
      local owner = resolved.owner or t.owner
      local repo = resolved.repo or t.repo
      if not owner or not repo then
        return fail("missing owner/repo")
      end

      local repo_path
      if ok_git and type(git.ensure_repo) == "function" then
        local oke, path_or_err = pcall(git.ensure_repo, { host = host, owner = owner, repo = repo })
        if not oke then
          return fail(tostring(path_or_err))
        end
        repo_path = path_or_err
      else
        local okc, cache = pcall(require, "rv.cache")
        if okc and type(cache.ensure) == "function" then
          local path, err = cache.ensure({ host = host, owner = owner, repo = repo })
          if err then
            return fail(err)
          end
          repo_path = path
        else
          return fail("rv.git.ensure_repo / rv.cache unavailable")
        end
      end

      local meta = resolved.meta or {}
      -- Prefer OIDs from gh pr view when available (stable for shallow diffs).
      local base = meta.baseRefOid or resolved.base or t.base
      local head = meta.headRefOid or resolved.head or t.head

      if t.kind == "pr" and ok_git and type(git.fetch_pr) == "function" and t.number then
        pcall(git.fetch_pr, repo_path, t.number, {
          base_ref = meta.baseRefName,
          base_oid = meta.baseRefOid or base,
          head_oid = meta.headRefOid or head,
        })
        -- Common PR ref convention if base/head still unknown
        if not head then
          head = string.format("refs/rv/pr/%d", t.number)
        end
        if not base then
          base = meta.baseRefName or "HEAD"
        end
      elseif t.kind == "compare" and ok_git then
        -- Ensure compare endpoints exist in the shallow cache.
        if type(git.ensure_object) == "function" then
          if base then
            pcall(git.ensure_object, repo_path, base)
          end
          if head then
            pcall(git.ensure_object, repo_path, head)
          end
        end
      end

      if not ok_git or type(git.diff) ~= "function" then
        return fail("rv.git.diff unavailable")
      end
      local okd, diff_text_or_files = pcall(git.diff, repo_path, base, head, { fetch_missing = true })
      if not okd then
        return fail(tostring(diff_text_or_files))
      end
      local files
      if type(diff_text_or_files) == "string" then
        if type(git.parse_unified_diff) ~= "function" then
          return fail("parse_unified_diff unavailable")
        end
        local okp, parsed = pcall(git.parse_unified_diff, diff_text_or_files)
        if not okp then
          return fail(tostring(parsed))
        end
        files = model_mod.normalize_files(parsed)
      else
        files = model_mod.normalize_files(diff_text_or_files)
      end
      return finish_target({
        target = resolved,
        files = files,
        status = "ready",
        repo_path = repo_path,
        base = base,
        head = head,
      }, resolved)
    end

    return fail("unsupported target kind: " .. tostring(t.kind))
  end)
end

local function load_all_async()
  state.loading = true
  for _, t in ipairs(state.targets) do
    load_target_async(t)
  end
  state.loading = false
end

local function open_ui()
  ensure_tab()
  local buf = ensure_main_buf()
  close_preview()
  tree.close()

  if state.mode == "tree" then
    tree.open_layout(state.model, buf)
    local tbuf = tree.tree_bufnr()
    if tbuf then
      keymaps.apply(tbuf, { is_tree = true })
      vim.api.nvim_create_autocmd("CursorMoved", {
        buffer = tbuf,
        callback = function()
          tree.sync_detail(buf, state.model)
        end,
      })
    end
  else
    vim.api.nvim_win_set_buf(0, buf)
  end
  re_render()
end

---Open review with targets (loads diffs async).
---@param opts {session?: table, targets?: rv.Target[], mode?: string}
function M.open(opts)
  opts = opts or {}
  state.session = opts.session
  state.mode = opts.mode or config.get().mode or "unified"
  state.targets = opts.targets or {}
  state.model = model_mod.placeholders(state.targets)
  open_ui()
  persist()
  load_all_async()
end

---Test helper: open UI with a prebuilt model (no network).
---@param model rv.DiffModel
---@param opts {mode?: string}|nil
function M.open_model(model, opts)
  opts = opts or {}
  state.mode = opts.mode or "unified"
  state.model = model
  state.targets = {}
  for _, td in ipairs(model.targets or {}) do
    if td.target then
      state.targets[#state.targets + 1] = td.target
    end
  end
  model_mod.rebuild_index(state.model)
  open_ui()
end

---@param targets rv.Target[]
function M.add(targets)
  for _, t in ipairs(targets or {}) do
    local exists = false
    for _, e in ipairs(state.targets) do
      if e.id == t.id then
        exists = true
        break
      end
    end
    if not exists then
      state.targets[#state.targets + 1] = t
      load_target_async(t)
    end
  end
  if not buf_valid(state.main_bufnr) then
    state.model = model_mod.placeholders(state.targets)
    open_ui()
  else
    re_render()
  end
  persist()
end

---@param ids string[]
function M.remove(ids)
  local drop = {}
  for _, id in ipairs(ids or {}) do
    drop[id] = true
    -- also match raw / label loosely
  end
  local kept = {}
  for _, t in ipairs(state.targets) do
    if not drop[t.id] and not drop[t.raw] and not drop[t.label] then
      kept[#kept + 1] = t
    end
  end
  state.targets = kept
  model_mod.remove_targets(state.model, vim.tbl_keys(drop))
  -- Also remove by matching raw/label against target ids in model
  local remove_ids = {}
  for _, td in ipairs(state.model.targets) do
    local tid = td.target and td.target.id
    local keep = false
    for _, t in ipairs(state.targets) do
      if t.id == tid then
        keep = true
        break
      end
    end
    if tid and not keep then
      remove_ids[#remove_ids + 1] = tid
    end
  end
  if #remove_ids > 0 then
    model_mod.remove_targets(state.model, remove_ids)
  end
  re_render()
  persist()
end

---@return rv.Target[]
function M.list_targets()
  return vim.deepcopy(state.targets)
end

---@param mode "unified"|"tree"
function M.set_mode(mode)
  if mode ~= "unified" and mode ~= "tree" then
    util.notify("mode must be unified|tree", vim.log.levels.ERROR)
    return
  end
  state.mode = mode
  if buf_valid(state.main_bufnr) then
    open_ui()
  end
  persist()
end

function M.refresh()
  state.model = model_mod.placeholders(state.targets)
  re_render()
  load_all_async()
end

---@return rv.DiffModel
function M.get_model()
  return state.model
end

---@return rv.ReviewState
function M.get_state()
  return state
end

return M
