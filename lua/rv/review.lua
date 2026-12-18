---@mod rv.review Review session orchestrator
local util = require("rv.util")
local config = require("rv.config")
local model_mod = require("rv.diff.model")
local render = require("rv.diff.render")
local expand = require("rv.diff.expand")
local tree = require("rv.diff.tree")
local split = require("rv.diff.split")
local keymaps = require("rv.ui.keymaps")

local M = {}

---@class rv.ReviewState
---@field targets rv.Target[]
---@field model rv.DiffModel
---@field mode "unified"|"tree"
---@field session table|nil
---@field tabpage number|nil
---@field main_bufnr number|nil
---@field loading boolean

---@type rv.ReviewState
local state = {
  targets = {},
  model = model_mod.empty(),
  mode = "unified",
  session = nil,
  tabpage = nil,
  main_bufnr = nil,
  loading = false,
}

---Last side-by-side location (main may be hidden while split is open).
---@type {target_id: string, path: string, old_line: number, new_line: number}|nil
local last_split = nil

---Generation token for async loads. Bumped on open/refresh so stale finishes no-op.
local load_gen = 0

---@return number
local function bump_load_gen()
  load_gen = load_gen + 1
  return load_gen
end

---@param target_id string|nil
---@return boolean
local function target_in_state(target_id)
  if not target_id then
    return false
  end
  for _, existing in ipairs(state.targets) do
    if existing.id == target_id then
      return true
    end
  end
  return false
end

---Load comments from the current session before any persist (avoids wipe on reopen).
local function load_comments_from_session()
  local okc, comment = pcall(require, "rv.comment")
  if okc and type(comment.load_from_session) == "function" then
    pcall(comment.load_from_session)
  end
end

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
---Stops at the first file/target boundary so multi-file selections stay scoped.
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
      if not file and not target_id then
        file = meta.file
        target_id = meta.target_id
      elseif (meta.file and file and meta.file ~= file)
        or (meta.target_id and target_id and meta.target_id ~= target_id)
      then
        break
      end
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

---@param opts {restore?: boolean}|nil
local function close_preview(opts)
  split.close(opts)
end

---@return number|nil
local function find_main_win()
  if not buf_valid(state.main_bufnr) then
    return nil
  end
  local tab = state.tabpage
  local wins = (tab and vim.api.nvim_tabpage_is_valid(tab)) and vim.api.nvim_tabpage_list_wins(tab)
    or vim.api.nvim_tabpage_list_wins(0)
  for _, win in ipairs(wins) do
    if vim.api.nvim_win_get_buf(win) == state.main_bufnr then
      return win
    end
  end
  return nil
end

---@return number|nil
local function tree_win_if_open()
  if state.mode ~= "tree" then
    return nil
  end
  local ts = tree.state()
  if ts and ts.win_tree and win_valid(ts.win_tree) then
    return ts.win_tree
  end
  return nil
end

---First hunk start lines for a file, or 1/1.
---@param target_id string
---@param path string
---@return number old_line, number new_line
local function first_hunk_lines(target_id, path)
  local file = select(1, model_mod.find_file(state.model, target_id, path))
  if file and file.hunks and file.hunks[1] then
    local h = file.hunks[1]
    return h.old_start or 1, h.new_start or 1
  end
  return 1, 1
end

---Render current model into the main buffer (and tree if needed).
---@param opts {restore_cursor?: boolean}|nil
local function re_render(opts)
  opts = opts or {}
  local cursor, cursor_win
  if opts.restore_cursor then
    local win = vim.api.nvim_get_current_win()
    if buf_valid(state.main_bufnr) and vim.api.nvim_win_get_buf(win) == state.main_bufnr then
      cursor = vim.api.nvim_win_get_cursor(win)
      cursor_win = win
    end
  end

  local buf = ensure_main_buf()
  render.render(buf, state.model, { title = "rv review" })
  wire_comments(buf)
  if state.mode == "tree" then
    local tbuf = tree.render(state.model)
    keymaps.apply(tbuf, { is_tree = true })
  end

  if cursor and cursor_win and win_valid(cursor_win) then
    local line_count = vim.api.nvim_buf_line_count(buf)
    local row = math.min(cursor[1], math.max(1, line_count))
    pcall(vim.api.nvim_win_set_cursor, cursor_win, { row, cursor[2] })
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

---@param repo_path string
---@param rev string
---@return boolean
local function rev_is_worktree_head(repo_path, rev)
  local head_out, _, head_code = util.system({ "git", "rev-parse", "HEAD" }, { cwd = repo_path })
  if head_code ~= 0 then
    return false
  end
  local rev_out, _, rev_code = util.system({ "git", "rev-parse", rev }, { cwd = repo_path })
  if rev_code ~= 0 then
    return false
  end
  return util.trim(head_out) == util.trim(rev_out)
end

---@param repo_path string
---@param path string
---@return string|nil
local function read_worktree_file(repo_path, path)
  local full = util.join_path(repo_path, path)
  if vim.fn.filereadable(full) ~= 1 then
    return nil
  end
  local lines = vim.fn.readfile(full)
  if type(lines) ~= "table" then
    return nil
  end
  return table.concat(lines, "\n")
end

---@param repo_path string|nil
---@param rev string|nil
---@param path string
---@param opts {prefer_worktree?: boolean}|nil
---@return string|nil
local function show_file(repo_path, rev, path, opts)
  if not repo_path or not rev then
    return nil
  end
  opts = opts or {}
  if opts.prefer_worktree and rev_is_worktree_head(repo_path, rev) then
    local disk = read_worktree_file(repo_path, path)
    if disk ~= nil then
      return disk
    end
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

---Build scratch old/new buffers and open Diffview-style split.
---@param opts {
---  target_id: string,
---  path: string,
---  old_path?: string,
---  old_line?: number,
---  new_line?: number,
---}
---@return boolean
local function open_file_split(opts)
  local cfg = config.get()
  if cfg.diff and cfg.diff.split == false then
    return false
  end

  local td = select(1, model_mod.find_target(state.model, opts.target_id))
  if not td then
    return false
  end

  local path = opts.path
  local old_path = opts.old_path or path
  local file = select(1, model_mod.find_file(state.model, opts.target_id, path))
  if file and file.old_path then
    old_path = file.old_path
  end

  local old_content = show_file(td.repo_path, td.base, old_path)
  local new_content = show_file(td.repo_path, td.head, path, { prefer_worktree = true })
  if not old_content and not new_content then
    return false
  end

  local repo = (td.target and td.target.repo) or "repo"
  local base = td.base or "base"
  local head = td.head or "head"
  local old_name = string.format("rv://%s@%s/%s", repo, base, old_path)
  local new_name = string.format("rv://%s@%s/%s", repo, head, path)
  local old_buf = scratch_file_buf(old_content or "", old_name)
  local new_buf = scratch_file_buf(new_content or "", new_name)

  local main_win = find_main_win()
  if not main_win and not tree_win_if_open() then
    -- Split may already be open (main hidden); use current win as anchor.
    main_win = vim.api.nvim_get_current_win()
  end

  split.open({
    old_buf = old_buf,
    new_buf = new_buf,
    old_line = opts.old_line or 1,
    new_line = opts.new_line or 1,
    main_win = main_win,
    tree_win = tree_win_if_open(),
    restore_bufnr = state.main_bufnr,
    old_label = string.format("OLD @ %s", base),
    new_label = string.format("NEW @ %s", head),
    on_buf = function(bufnr)
      keymaps.apply_split(bufnr)
    end,
  })
  return true
end

---Open / sync Diffview-style old|new split for the hunk under cursor.
function M.sync_preview()
  return M.open_split_at_cursor()
end

---Always open/replace side-by-side split for the file under cursor.
---@return boolean
function M.open_split_at_cursor()
  if not buf_valid(state.main_bufnr) then
    return false
  end
  local cfg = config.get()
  if cfg.diff and cfg.diff.split == false then
    M.open_file_at_cursor()
    return false
  end

  local lnum
  local cur_buf = vim.api.nvim_get_current_buf()
  if cur_buf == state.main_bufnr then
    lnum = vim.api.nvim_win_get_cursor(0)[1]
  else
    local main_win = find_main_win()
    if main_win then
      lnum = vim.api.nvim_win_get_cursor(main_win)[1]
    elseif last_split then
      -- Main hidden under full-tab split: refresh last location.
      return open_file_split(last_split)
    else
      return false
    end
  end

  local meta = render.get_meta(state.main_bufnr, lnum)
  if not meta or not meta.file or not meta.target_id then
    return false
  end

  local old_line = meta.old_line
  local new_line = meta.new_line
  if not old_line and not new_line then
    old_line, new_line = first_hunk_lines(meta.target_id, meta.file)
  end

  last_split = {
    target_id = meta.target_id,
    path = meta.file,
    old_line = old_line or 1,
    new_line = new_line or 1,
  }
  return open_file_split(last_split)
end

---Open split for a specific file (tree select / API).
---@param target_id string
---@param path string
---@param opts {old_line?: number, new_line?: number}|nil
---@return boolean
function M.open_split_for_file(target_id, path, opts)
  opts = opts or {}
  local old_line, new_line = opts.old_line, opts.new_line
  if not old_line and not new_line then
    old_line, new_line = first_hunk_lines(target_id, path)
  end
  last_split = {
    target_id = target_id,
    path = path,
    old_line = old_line or 1,
    new_line = new_line or 1,
  }
  return open_file_split(last_split)
end

---Close side-by-side split and return to unified/tree detail.
function M.close_split()
  close_preview({ restore = true })
  if state.mode == "tree" then
    local ts = tree.state()
    local main_win = find_main_win()
    if ts and main_win then
      ts.win_detail = main_win
    end
  end
end

---Open file at cursor line in a vsplit (legacy single-pane; used when diff.split=false).
---Prefers the real worktree file when head is the worktree revision; else git show.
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
  local lnum = meta.new_line or meta.old_line or 1

  if repo_path and rev and rev_is_worktree_head(repo_path, rev) then
    local full = util.join_path(repo_path, meta.file)
    if vim.fn.filereadable(full) == 1 then
      vim.cmd("vsplit " .. vim.fn.fnameescape(full))
      pcall(vim.api.nvim_win_set_cursor, 0, { math.max(1, lnum), 0 })
      return
    end
  end

  local content = show_file(repo_path, rev, meta.file)
  local repo = (td and td.target and td.target.repo) or "repo"
  local name = string.format("rv://%s@%s/%s", repo, rev, meta.file)
  local buf = scratch_file_buf(content or ("-- unavailable: " .. meta.file), name)
  vim.cmd("vsplit")
  vim.api.nvim_win_set_buf(0, buf)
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
  local entry = tree.entry_at_cursor()
  if entry and entry.kind == "file" and entry.path and entry.target_id then
    -- Jump unified detail to the file, then open side-by-side split.
    tree.sync_detail(state.main_bufnr, state.model)
    M.open_split_for_file(entry.target_id, entry.path)
    return
  end
  tree.sync_detail(state.main_bufnr, state.model)
end

function M.close()
  close_preview({ restore = false })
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
---@param gen number|nil load generation; nil skips gen check (tests)
local function finish_target(td, t, gen)
  if gen ~= nil and gen ~= load_gen then
    return
  end
  local tid = t and t.id
  if not target_in_state(tid) then
    -- Never re-append a removed target.
    return
  end
  model_mod.upsert_target(state.model, td)
  -- Keep state.targets entry updated (membership already confirmed).
  for i, existing in ipairs(state.targets) do
    if existing.id == tid then
      state.targets[i] = t
      break
    end
  end
  vim.schedule(function()
    if buf_valid(state.main_bufnr) then
      re_render({ restore_cursor = true })
    end
    persist()
  end)
end

---Normalize parsed/table diff output; always pcall so errors become fail().
---@param git table
---@param diff_text_or_files string|table|nil
---@return rv.FileDiff[]|nil, string|nil err
local function files_from_diff(git, diff_text_or_files)
  if type(diff_text_or_files) == "string" then
    if type(git.parse_unified_diff) ~= "function" then
      return nil, "parse_unified_diff unavailable"
    end
    local okp, parsed = pcall(git.parse_unified_diff, diff_text_or_files)
    if not okp then
      return nil, tostring(parsed)
    end
    local okn, files = pcall(model_mod.normalize_files, parsed)
    if not okn then
      return nil, tostring(files)
    end
    return files
  elseif type(diff_text_or_files) == "table" then
    local okn, files = pcall(model_mod.normalize_files, diff_text_or_files)
    if not okn then
      return nil, tostring(files)
    end
    return files
  end
  return {}
end

---Run a subprocess via util.system_async; cb(ok, stdout, stderr, code) on main thread.
---@param cmd string[]
---@param opts {cwd?: string, env?: table<string, string>, timeout?: number}|nil
---@param cb fun(ok: boolean, stdout: string, stderr: string, code: number)
local function run_job(cmd, opts, cb)
  opts = opts or {}
  util.system_async(cmd, {
    cwd = opts.cwd,
    env = opts.env,
    timeout = opts.timeout,
    on_exit = function(stdout, stderr, code)
      cb(code == 0, stdout, stderr, code)
    end,
  })
end

---Load a single target asynchronously (never blocks UI on gh/git network waits).
---Uses vim.system callbacks for gh, clone/fetch, and diff. Guards: load_gen + membership.
---Remaining brief sync spots: flock under contention, local fs checks, git_root, parse.
---@param t rv.Target
local function load_target_async(t)
  local gen = load_gen
  model_mod.upsert_target(state.model, {
    target = t,
    files = {},
    status = "loading",
  })

  local function still_valid(target_id)
    return gen == load_gen and target_in_state(target_id or t.id)
  end

  local function fail(err, target)
    target = target or t
    if not still_valid(target.id) then
      return
    end
    finish_target({
      target = target,
      files = {},
      status = "error",
      error = err,
    }, target, gen)
  end

  local ok_git, git = pcall(require, "rv.git")
  local ok_gh, github = pcall(require, "rv.github")

  -- Local kinds: local_branch, commit, range — always use on-disk worktree, never COW/cache.
  if t.kind == "local_branch" or t.kind == "commit" or t.kind == "range" then
    if not t.local_path or t.local_path == "" then
      fail("local review requires local_path (pass cwd or local_path to rv.open / rv.add)")
      return
    end
    local target_mod = require("rv.target")
    local ok_root, repo_path = pcall(target_mod.git_root, t.local_path)
    if not ok_root then
      fail(tostring(repo_path))
      return
    end
    t.local_path = repo_path

    local base = t.base
    local head = t.head
    if t.kind == "commit" then
      base = t.head .. "^"
      head = t.head
    end
    if not ok_git then
      fail("rv.git not available")
      return
    end

    local function on_diff(okd, diff_text_or_err)
      if not still_valid() then
        return
      end
      if not okd then
        fail(tostring(diff_text_or_err))
        return
      end
      local files, nerr = files_from_diff(git, diff_text_or_err)
      if not files then
        fail(nerr)
        return
      end
      finish_target({
        target = t,
        files = files,
        status = "ready",
        repo_path = repo_path,
        base = base,
        head = head,
      }, t, gen)
    end

    -- range: two-dot; local_branch/commit: three-dot via local_diff_async.
    if t.kind == "range" then
      if type(git.diff_async) ~= "function" then
        fail("rv.git.diff_async unavailable")
        return
      end
      git.diff_async(repo_path, base, head, {
        cwd = repo_path,
        three_dot = false,
      }, on_diff)
    else
      local diff_fn = git.local_diff_async or git.diff_async
      if type(diff_fn) ~= "function" then
        fail("rv.git.diff_async unavailable")
        return
      end
      diff_fn(repo_path, base, head, nil, on_diff)
    end
    return
  end

  -- Remote PR / compare
  if t.kind == "pr" or t.kind == "compare" then
    local function after_resolved(resolved)
      if not still_valid(resolved.id or t.id) then
        return
      end

      local host = resolved.host or t.host or util.gh_host()
      local owner = resolved.owner or t.owner
      local repo = resolved.repo or t.repo
      if not owner or not repo then
        fail("missing owner/repo", resolved)
        return
      end

      local session_id = state.session and state.session.id
      local ensure_opts = {
        host = host,
        owner = owner,
        repo = repo,
        session_id = session_id,
      }

      local function after_repo(repo_path)
        if not still_valid(resolved.id or t.id) then
          return
        end

        local meta = resolved.meta or {}
        -- Prefer OIDs from gh pr view when available (stable for shallow diffs).
        local base = meta.baseRefOid or resolved.base or t.base
        local head = meta.headRefOid or resolved.head or t.head

        local function do_diff()
          if not still_valid(resolved.id or t.id) then
            return
          end
          if not ok_git or type(git.diff_async) ~= "function" then
            fail("rv.git.diff_async unavailable", resolved)
            return
          end
          git.diff_async(repo_path, base, head, { fetch_missing = true }, function(okd, diff_text_or_err)
            if not still_valid(resolved.id or t.id) then
              return
            end
            if not okd then
              fail(tostring(diff_text_or_err), resolved)
              return
            end
            local files, nerr = files_from_diff(git, diff_text_or_err)
            if not files then
              fail(nerr, resolved)
              return
            end
            finish_target({
              target = resolved,
              files = files,
              status = "ready",
              repo_path = repo_path,
              base = base,
              head = head,
            }, resolved, gen)
          end)
        end

        if t.kind == "pr" and ok_git and t.number then
          local fetch_opts = {
            base_ref = meta.baseRefName,
            base_oid = meta.baseRefOid or base,
            head_oid = meta.headRefOid or head,
          }
          local function after_fetch()
            if not head then
              head = string.format("refs/rv/pr/%d", t.number)
            end
            if not base then
              base = meta.baseRefName or "HEAD"
            end
            do_diff()
          end
          if type(git.fetch_pr_async) == "function" then
            git.fetch_pr_async(repo_path, t.number, fetch_opts, function(_okf, _errf)
              if not still_valid(resolved.id or t.id) then
                return
              end
              -- Soft: still try diff even if fetch fails (objects may already exist).
              after_fetch()
            end)
          elseif type(git.fetch_pr) == "function" then
            -- Fallback: sync fetch_pr (brief block); prefer async path above.
            pcall(git.fetch_pr, repo_path, t.number, fetch_opts)
            after_fetch()
          else
            after_fetch()
          end
          return
        end

        if t.kind == "compare" and ok_git then
          local revs = {}
          if base then
            revs[#revs + 1] = base
          end
          if head then
            revs[#revs + 1] = head
          end
          local ri = 1
          local function next_obj()
            if ri > #revs then
              do_diff()
              return
            end
            local rev = revs[ri]
            ri = ri + 1
            local ensure_fn = git.ensure_object_async or function(rp, r, cb)
              local ok, err = git.ensure_object(rp, r)
              cb(ok, err)
            end
            ensure_fn(repo_path, rev, function()
              if not still_valid(resolved.id or t.id) then
                return
              end
              next_obj()
            end)
          end
          next_obj()
          return
        end

        do_diff()
      end

      if ok_git and type(git.ensure_repo_async) == "function" then
        git.ensure_repo_async(ensure_opts, function(oke, path_or_err)
          if not still_valid(resolved.id or t.id) then
            return
          end
          if not oke then
            fail(tostring(path_or_err), resolved)
            return
          end
          after_repo(path_or_err)
        end)
      elseif ok_git and type(git.ensure_repo) == "function" then
        local oke, path_or_err = pcall(git.ensure_repo, ensure_opts)
        if not oke then
          fail(tostring(path_or_err), resolved)
          return
        end
        after_repo(path_or_err)
      else
        local okc, cache = pcall(require, "rv.cache")
        if okc and type(cache.ensure_async) == "function" then
          cache.ensure_async(ensure_opts, function(path, err)
            if not still_valid(resolved.id or t.id) then
              return
            end
            if err then
              fail(err, resolved)
              return
            end
            after_repo(path)
          end)
        elseif okc and type(cache.ensure) == "function" then
          local path, err = cache.ensure(ensure_opts)
          if err then
            fail(err, resolved)
            return
          end
          after_repo(path)
        else
          fail("rv.git.ensure_repo / rv.cache unavailable", resolved)
        end
      end
    end

    if t.kind == "pr" and ok_gh then
      if type(github.resolve_pr_target_async) == "function" then
        github.resolve_pr_target_async(t, function(okr, res)
          if not still_valid() then
            return
          end
          if not okr then
            fail(tostring(res))
            return
          end
          after_resolved(res or t)
        end)
      elseif type(github.resolve_pr_target) == "function" then
        local okr, res = pcall(github.resolve_pr_target, t)
        if not okr then
          fail(tostring(res))
          return
        end
        after_resolved(res or t)
      else
        after_resolved(t)
      end
    else
      after_resolved(t)
    end
    return
  end

  fail("unsupported target kind: " .. tostring(t.kind))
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
  close_preview({ restore = false })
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
  bump_load_gen()
  state.session = opts.session
  state.mode = opts.mode or config.get().mode or "unified"
  state.targets = opts.targets or {}
  state.model = model_mod.placeholders(state.targets)
  -- Restore comments before first persist so reopen does not wipe session comments.
  load_comments_from_session()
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
  local added = {}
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
      added[#added + 1] = t
      -- Placeholder + load only the newly added target (do not reset ready ones).
      load_target_async(t)
    end
  end
  if not buf_valid(state.main_bufnr) then
    -- Reopen UI without wiping existing ready model entries via placeholders().
    for _, t in ipairs(state.targets) do
      local td = select(1, model_mod.find_target(state.model, t.id))
      if not td then
        model_mod.upsert_target(state.model, {
          target = t,
          files = {},
          status = "loading",
        })
      end
    end
    open_ui()
  else
    re_render()
  end
  persist()
  return added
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

---Toggle between unified and tree layouts.
---@return "unified"|"tree"
function M.toggle_mode()
  local next_mode = state.mode == "tree" and "unified" or "tree"
  M.set_mode(next_mode)
  util.notify("mode " .. next_mode)
  return next_mode
end

---@return "unified"|"tree"
function M.get_mode()
  return state.mode
end

function M.refresh()
  bump_load_gen()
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

---True when side-by-side preview windows are open (used to gate hunk-nav sync).
---@return boolean
function M.preview_is_open()
  return split.is_open()
end

-- Test / internal helpers for load race simulation
M._finish_target = finish_target
M._bump_load_gen = bump_load_gen
M._load_gen = function()
  return load_gen
end
M._run_job = run_job

return M
