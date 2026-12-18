-- Isolated per-session bare cache (COW / local clone). No network.
-- nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_cache_cow.lua

local util = require("rv.util")
local paths = require("rv.paths")
local cache = require("rv.cache")

local failures = 0

local function assert_true(cond, msg)
  if not cond then
    failures = failures + 1
    io.stderr:write("FAIL: " .. msg .. "\n")
  else
    print("ok: " .. msg)
  end
end

local function assert_eq(a, b, msg)
  if a ~= b then
    failures = failures + 1
    io.stderr:write(string.format("FAIL: %s (got %s, want %s)\n", msg, vim.inspect(a), vim.inspect(b)))
  else
    print("ok: " .. msg)
  end
end

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
vim.env.XDG_CACHE_HOME = util.join_path(tmp, "xdg-cache")
util.ensure_dir(vim.env.XDG_CACHE_HOME)

local upstream = util.join_path(tmp, "upstream.git")
local work = util.join_path(tmp, "work")

local function run(cmd, cwd)
  local stdout, stderr, code = util.system(cmd, { cwd = cwd })
  if code ~= 0 then
    error(table.concat(cmd, " ") .. " failed: " .. (stderr ~= "" and stderr or stdout))
  end
  return util.trim(stdout)
end

run({ "git", "init", "--bare", upstream })
run({ "git", "clone", upstream, work })
run({ "git", "config", "user.email", "rv@test" }, work)
run({ "git", "config", "user.name", "rv test" }, work)
util.write_file(util.join_path(work, "f.txt"), "one\n")
run({ "git", "add", "f.txt" }, work)
run({ "git", "commit", "-m", "c1" }, work)
local tip = run({ "git", "rev-parse", "HEAD" }, work)
run({ "git", "push", "origin", "HEAD:main" }, work)
run({ "git", "symbolic-ref", "HEAD", "refs/heads/main" }, upstream)

local host, owner, name = "local.test", "cow", "demo"
local url = "file://" .. upstream

-- Build template under lock via ensure_template (injectable url).
local tmpl, terr = cache.ensure_template({
  host = host,
  owner = owner,
  repo = name,
  url = url,
})
assert_true(terr == nil, "ensure_template ok" .. (terr and (": " .. terr) or ""))
assert_true(cache.is_bare(tmpl), "template is bare")
assert_eq(tmpl, paths.template_repo(host, owner, name), "template path matches paths.template_repo")

-- Direct cow_clone smoke
local cow_dst = util.join_path(tmp, "cow-direct.git")
local ok_cow, err_cow = cache.cow_clone(tmpl, cow_dst)
assert_true(ok_cow, "cow_clone direct" .. (ok_cow and "" or (": " .. tostring(err_cow))))
assert_true(cache.is_bare(cow_dst), "cow_clone result is bare")

-- Two sessions via ensure — must return distinct session paths.
local path_a, err_a = cache.ensure({
  host = host,
  owner = owner,
  repo = name,
  url = url,
  session_id = "sess-a",
})
local path_b, err_b = cache.ensure({
  host = host,
  owner = owner,
  repo = name,
  url = url,
  session_id = "sess-b",
})
assert_true(err_a == nil, "ensure sess-a" .. (err_a and (": " .. err_a) or ""))
assert_true(err_b == nil, "ensure sess-b" .. (err_b and (": " .. err_b) or ""))
assert_true(path_a ~= path_b, "session paths differ")
assert_true(cache.is_bare(path_a), "sess-a bare")
assert_true(cache.is_bare(path_b), "sess-b bare")
assert_eq(path_a, paths.session_repo("sess-a", host, owner, name), "sess-a path shape")
assert_eq(path_b, paths.session_repo("sess-b", host, owner, name), "sess-b path shape")
assert_true(path_a:find("/sessions/sess%-a/") ~= nil, "sess-a under sessions/")
assert_true(path_b:find("/sessions/sess%-b/") ~= nil, "sess-b under sessions/")
assert_true(path_a ~= tmpl and path_b ~= tmpl, "ensure never returns template path")

-- Ref mutation in A must not appear in B (or template).
local marker = tip
run({ "git", "update-ref", "refs/rv/isolation", marker }, path_a)
local a_ref = run({ "git", "rev-parse", "refs/rv/isolation" }, path_a)
assert_eq(a_ref, marker, "sess-a has isolation ref")

local _, _, code_b = util.system({ "git", "-C", path_b, "rev-parse", "--verify", "refs/rv/isolation" })
assert_true(code_b ~= 0, "sess-b lacks isolation ref")

local _, _, code_t = util.system({ "git", "-C", tmpl, "rev-parse", "--verify", "refs/rv/isolation" })
assert_true(code_t ~= 0, "template lacks isolation ref")

-- Second ensure for same session reuses path (no re-clone needed).
local path_a2, err_a2 = cache.ensure({
  host = host,
  owner = owner,
  repo = name,
  url = url,
  session_id = "sess-a",
})
assert_true(err_a2 == nil, "ensure sess-a reuse")
assert_eq(path_a2, path_a, "sess-a path stable")
assert_true(cache.has_object(path_a2, "refs/rv/isolation"), "reuse keeps sess-a ref")

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all cache cow assertions passed")
  vim.cmd("qa!")
end
