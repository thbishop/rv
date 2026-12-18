local M = {}

---XDG-aware path helpers (no plenary).
---@param kind "cache"|"state"|"runtime"|"config"
---@return string
function M.xdg_dir(kind)
  local env_map = {
    cache = "XDG_CACHE_HOME",
    state = "XDG_STATE_HOME",
    runtime = "XDG_RUNTIME_DIR",
    config = "XDG_CONFIG_HOME",
  }
  local fallback = {
    cache = vim.fn.stdpath("cache"),
    state = vim.fn.stdpath("state"),
    config = vim.fn.stdpath("config"),
    runtime = vim.env.TMPDIR or "/tmp",
  }
  local env = env_map[kind]
  local from_env = env and vim.env[env]
  if from_env and from_env ~= "" then
    return from_env
  end
  return fallback[kind]
end

---@param ... string
---@return string
function M.join_path(...)
  return table.concat({ ... }, "/")
end

---@param path string
function M.ensure_dir(path)
  vim.fn.mkdir(path, "p")
end

---Normalized GitHub host from `GH_HOST` (Enterprise), else `github.com`.
---Strips scheme and path so values like `https://ghe.example/api/v3` work.
---@return string
function M.gh_host()
  local h = vim.env.GH_HOST
  if not h or h == "" then
    return "github.com"
  end
  h = M.trim(h)
  h = h:gsub("^https?://", "")
  h = h:gsub("/.*$", "")
  if h == "" then
    return "github.com"
  end
  return h
end

---Run a command synchronously. Returns stdout, stderr, code.
---@param cmd string[]
---@param opts {cwd?: string, stdin?: string, timeout?: number, env?: table<string, string>}|nil
---@return string, string, number
function M.system(cmd, opts)
  opts = opts or {}
  local result = vim.system(cmd, {
    cwd = opts.cwd,
    stdin = opts.stdin,
    text = true,
    timeout = opts.timeout,
    env = opts.env,
  }):wait()
  return result.stdout or "", result.stderr or "", result.code or -1
end

---Run a command asynchronously. Callback runs on vim.schedule (main thread).
---Same env semantics as `system`: when `opts.env` is set, vim.system replaces the
---whole environment — merge with `vim.fn.environ()` first if you need inheritance.
---@param cmd string[]
---@param opts {cwd?: string, stdin?: string, timeout?: number, env?: table<string, string>, on_exit: fun(stdout: string, stderr: string, code: number)}
function M.system_async(cmd, opts)
  opts = opts or {}
  vim.system(cmd, {
    cwd = opts.cwd,
    stdin = opts.stdin,
    text = true,
    timeout = opts.timeout,
    env = opts.env,
  }, function(result)
    vim.schedule(function()
      if type(opts.on_exit) == "function" then
        opts.on_exit(result.stdout or "", result.stderr or "", result.code or -1)
      end
    end)
  end)
end

---@param s string
---@return string
function M.trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

---@param s string
---@return string[]
function M.split_lines(s)
  if s == "" then
    return {}
  end
  local lines = vim.split(s, "\n", { plain = true })
  if lines[#lines] == "" then
    table.remove(lines)
  end
  return lines
end

---@param path string
---@return string|nil, string|nil
function M.read_file(path)
  local f, err = io.open(path, "r")
  if not f then
    return nil, err
  end
  local data = f:read("*a")
  f:close()
  return data, nil
end

---@param path string
---@param data string
---@return boolean, string|nil
function M.write_file(path, data)
  M.ensure_dir(vim.fn.fnamemodify(path, ":h"))
  local f, err = io.open(path, "w")
  if not f then
    return false, err
  end
  f:write(data)
  f:close()
  return true, nil
end

---@param value any
---@return string
function M.json_encode(value)
  return vim.json.encode(value)
end

---@param s string
---@return any|nil
function M.json_decode(s)
  local ok, value = pcall(vim.json.decode, s)
  if not ok then
    return nil
  end
  return value
end

---@param bytes string
---@return string
local function bytes_to_hex(bytes)
  local t = {}
  for i = 1, #bytes do
    t[i] = string.format("%02x", bytes:byte(i))
  end
  return table.concat(t)
end

---Short random id (~12–16 hex chars). Prefer OS entropy via vim.uv.random.
---@return string
function M.uuid_short()
  local uv = vim.uv or vim.loop
  if uv and type(uv.random) == "function" then
    local ok, bytes = pcall(uv.random, 8)
    if ok and type(bytes) == "string" and #bytes >= 6 then
      return bytes_to_hex(bytes:sub(1, 8))
    end
  end
  -- LuaJIT math.random is unseeded by default (identical across processes).
  local seed = (uv and uv.hrtime and uv.hrtime()) or os.time()
  math.randomseed(seed + vim.fn.getpid())
  return string.format("%08x", math.random(0, 0xffffffff))
    .. string.format("%04x", math.random(0, 0xffff))
end

---@param msg string
---@param level integer|nil
function M.notify(msg, level)
  vim.notify("[rv] " .. msg, level or vim.log.levels.INFO)
end

return M
