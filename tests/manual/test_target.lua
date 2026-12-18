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

if failed > 0 then
  print(string.format("%d FAIL", failed))
  vim.cmd("cquit 1")
else
  print("all OK")
  vim.cmd("qa!")
end
