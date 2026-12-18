-- nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_paths_session.lua

local paths = require("rv.paths")
local session = require("rv.session")
local util = require("rv.util")

local failures = 0

local function assert_true(cond, msg)
  if not cond then
    failures = failures + 1
    io.stderr:write("FAIL: " .. msg .. "\n")
  else
    print("ok: " .. msg)
  end
end

local cache = paths.cache_root()
local state = paths.state_root()
local runtime = paths.runtime_root()

assert_true(type(cache) == "string" and cache:find("/rv$") ~= nil, "cache_root ends with /rv")
assert_true(type(state) == "string" and state:find("/rv$") ~= nil, "state_root ends with /rv")
assert_true(type(runtime) == "string" and runtime:find("/rv$") ~= nil, "runtime_root ends with /rv")
assert_true(vim.fn.isdirectory(cache) == 1, "cache_root exists")
assert_true(vim.fn.isdirectory(state) == 1, "state_root exists")
assert_true(vim.fn.isdirectory(runtime) == 1, "runtime_root exists")

local repo = paths.repo_cache("github.com", "thbishop", "rv")
assert_true(repo:find("repos/github.com/thbishop/rv$") ~= nil, "repo_cache path shape")
assert_true(vim.fn.isdirectory(repo) == 1, "repo_cache dir created")

local meta = paths.repo_meta("github.com", "thbishop", "rv")
assert_true(meta:find("meta/github.com/thbishop/rv%.json$") ~= nil, "repo_meta path shape")

local sess = session.ensure("testsession")
assert_true(sess.id == "testsession", "ensure uses given id")
assert_true(vim.env.RV_SESSION == "testsession", "RV_SESSION set")
assert_true(sess.sock:find("testsession%.sock$") ~= nil, "sock path shape")
assert_true(session.current() ~= nil and session.current().id == "testsession", "current() set")

local state_path = paths.session_state(sess.id)
assert_true(state_path:find("sessions/testsession%.json$") ~= nil, "session_state path shape")

local ok = session.save_state({ targets = { { id = "t1" } }, comments = {}, mode = "unified" })
assert_true(ok, "save_state succeeds")
local loaded = session.load_state()
assert_true(loaded ~= nil and loaded.id == "testsession", "load_state returns id")
assert_true(loaded and loaded.mode == "unified", "load_state mode")
assert_true(loaded and type(loaded.updated_at) == "number", "load_state updated_at")

-- cleanup test artifacts we created
pcall(os.remove, state_path)
pcall(util.write_file, meta, "{}") -- touch then remove
pcall(os.remove, meta)

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all assertions passed")
  vim.cmd("qa!")
end
