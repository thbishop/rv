local util = require("rv.util")
local config = require("rv.config")
local paths = require("rv.paths")

local M = {}

-- flock(2) via FFI when vim.uv.fs_flock is unavailable (Neovim luv has no binding).
local flock_ffi
local LOCK_EX, LOCK_UN = 2, 8
local EINTR = 4

local function ensure_flock_ffi()
  if flock_ffi ~= nil then
    return flock_ffi
  end
  local ok, ffi = pcall(require, "ffi")
  if not ok then
    flock_ffi = false
    return false
  end
  pcall(ffi.cdef, "int flock(int fd, int operation);")
  flock_ffi = ffi
  return ffi
end

---@param fd integer
---@param mode "ex"|"un"
---@return boolean, string|nil
local function flock(fd, mode)
  if type(vim.uv.fs_flock) == "function" then
    while true do
      local ok, err = vim.uv.fs_flock(fd, mode)
      if ok then
        return true, nil
      end
      local msg = tostring(err or "")
      if not msg:lower():find("interrupt", 1, true) then
        return false, err or ("fs_flock " .. mode .. " failed")
      end
    end
  end
  local ffi = ensure_flock_ffi()
  if not ffi then
    return false, "flock unavailable (no vim.uv.fs_flock / ffi)"
  end
  local op = mode == "un" and LOCK_UN or LOCK_EX
  while true do
    if ffi.C.flock(fd, op) == 0 then
      return true, nil
    end
    if ffi.errno() ~= EINTR then
      return false, "flock " .. mode .. " failed"
    end
  end
end

---Exclusive advisory lock around fn. Always unlocks (pcall).
---@param lock_path string
---@param fn fun(): any
---@return any, any
function M.with_lock(lock_path, fn)
  util.ensure_dir(vim.fn.fnamemodify(lock_path, ":h"))
  local fd, open_err = vim.uv.fs_open(lock_path, "a+", 420) -- 0644
  if not fd then
    return nil, open_err or "fs_open failed"
  end
  local locked, lock_err = flock(fd, "ex")
  if not locked then
    pcall(vim.uv.fs_close, fd)
    return nil, lock_err
  end
  local ok, a, b = pcall(fn)
  pcall(flock, fd, "un")
  pcall(vim.uv.fs_close, fd)
  if not ok then
    return nil, tostring(a)
  end
  return a, b
end

---Env for git network ops. vim.system `env` replaces the whole environment.
---@return table<string, string>
local function git_net_env()
  local env = vim.fn.environ()
  env.GIT_TERMINAL_PROMPT = "0"
  env.GCM_INTERACTIVE = "never"
  return env
end

---@param cmd string[]
---@param opts {cwd?: string, stdin?: string, timeout?: number}|nil
---@return string, string, number
local function git_system(cmd, opts)
  opts = opts or {}
  return util.system(cmd, {
    cwd = opts.cwd,
    stdin = opts.stdin,
    timeout = opts.timeout,
    env = git_net_env(),
  })
end

---@param path string
---@return boolean
function M.is_bare(path)
  return vim.fn.filereadable(util.join_path(path, "HEAD")) == 1
end

---@param host string
---@param owner string
---@param repo string
---@return string
function M.remote_url(host, owner, repo)
  return string.format("https://%s/%s/%s.git", host, owner, repo)
end

---@param host string
---@param owner string
---@param repo string
---@return table
function M.read_meta(host, owner, repo)
  local path = paths.repo_meta(host, owner, repo)
  local data = util.read_file(path)
  if not data then
    return {}
  end
  return util.json_decode(data) or {}
end

---@param host string
---@param owner string
---@param repo string
---@param meta table
function M.write_meta(host, owner, repo, meta)
  local path = paths.repo_meta(host, owner, repo)
  util.write_file(path, util.json_encode(meta) .. "\n")
end

---@param host string
---@param owner string
---@param repo string
---@param force boolean|nil
---@return boolean
function M.needs_fetch(host, owner, repo, force)
  if force then
    return true
  end
  local meta = M.read_meta(host, owner, repo)
  local last = meta.last_fetch
  if type(last) ~= "number" then
    return true
  end
  local ttl = config.get().cache.fetch_ttl_seconds
  return (os.time() - last) >= ttl
end

---@param s string
---@return boolean
local function is_full_oid(s)
  return type(s) == "string" and #s >= 40 and s:match("^%x+$") ~= nil
end

---@param s string
---@return boolean
local function looks_like_refspec(s)
  -- Refspecs contain src:dst (optional leading +). OIDs never contain ':'.
  return type(s) == "string" and s:find(":", 1, true) ~= nil
end

---@param name string
---@return string
local function safe_ref_name(name)
  return (name:gsub("^refs/", ""):gsub("[^%w._+-]+", "-"):gsub("^%-+", ""):gsub("%-+$", ""))
end

---Map a plain rev to an explicit fetch refspec that writes a local ref.
---Already-refspec / OID strings are returned unchanged.
---@param rev string
---@return string, string|nil dest_ref hint when we created a named dest
local function rev_to_refspec(rev)
  if looks_like_refspec(rev) or is_full_oid(rev) then
    return rev, nil
  end
  if rev:match("^refs/tags/") then
    local safe = safe_ref_name(rev)
    local dest = "refs/rv/tag/" .. safe
    return "+" .. rev .. ":" .. dest, dest
  end
  if rev:match("^refs/") then
    local safe = safe_ref_name(rev)
    local dest = "refs/rv/ref/" .. safe
    return "+" .. rev .. ":" .. dest, dest
  end
  -- Bare branch/tag name → prefer heads; callers may retry as tag.
  local safe = safe_ref_name(rev)
  local dest = "refs/rv/ref/" .. safe
  return "+refs/heads/" .. rev .. ":" .. dest, dest
end

---@param repo_path string
---@param ref string
---@return string|nil oid
local function rev_parse(repo_path, ref)
  local stdout, _, code = util.system({ "git", "-C", repo_path, "rev-parse", "--verify", ref })
  if code ~= 0 then
    return nil
  end
  return util.trim(stdout)
end

---@param repo_path string
---@param ref string
---@param oid string
---@return boolean, string
local function update_ref(repo_path, ref, oid)
  local _, stderr, code = util.system({ "git", "-C", repo_path, "update-ref", ref, oid })
  if code ~= 0 then
    return false, stderr
  end
  return true, ""
end

---After a fetch that may have only updated FETCH_HEAD, pin a durable local ref.
---@param repo_path string
---@param rev string original rev requested
---@param dest_hint string|nil
---@return string|nil oid
local function pin_after_fetch(repo_path, rev, dest_hint)
  local oid = nil
  if dest_hint then
    oid = rev_parse(repo_path, dest_hint)
  end
  if not oid then
    oid = rev_parse(repo_path, "FETCH_HEAD")
  end
  if not oid then
    return nil
  end

  -- Caller already supplied a full refspec (e.g. pull/N → refs/rv/pr/N); leave dest alone.
  if looks_like_refspec(rev) and not dest_hint then
    return oid
  end

  if is_full_oid(rev) then
    update_ref(repo_path, "refs/rv/oid/" .. oid, oid)
  elseif not dest_hint then
    local safe = safe_ref_name(rev)
    update_ref(repo_path, "refs/rv/ref/" .. safe, oid)
  end

  -- Make plain names resolvable for `git diff main...feat` (session-private bare).
  if not is_full_oid(rev) and not rev:match("^refs/") then
    if not rev_parse(repo_path, rev) then
      update_ref(repo_path, "refs/heads/" .. rev, oid)
    end
  end

  return oid
end

---@param repo_path string
---@return string|nil
local function remote_origin_url(repo_path)
  local stdout, _, code = util.system({
    "git",
    "-C",
    repo_path,
    "config",
    "--get",
    "remote.origin.url",
  })
  if code ~= 0 then
    return nil
  end
  local url = util.trim(stdout)
  if url == "" then
    return nil
  end
  return url
end

---@param repo_path string
---@param url string
local function set_origin_url(repo_path, url)
  if not url or url == "" then
    return
  end
  local _, _, code = util.system({
    "git",
    "-C",
    repo_path,
    "remote",
    "set-url",
    "origin",
    url,
  })
  if code ~= 0 then
    util.system({ "git", "-C", repo_path, "remote", "add", "origin", url })
  end
end

---@param repo_path string
---@param args string[]|nil
---@return boolean, string, string|nil oid
function M.fetch(repo_path, args)
  local depth = config.get().cache.shallow_depth
  local cmd = { "git", "-C", repo_path, "fetch", "--depth", tostring(depth) }

  ---@type {raw: string, dest: string|nil}[]
  local tracked = {}
  if args then
    for _, a in ipairs(args) do
      if a == "origin" or a:sub(1, 1) == "-" then
        cmd[#cmd + 1] = a
      else
        local spec, dest = rev_to_refspec(a)
        cmd[#cmd + 1] = spec
        tracked[#tracked + 1] = { raw = a, dest = dest }
      end
    end
  else
    -- Template refresh: write real branch tips, not only FETCH_HEAD.
    cmd[#cmd + 1] = "origin"
    cmd[#cmd + 1] = "+refs/heads/*:refs/heads/*"
    cmd[#cmd + 1] = "+refs/tags/*:refs/tags/*"
  end

  local _, stderr, code = git_system(cmd)
  if code ~= 0 then
    return false, stderr, nil
  end

  local last_oid = nil
  for _, t in ipairs(tracked) do
    last_oid = pin_after_fetch(repo_path, t.raw, t.dest) or last_oid
  end
  return true, "", last_oid
end

---True if rev resolves to an object in the local repo (commit preferred).
---@param repo_path string
---@param rev string
---@return boolean
function M.has_object(repo_path, rev)
  if not rev or rev == "" then
    return false
  end
  local _, _, code = util.system({ "git", "-C", repo_path, "cat-file", "-e", rev })
  return code == 0
end

---Fetch a single object/rev into a shallow clone without unshallowing.
---Branch/tag names land under refs/rv/ref|tag and are made resolvable by name.
---@param repo_path string
---@param rev string
---@return boolean, string, string|nil oid
function M.ensure_object(repo_path, rev)
  if not rev or rev == "" then
    return true, "", nil
  end
  if M.has_object(repo_path, rev) then
    local oid = rev_parse(repo_path, rev)
    return true, "", oid
  end

  local ok, err, oid = M.fetch(repo_path, { "origin", rev })
  if ok then
    if M.has_object(repo_path, rev) or oid then
      return true, "", oid or rev_parse(repo_path, rev)
    end
  end

  -- Retry bare names as tags when heads fetch failed or name still unresolved.
  if not is_full_oid(rev) and not looks_like_refspec(rev) and not rev:match("^refs/") then
    local safe = safe_ref_name(rev)
    local tag_spec = string.format("+refs/tags/%s:refs/rv/tag/%s", rev, safe)
    local ok2, err2, oid2 = M.fetch(repo_path, { "origin", tag_spec })
    if ok2 then
      pin_after_fetch(repo_path, rev, "refs/rv/tag/" .. safe)
      if M.has_object(repo_path, rev) then
        return true, "", oid2 or rev_parse(repo_path, rev)
      end
    end
    if not ok then
      return false, err ~= "" and err or err2, nil
    end
  end

  if not ok then
    return false, err, nil
  end
  -- Object may exist under FETCH_HEAD / refs/rv even if plain name failed.
  if oid or M.has_object(repo_path, "FETCH_HEAD") then
    local pinned = oid or pin_after_fetch(repo_path, rev, nil)
    return true, "", pinned
  end
  return false, err ~= "" and err or ("failed to fetch " .. rev), nil
end

---Deepen shallow history by N commits (default: config shallow_depth). Not a full unshallow.
---@param repo_path string
---@param amount number|nil
---@return boolean, string
function M.deepen(repo_path, amount)
  local n = amount or config.get().cache.shallow_depth
  local _, stderr, code = git_system({
    "git",
    "-C",
    repo_path,
    "fetch",
    "--deepen",
    tostring(n),
    "origin",
  })
  if code ~= 0 then
    return false, stderr
  end
  return true, ""
end

---@param repo {host: string, owner: string, repo: string, force?: boolean, url?: string}
---@return string
local function resolve_url(repo)
  if type(repo.url) == "string" and repo.url ~= "" then
    return repo.url
  end
  return M.remote_url(repo.host, repo.owner, repo.repo)
end

---Clone or refresh template bare. Caller must hold template lock.
---@param repo {host: string, owner: string, repo: string, force?: boolean, url?: string}
---@return string, string|nil
local function ensure_template_unlocked(repo)
  local host, owner, name = repo.host, repo.owner, repo.repo
  local path = paths.template_repo(host, owner, name)
  local depth = config.get().cache.shallow_depth
  local url = resolve_url(repo)

  if not M.is_bare(path) then
    if vim.fn.isdirectory(path) == 1 then
      vim.fn.delete(path, "rf")
    end
    local cmd = {
      "git",
      "clone",
      "--bare",
      "--depth",
      tostring(depth),
      url,
      path,
    }
    local _, stderr, code = git_system(cmd)
    if code ~= 0 then
      return path, stderr
    end
    M.write_meta(host, owner, name, {
      last_fetch = os.time(),
      url = url,
    })
    return path, nil
  end

  if M.needs_fetch(host, owner, name, repo.force) then
    set_origin_url(path, url)
    local ok, err = M.fetch(path)
    if not ok then
      return path, err
    end
    local meta = M.read_meta(host, owner, name)
    meta.last_fetch = os.time()
    meta.url = meta.url or url
    M.write_meta(host, owner, name, meta)
  end

  return path, nil
end

---Ensure shared template bare exists (under flock). Returns template path.
---@param repo {host: string, owner: string, repo: string, force?: boolean, url?: string}
---@return string, string|nil
function M.ensure_template(repo)
  local lock = paths.template_lock(repo.host, repo.owner, repo.repo)
  return M.with_lock(lock, function()
    return ensure_template_unlocked(repo)
  end)
end

---After git clone --bare [--local], point origin at the network/template URL.
---@param src string
---@param dst string
---@param url string|nil
local function fixup_cow_origin(src, dst, url)
  local origin = url or remote_origin_url(src)
  if origin then
    set_origin_url(dst, origin)
  end
end

---COW / local clone of a bare repo. Tries APFS, Linux reflink, hardlink, then plain clone.
---@param src string
---@param dst string
---@param opts {url?: string}|nil
---@return boolean, string
function M.cow_clone(src, dst, opts)
  opts = opts or {}
  if M.is_bare(dst) then
    return true, ""
  end
  if vim.fn.isdirectory(dst) == 1 or vim.fn.filereadable(dst) == 1 then
    vim.fn.delete(dst, "rf")
  end
  util.ensure_dir(vim.fn.fnamemodify(dst, ":h"))

  local attempts = {
    { "cp", "-cR", src, dst },
    { "cp", "-a", "--reflink=auto", src, dst },
    { "git", "clone", "--bare", "--local", src, dst },
    { "git", "clone", "--bare", src, dst },
  }
  local last_err = ""
  for _, cmd in ipairs(attempts) do
    local use_git = cmd[1] == "git"
    local stderr, code
    if use_git then
      _, stderr, code = git_system(cmd)
    else
      _, stderr, code = util.system(cmd)
    end
    if code == 0 and M.is_bare(dst) then
      if use_git then
        fixup_cow_origin(src, dst, opts.url)
      end
      return true, ""
    end
    last_err = (stderr and stderr ~= "") and stderr or ("exit " .. tostring(code))
    if vim.fn.isdirectory(dst) == 1 or vim.fn.filereadable(dst) == 1 then
      vim.fn.delete(dst, "rf")
    end
  end
  return false, last_err
end

---@param repo {host: string, owner: string, repo: string, force?: boolean, url?: string, session_id?: string}
---@return string
local function resolve_session_id(repo)
  if type(repo.session_id) == "string" and repo.session_id ~= "" then
    return repo.session_id
  end
  local ok, session = pcall(require, "rv.session")
  if ok and type(session.current) == "function" then
    local cur = session.current()
    if cur and type(cur.id) == "string" and cur.id ~= "" then
      return cur.id
    end
  end
  if ok and type(session.ensure) == "function" then
    local ensured = session.ensure()
    if ensured and type(ensured.id) == "string" and ensured.id ~= "" then
      return ensured.id
    end
  end
  return util.uuid_short()
end

---Ensure session-private bare via template + COW. Returns session path (never template).
---@param repo {host: string, owner: string, repo: string, force?: boolean, url?: string, session_id?: string}
---@return string, string|nil
function M.ensure(repo)
  local host, owner, name = repo.host, repo.owner, repo.repo
  local session_id = resolve_session_id(repo)
  local session_path = paths.session_repo(session_id, host, owner, name)

  -- Fast path: existing session bare needs no template lock (unless force refresh).
  if M.is_bare(session_path) and not repo.force then
    return session_path, nil
  end

  local lock = paths.template_lock(host, owner, name)
  return M.with_lock(lock, function()
    local template_path, terr = ensure_template_unlocked(repo)
    if terr then
      return nil, terr
    end
    if not M.is_bare(session_path) then
      local ok, cerr = M.cow_clone(template_path, session_path, { url = resolve_url(repo) })
      if not ok then
        return nil, cerr
      end
    end
    return session_path, nil
  end)
end

return M
