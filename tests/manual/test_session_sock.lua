-- nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_session_sock.lua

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

local function in_serverlist(sock)
  local servers = vim.fn.serverlist()
  if type(servers) ~= "table" then
    return false
  end
  for _, addr in ipairs(servers) do
    if addr == sock then
      return true
    end
  end
  return false
end

local default_servers = vim.fn.serverlist()
local had_default = type(default_servers) == "table" and #default_servers > 0
print(string.format("info: default serverlist count=%d", had_default and #default_servers or 0))

local u1 = util.uuid_short()
local u2 = util.uuid_short()
assert_true(u1 ~= u2, "uuid_short differs across calls")

local id = "test-id"
local expected = paths.session_sock(id)
assert_true(not in_serverlist(expected), "rv sock not yet listening before ensure")

local sess = session.ensure(id)
assert_true(sess.id == "test-id", "ensure keeps safe id")
assert_true(sess.sock ~= nil and sess.sock ~= "", "current().sock set")
assert_true(session.current().sock == sess.sock, "current() sock matches ensure")
assert_true(in_serverlist(sess.sock), "rv sock in serverlist after ensure")
assert_true(
  had_default == false or #vim.fn.serverlist() >= 2,
  "rv sock added alongside any pre-existing default server"
)

-- second ensure should be idempotent (no crash; still listed)
local again = session.ensure(id)
assert_true(again.sock == sess.sock or in_serverlist(again.sock), "re-ensure keeps sock bound")
assert_true(in_serverlist(again.sock), "re-ensure sock still in serverlist")

pcall(vim.fn.delete, sess.sock)

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all assertions passed")
  vim.cmd("qa!")
end
