-- Local cwd binding: open unpushed branch from a worktree while nvim cwd differs.
-- nvim --headless -u NONE -c "set rtp+=…" -l tests/manual/test_local_cwd.lua

local plugin_root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

local failures = 0

local function assert_true(cond, msg)
  if not cond then
    failures = failures + 1
    io.stderr:write("FAIL: " .. msg .. "\n")
  else
    print("ok: " .. msg)
  end
end

local UNIQUE = "RV_LOCAL_ONLY_MARKER_9f3a2c"

---@return string repo root
local function make_fixture()
  local dir = string.format("/tmp/rv-local-cwd-%d", vim.fn.getpid())
  vim.fn.delete(dir, "rf")
  vim.fn.mkdir(dir, "p")

  local function git(args)
    local r = vim.system(vim.list_extend({ "git", "-C", dir }, args), { text = true }):wait()
    if r.code ~= 0 then
      error(string.format("git %s failed: %s", table.concat(args, " "), r.stderr or ""))
    end
    return r.stdout or ""
  end

  git({ "init", "-b", "main" })
  git({ "config", "user.email", "rv-cwd@example.com" })
  git({ "config", "user.name", "rv cwd" })

  vim.fn.writefile({ "base content" }, dir .. "/readme.txt")
  git({ "add", "readme.txt" })
  git({ "commit", "-m", "main base" })

  git({ "checkout", "-b", "feature" })
  vim.fn.writefile({ "feature line", UNIQUE }, dir .. "/feature.txt")
  git({ "add", "feature.txt" })
  git({ "commit", "-m", "local-only feature commit" })

  return dir
end

local fixture = make_fixture()
print("fixture: " .. fixture)

-- nvim cwd ≠ repo (agents often start elsewhere)
vim.cmd("lcd /tmp")
assert_true(vim.fn.getcwd() == "/tmp" or vim.fn.getcwd():match("/tmp$") ~= nil, "getcwd is /tmp (not repo)")

if not package.loaded["rv"] then
  vim.opt.rtp:prepend(plugin_root)
end

local rv = require("rv")
local review = require("rv.review")
local target = require("rv.target")

-- Without cwd: parse/open must fail or not see the repo from wrong getcwd
do
  local ok_parse = pcall(target.parse, "main...feature")
  assert_true(not ok_parse, "parse without cwd fails when getcwd is not a git repo")

  local ok_open = pcall(rv.open, { targets = { "main...HEAD" } })
  assert_true(not ok_open, "rv.open without cwd fails from wrong getcwd")
end

-- With cwd: bind worktree and load local-only commit
do
  local ok_open, err_open = pcall(rv.open, {
    cwd = fixture,
    targets = { "main...HEAD" },
  })
  assert_true(ok_open, "rv.open with cwd" .. (ok_open and "" or (": " .. tostring(err_open))))

  local waited = vim.wait(5000, function()
    local st = review.get_state()
    local td = st and st.model and st.model.targets and st.model.targets[1]
    return td and (td.status == "ready" or td.status == "error")
  end, 50)
  assert_true(waited, "async load finished within timeout")

  local st = review.get_state()
  local td = st.model.targets[1]
  if td.status == "error" then
    assert_true(false, "target load error: " .. tostring(td.error))
  else
    assert_true(td.status == "ready", "target status ready")
  end

  assert_true(
    type(td.repo_path) == "string" and td.repo_path == vim.fn.resolve(fixture),
    "repo_path is worktree root (not cache): " .. tostring(td.repo_path)
  )

  local buf = st.main_bufnr
  assert_true(type(buf) == "number" and vim.api.nvim_buf_is_valid(buf), "review buffer exists")
  local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  assert_true(text:find(UNIQUE, 1, true) ~= nil, "buffer contains unique string from local-only commit")
  assert_true(text:find("feature%.txt", 1) ~= nil or text:find("feature.txt", 1, true) ~= nil, "buffer mentions feature.txt")
end

-- local_path alias + main...feature form
do
  local ok_open, err_open = pcall(rv.open, {
    local_path = fixture,
    targets = { "main...feature" },
  })
  assert_true(ok_open, "rv.open local_path alias" .. (ok_open and "" or (": " .. tostring(err_open))))

  local waited = vim.wait(5000, function()
    local st = review.get_state()
    local td = st and st.model and st.model.targets and st.model.targets[1]
    return td and (td.status == "ready" or td.status == "error")
  end, 50)
  assert_true(waited, "local_path async load finished")

  local td = review.get_state().model.targets[1]
  if td.status == "error" then
    assert_true(false, "local_path load error: " .. tostring(td.error))
  else
    local text = table.concat(vim.api.nvim_buf_get_lines(review.get_state().main_bufnr, 0, -1, false), "\n")
    assert_true(text:find(UNIQUE, 1, true) ~= nil, "local_path open sees unique marker")
  end
end

-- bind_local_path helper
do
  vim.cmd("lcd " .. vim.fn.fnameescape(fixture))
  local targets = target.parse_many({ "main...feature" })
  vim.cmd("lcd /tmp")
  -- Re-bind after leaving the repo
  target.bind_local_path(targets, fixture)
  assert_true(
    targets[1].local_path == vim.fn.resolve(fixture) or targets[1].local_path == fixture,
    "bind_local_path sets git root"
  )
end

pcall(vim.fn.delete, fixture, "rf")

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all local cwd assertions passed")
  vim.cmd("qa!")
end
