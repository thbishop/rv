-- Manual target parse smoke test.
-- nvim --headless -u NONE -c "set rtp+=/Users/tbishop/dev/github.com/thbishop/rv" -l tests/manual/test_target.lua

local target = require("rv.target")

local failed = 0

local function check(name, cond, detail)
  if cond then
    print("OK  " .. name)
  else
    failed = failed + 1
    print("FAIL " .. name .. (detail and (": " .. detail) or ""))
  end
end

-- PR URL
do
  local t = target.parse("https://github.com/owner/repo/pull/123")
  check("PR URL kind", t.kind == "pr")
  check("PR URL id", t.id == "pr:github.com/owner/repo#123", t.id)
  check("PR URL fields", t.owner == "owner" and t.repo == "repo" and t.number == 123)
  check("PR URL host", t.host == "github.com")
end

-- owner/repo#N
do
  local t = target.parse("thbishop/rv#42")
  check("PR shorthand kind", t.kind == "pr")
  check("PR shorthand id", t.id == "pr:github.com/thbishop/rv#42", t.id)
  check("PR shorthand number", t.number == 42)
end

-- table PR
do
  local t = target.parse({ kind = "pr", owner = "a", repo = "b", number = 7 })
  check("PR table id", t.id == "pr:github.com/a/b#7", t.id)
end

-- local branch form
do
  local t = target.parse("main...feature")
  check("local branch kind", t.kind == "local_branch")
  check("local branch id", t.id == "local:main...feature", t.id)
  check("local branch base/head", t.base == "main" and t.head == "feature")
  check("local branch path", type(t.local_path) == "string" and t.local_path ~= "")
end

-- local branch names with slashes (common remotes / topic branches)
do
  local t = target.parse("origin/main...HEAD")
  check("slash base kind", t.kind == "local_branch", tostring(t.kind or t))
  check("slash base fields", t.base == "origin/main" and t.head == "HEAD")
  local t2 = target.parse("main...feat/login")
  check("slash head kind", t2.kind == "local_branch")
  check("slash head fields", t2.base == "main" and t2.head == "feat/login")
  -- remote compare still wins over local when owner/repo:base...head
  local c = target.parse("owner/repo:main...feat/login")
  check("compare still remote", c.kind == "compare", tostring(c.kind))
  check("compare head keeps slash", c.head == "feat/login")
end

-- commit sha
do
  local t = target.parse("abc1234")
  check("commit kind", t.kind == "commit")
  check("commit id", t.id == "commit:abc1234", t.id)
  check("commit head", t.head == "abc1234")
end

-- remote compare
do
  local t = target.parse("owner/repo:main...topic")
  check("compare kind", t.kind == "compare")
  check("compare id", t.id == "compare:github.com/owner/repo:main...topic", t.id)
end

-- range
do
  local t = target.parse("abc1234~3..abc1234")
  check("range kind", t.kind == "range")
  check("range base/head", t.base == "abc1234~3" and t.head == "abc1234")
end

-- bad input
do
  local ok = pcall(target.parse, "not-a-target")
  check("bad input errors", not ok)
end

-- GH_HOST (Enterprise) for shorthand owner/repo#N
do
  local prev = vim.env.GH_HOST
  vim.env.GH_HOST = "ghe.example.com"
  local t = target.parse("acme/widgets#9")
  check("GH_HOST shorthand host", t.host == "ghe.example.com", t.host)
  check("GH_HOST shorthand id", t.id == "pr:ghe.example.com/acme/widgets#9", t.id)
  local c = target.parse("acme/widgets:main...topic")
  check("GH_HOST compare host", c.host == "ghe.example.com", c.host)
  -- URL host still wins over GH_HOST
  local u = target.parse("https://github.com/owner/repo/pull/1")
  check("URL host overrides GH_HOST", u.host == "github.com", u.host)
  -- scheme/path normalized
  vim.env.GH_HOST = "https://ghe.example.com/api/v3"
  local n = require("rv.util").gh_host()
  check("GH_HOST normalized", n == "ghe.example.com", n)
  vim.env.GH_HOST = prev
end

if failed > 0 then
  print(string.format("%d FAIL", failed))
  vim.cmd("cquit 1")
else
  print("all OK")
  vim.cmd("qa!")
end
