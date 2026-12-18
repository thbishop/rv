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

local tmpl = paths.template_repo("github.com", "thbishop", "rv")
assert_true(tmpl:find("templates/github.com/thbishop/rv%.git$") ~= nil, "template_repo path shape")
assert_true(vim.fn.isdirectory(vim.fn.fnamemodify(tmpl, ":h")) == 1, "template parent exists")
assert_true(vim.fn.isdirectory(tmpl) == 0, "template .git path not pre-created")

local lock = paths.template_lock("github.com", "thbishop", "rv")
assert_true(lock:find("locks/github.com/thbishop/rv%.lock$") ~= nil, "template_lock path shape")

local sess_repo = paths.session_repo("sid1", "github.com", "thbishop", "rv")
assert_true(
  sess_repo:find("sessions/sid1/repos/github.com/thbishop/rv%.git$") ~= nil,
  "session_repo path shape"
)

-- deprecated alias → template path
local repo = paths.repo_cache("github.com", "thbishop", "rv")
assert_true(repo == tmpl, "repo_cache aliases template_repo")

local meta = paths.repo_meta("github.com", "thbishop", "rv")
assert_true(meta:find("meta/github.com/thbishop/rv%.json$") ~= nil, "repo_meta path shape")

local a = util.uuid_short()
local b = util.uuid_short()
assert_true(type(a) == "string" and #a >= 12, "uuid_short length")
assert_true(a ~= b, "uuid_short sequential values differ")

assert_true(paths.sanitize_session_id("a/b:c!") == "a_b_c_", "sanitize_session_id")

local long_id = string.rep("x", 120)
local long_sock = paths.session_sock(long_id)
assert_true(long_sock:match("^/tmp/rv%-%x+%.sock$") ~= nil, "long session id uses /tmp/rv-<hash>.sock")
assert_true(#long_sock < 104, "fallback sock under sun_path max")

local sess = session.ensure("testsession")
assert_true(sess.id == "testsession", "ensure uses given id")
assert_true(vim.env.RV_SESSION == "testsession", "RV_SESSION set")
assert_true(sess.sock:find("testsession%.sock$") ~= nil, "sock path shape")
assert_true(session.current() ~= nil and session.current().id == "testsession", "current() set")

local servers = vim.fn.serverlist()
local sock_in_list = false
if type(servers) == "table" then
  for _, addr in ipairs(servers) do
    if addr == sess.sock then
      sock_in_list = true
      break
    end
  end
end
assert_true(sock_in_list or (sess.sock ~= nil and sess.sock ~= ""), "rv sock in serverlist or current.sock set")
assert_true(sock_in_list, "rv sock appears in serverlist even if default server exists")

local weird = session.ensure("bad/id:name!")
assert_true(weird.id == "bad_id_name_", "ensure sanitizes session id")
assert_true(weird.sock:find("bad_id_name_%.sock$") ~= nil, "sanitized sock path")

local state_path = paths.session_state(sess.id)
assert_true(state_path:find("sessions/testsession%.json$") ~= nil, "session_state path shape")

-- re-ensure original session for state tests
sess = session.ensure("testsession")
local ok = session.save_state({ targets = { { id = "t1" } }, comments = {}, mode = "unified" })
assert_true(ok, "save_state succeeds")
local loaded = session.load_state()
assert_true(loaded ~= nil and loaded.id == "testsession", "load_state returns id")
assert_true(loaded and loaded.mode == "unified", "load_state mode")
assert_true(loaded and type(loaded.updated_at) == "number", "load_state updated_at")

-- cleanup test artifacts we created
pcall(os.remove, state_path)
pcall(vim.fn.delete, sess.sock)
pcall(vim.fn.delete, weird.sock)
pcall(util.write_file, meta, "{}") -- touch then remove
pcall(os.remove, meta)

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all assertions passed")
  vim.cmd("qa!")
end
