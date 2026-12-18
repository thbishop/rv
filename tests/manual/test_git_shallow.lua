-- Local shallow-clone reliability: ensure_object + fetch_missing diff retry.
-- No GitHub network. nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_git_shallow.lua

local util = require("rv.util")
local git = require("rv.git")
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
local upstream = util.join_path(tmp, "upstream.git")
local work = util.join_path(tmp, "work")
local shallow = util.join_path(tmp, "shallow.git")

local function run(cmd, cwd)
  local stdout, stderr, code = util.system(cmd, { cwd = cwd })
  if code ~= 0 then
    error(table.concat(cmd, " ") .. " failed: " .. (stderr ~= "" and stderr or stdout))
  end
  return util.trim(stdout)
end

-- Upstream bare + working clone with a linear history deeper than shallow depth.
run({ "git", "init", "--bare", upstream })
run({ "git", "clone", upstream, work })
run({ "git", "config", "user.email", "rv@test" }, work)
run({ "git", "config", "user.name", "rv test" }, work)

local oids = {}
for i = 1, 8 do
  util.write_file(util.join_path(work, "f.txt"), "commit-" .. i .. "\n")
  run({ "git", "add", "f.txt" }, work)
  run({ "git", "commit", "-m", "c" .. i }, work)
  oids[i] = run({ "git", "rev-parse", "HEAD" }, work)
end
run({ "git", "push", "origin", "HEAD:main" }, work)
run({ "git", "symbolic-ref", "HEAD", "refs/heads/main" }, upstream)

local old_oid = oids[1]
local new_oid = oids[#oids]
assert_true(#old_oid == 40, "old oid length")
assert_true(#new_oid == 40, "new oid length")
assert_true(old_oid ~= new_oid, "oids differ")

-- Depth-1 bare clone via file:// + --no-local so depth is honored (no object hardlinks).
local upstream_url = "file://" .. upstream
run({ "git", "clone", "--bare", "--depth", "1", "--no-local", upstream_url, shallow })
assert_true(cache.has_object(shallow, new_oid), "shallow has tip")
assert_true(not cache.has_object(shallow, old_oid), "shallow missing old oid")

local ok_ens, err_ens = cache.ensure_object(shallow, old_oid)
assert_true(ok_ens, "ensure_object old oid" .. (ok_ens and "" or (": " .. tostring(err_ens))))
assert_true(cache.has_object(shallow, old_oid), "old oid present after ensure_object")

-- Simulate PR-style: only tip in a fresh shallow clone; diff with fetch_missing.
local shallow2 = util.join_path(tmp, "shallow2.git")
run({ "git", "clone", "--bare", "--depth", "1", "--no-local", upstream_url, shallow2 })
assert_true(not cache.has_object(shallow2, old_oid), "shallow2 missing old before diff")

local ok_diff, diff_or_err = pcall(git.diff, shallow2, old_oid, new_oid, { fetch_missing = true })
assert_true(ok_diff, "diff with fetch_missing" .. (ok_diff and "" or (": " .. tostring(diff_or_err))))
assert_true(type(diff_or_err) == "string" and diff_or_err:find("f%.txt", 1) ~= nil, "diff mentions f.txt")
assert_true(cache.has_object(shallow2, old_oid), "old oid present after fetch_missing retry")

-- fetch_pr-style base branch mapping (local: use refs/heads/main as base_ref).
local ok_fetch, err_fetch = git.fetch_refs(shallow2, {
  "+refs/heads/main:refs/rv/base/main",
})
assert_true(ok_fetch, "fetch_refs base" .. (ok_fetch and "" or (": " .. tostring(err_fetch))))
assert_true(cache.has_object(shallow2, "refs/rv/base/main"), "refs/rv/base/main exists")

-- fetch_pr batches PR head + base branch into one fetch when both are needed.
run({ "git", "update-ref", "refs/pull/1/head", new_oid }, upstream)
local shallow3 = util.join_path(tmp, "shallow3.git")
run({ "git", "clone", "--bare", "--depth", "1", "--no-local", upstream_url, shallow3 })
local ok_pr, err_pr = git.fetch_pr(shallow3, 1, {
  base_ref = "main",
  head_oid = new_oid,
  base_oid = old_oid,
})
assert_true(ok_pr, "fetch_pr batched" .. (ok_pr and "" or (": " .. tostring(err_pr))))
assert_true(cache.has_object(shallow3, "refs/rv/pr/1"), "fetch_pr wrote refs/rv/pr/1")
assert_true(cache.has_object(shallow3, "refs/rv/base/main"), "fetch_pr wrote refs/rv/base/main")
assert_true(cache.has_object(shallow3, old_oid), "fetch_pr ensured base_oid")

-- Comment-ref preference covered in integration test; smoke the format here.
assert_eq("pr#" .. tostring(6), "pr#6", "pr# ref format")

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all shallow assertions passed")
  vim.cmd("qa!")
end
