-- Bare clone without fetch refspec: branch fetch must create durable refs.
-- No network. nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_compare_fetch.lua

local util = require("rv.util")
local cache = require("rv.cache")
local git = require("rv.git")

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
local bare = util.join_path(tmp, "bare.git")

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

util.write_file(util.join_path(work, "a.txt"), "main\n")
run({ "git", "add", "a.txt" }, work)
run({ "git", "commit", "-m", "main1" }, work)
run({ "git", "branch", "-M", "main" }, work)
local main_oid = run({ "git", "rev-parse", "HEAD" }, work)
run({ "git", "push", "-u", "origin", "main" }, work)

run({ "git", "checkout", "-b", "feat" }, work)
util.write_file(util.join_path(work, "a.txt"), "feat\n")
run({ "git", "add", "a.txt" }, work)
run({ "git", "commit", "-m", "feat1" }, work)
local feat_oid = run({ "git", "rev-parse", "HEAD" }, work)
run({ "git", "push", "-u", "origin", "feat" }, work)

-- Shallow bare with no remote.origin.fetch (FETCH_HEAD-only trap).
local upstream_url = "file://" .. upstream
run({ "git", "clone", "--bare", "--depth", "1", "--no-local", upstream_url, bare })
-- Drop default fetch refspec so a plain branch fetch would only update FETCH_HEAD.
util.system({ "git", "-C", bare, "config", "--unset-all", "remote.origin.fetch" })
local fetch_cfg, _, fetch_code = util.system({
  "git",
  "-C",
  bare,
  "config",
  "--get",
  "remote.origin.fetch",
})
assert_true(fetch_code ~= 0 or util.trim(fetch_cfg) == "", "no remote.origin.fetch refspec")

-- Plain `git fetch origin feat` would only touch FETCH_HEAD; our API must pin refs.
local ok_feat, err_feat, oid_feat = cache.fetch(bare, { "origin", "feat" })
assert_true(ok_feat, "fetch feat" .. (ok_feat and "" or (": " .. tostring(err_feat))))
local dest_feat = run({ "git", "-C", bare, "rev-parse", "--verify", "refs/rv/ref/feat" })
assert_eq(dest_feat, feat_oid, "refs/rv/ref/feat == feat tip")
assert_true(oid_feat == nil or oid_feat == feat_oid, "fetch returned feat oid")
assert_true(cache.has_object(bare, "feat"), "plain name feat resolves")

-- Drop local main so ensure_object must fetch (not short-circuit on clone tip).
util.system({ "git", "-C", bare, "update-ref", "-d", "refs/heads/main" })
assert_true(not cache.has_object(bare, "main"), "main unresolved before ensure_object")

local ok_main, err_main = cache.ensure_object(bare, "main")
assert_true(ok_main, "ensure_object main" .. (ok_main and "" or (": " .. tostring(err_main))))
local dest_main = run({ "git", "-C", bare, "rev-parse", "--verify", "refs/rv/ref/main" })
assert_eq(dest_main, main_oid, "refs/rv/ref/main == main tip")
assert_true(cache.has_object(bare, "main"), "plain name main resolves")

local ok_diff, diff_or_err = pcall(git.diff, bare, "main", "feat", { three_dot = true })
assert_true(ok_diff, "git diff main...feat" .. (ok_diff and "" or (": " .. tostring(diff_or_err))))
assert_true(type(diff_or_err) == "string" and diff_or_err:find("a%.txt", 1) ~= nil, "diff mentions a.txt")

-- cow_clone git fallback must restore network-capable origin URL.
local tmpl = util.join_path(tmp, "tmpl.git")
run({ "git", "clone", "--bare", "--no-local", upstream_url, tmpl })
run({ "git", "-C", tmpl, "remote", "set-url", "origin", upstream_url })
local cow_dst = util.join_path(tmp, "cow-from-git.git")
-- Force git clone path by using a dst where we spy origin after cow_clone.
-- Prefer exercising fixup: clone --local then set-url from template origin.
local ok_cow, err_cow = cache.cow_clone(tmpl, cow_dst)
assert_true(ok_cow, "cow_clone" .. (ok_cow and "" or (": " .. tostring(err_cow))))
local origin = run({ "git", "-C", cow_dst, "config", "--get", "remote.origin.url" })
-- APFS cp -c copies config; git fallback must set-url. Either way origin should be usable.
assert_true(origin ~= "" and origin ~= nil, "cow origin non-empty")
assert_true(
  origin:find("upstream%.git", 1) ~= nil or origin == upstream_url or origin:find("^file:", 1) ~= nil,
  "cow origin points at upstream-ish url: " .. tostring(origin)
)

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all compare fetch assertions passed")
  vim.cmd("qa!")
end
