-- Local range E2E: create fixture repo, open HEAD~1...HEAD, comment, yank.
-- Prefer: tests/manual/e2e_local.sh
-- Or: nvim --headless -u NONE -c "set rtp+=/Users/tbishop/dev/github.com/thbishop/rv" -l tests/manual/test_e2e_local.lua

local plugin_root = vim.fn.fnamemodify(
  debug.getinfo(1, "S").source:sub(2),
  ":p:h:h:h"
)

local failures = 0

local function assert_true(cond, msg)
  if not cond then
    failures = failures + 1
    io.stderr:write("FAIL: " .. msg .. "\n")
  else
    print("ok: " .. msg)
  end
end

---@return string
local function make_fixture()
  local dir = string.format("/tmp/rv-e2e-local-%d", vim.fn.getpid())
  vim.fn.delete(dir, "rf")
  vim.fn.mkdir(dir, "p")

  local function git(args)
    local r = vim.system(vim.list_extend({ "git", "-C", dir }, args), { text = true }):wait()
    if r.code ~= 0 then
      error(string.format("git %s failed: %s", table.concat(args, " "), r.stderr or ""))
    end
    return r.stdout or ""
  end

  git({ "init" })
  git({ "config", "user.email", "rv-e2e@example.com" })
  git({ "config", "user.name", "rv e2e" })

  local path = dir .. "/changed.txt"
  vim.fn.writefile({ "line one", "line two" }, path)
  git({ "add", "changed.txt" })
  git({ "commit", "-m", "first" })

  vim.fn.writefile({ "line one", "line two changed", "line three" }, path)
  git({ "add", "changed.txt" })
  git({ "commit", "-m", "second" })

  return dir
end

local fixture = make_fixture()
print("fixture: " .. fixture)
vim.cmd("lcd " .. vim.fn.fnameescape(fixture))

-- Ensure plugin on rtp when launched via -l without -c set rtp+=
if not package.loaded["rv"] then
  vim.opt.rtp:prepend(plugin_root)
end

local rv = require("rv")
local review = require("rv.review")
local comment = require("rv.comment")
local target = require("rv.target")

-- Prefer three-dot local_branch form; also accept two-dot range
local spec = "HEAD~1...HEAD"
local parsed = target.parse(spec)
assert_true(parsed.kind == "local_branch" or parsed.kind == "range", "parse kind local: " .. tostring(parsed.kind))
assert_true(type(parsed.local_path) == "string", "parse sets local_path")

local ok_open, err_open = pcall(rv.open, { targets = { spec } })
assert_true(ok_open, "rv.open" .. (ok_open and "" or (": " .. tostring(err_open))))

local waited = vim.wait(5000, function()
  local st = review.get_state()
  if not st or not st.main_bufnr or not vim.api.nvim_buf_is_valid(st.main_bufnr) then
    return false
  end
  local td = st.model and st.model.targets and st.model.targets[1]
  return td and (td.status == "ready" or td.status == "error")
end, 50)

assert_true(waited, "async load finished within timeout")

local st = review.get_state()
local buf = st.main_bufnr
assert_true(type(buf) == "number" and vim.api.nvim_buf_is_valid(buf), "review buffer exists")
assert_true(vim.bo[buf].filetype == "rv" or vim.bo[buf].buftype == "nofile", "filetype rv or buftype nofile")

local td = st.model.targets[1]
if td.status == "error" then
  assert_true(false, "target load error: " .. tostring(td.error))
else
  assert_true(td.status == "ready", "target status ready")
end

local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
local text = table.concat(lines, "\n")
assert_true(
  text:find("changed%.txt", 1) ~= nil or text:find("@@", 1, true) ~= nil or text:find("^+", 1) ~= nil,
  "buffer has filename or diff markers"
)
assert_true(#lines > 1, "buffer has content")

-- Programmatic comment (skip float)
comment.set_review_buf(buf)
local c = comment.add({
  file = "changed.txt",
  start_line = 2,
  end_line = 2,
  body = "e2e local comment",
  code = "line two changed",
  side = "new",
})
assert_true(c ~= nil and c.body == "e2e local comment", "comment.add succeeded")

local md = comment.yank_markdown()
assert_true(type(md) == "string" and #md > 0, "yank markdown non-empty")
assert_true(md:find("e2e local comment", 1, true) ~= nil, "yank contains comment body")
assert_true(vim.fn.getreg("+"):find("e2e local comment", 1, true) ~= nil, "register + set")

-- Also exercise two-dot range form on same fixture
do
  comment.clear()
  local range_spec = "HEAD~1..HEAD"
  local ok_r, err_r = pcall(rv.open, { targets = { range_spec } })
  assert_true(ok_r, "rv.open range" .. (ok_r and "" or (": " .. tostring(err_r))))
  local waited_r = vim.wait(5000, function()
    local s2 = review.get_state()
    local t2 = s2.model and s2.model.targets and s2.model.targets[1]
    return t2 and (t2.status == "ready" or t2.status == "error")
  end, 50)
  assert_true(waited_r, "range async load finished")
  local t2 = review.get_state().model.targets[1]
  if t2.status == "error" then
    assert_true(false, "range load error: " .. tostring(t2.error))
  else
    local text2 = table.concat(vim.api.nvim_buf_get_lines(review.get_state().main_bufnr, 0, -1, false), "\n")
    assert_true(text2:find("changed%.txt", 1) ~= nil or text2:find("@@", 1, true) ~= nil, "range buffer has diff")
  end
end

-- Cleanup fixture
pcall(vim.fn.delete, fixture, "rf")

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all e2e assertions passed")
  vim.cmd("qa!")
end
