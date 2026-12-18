-- nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_comments.lua

local comment = require("rv.comment")

local failures = 0

local function assert_true(cond, msg)
  if not cond then
    failures = failures + 1
    io.stderr:write("FAIL: " .. msg .. "\n")
  else
    print("ok: " .. msg)
  end
end

-- Scratch buffer with fake code
local buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(buf, "fake/review.lua")
vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
  "local M = {}",
  "function M.hello()",
  '  return "world"',
  "end",
  "return M",
})
vim.api.nvim_set_current_buf(buf)
comment.set_review_buf(buf)

-- Ensure default locator works (no set_locator)
local loc = comment.get_locator()(buf, 2, 3)
assert_true(loc.file:find("fake/review.lua") ~= nil, "default locator file")
assert_true(loc.start_line == 2 and loc.end_line == 3, "default locator lines")
assert_true(loc.code:find("function M.hello") ~= nil, "default locator code")

-- Add two comments via comment.add
local c1 = comment.add({
  bufnr = buf,
  start_line = 2,
  end_line = 3,
  body = "first comment about hello",
  repo = "thbishop/rv",
  ref = "pr#1",
})
assert_true(type(c1.id) == "string" and #c1.id > 0, "c1 has id")
assert_true(c1.body == "first comment about hello", "c1 body")
assert_true(c1.file:find("fake/review.lua") ~= nil, "c1 file from locator")

local c2 = comment.add({
  file = "fake/review.lua",
  start_line = 5,
  end_line = 5,
  code = "return M",
  body = "second comment on return",
  side = "new",
})
assert_true(c2.start_line == 5, "c2 start_line")

local list = comment.list()
assert_true(#list == 2, "list length is 2")

local md = comment.to_markdown()
assert_true(md:find("# rv review comments", 1, true) ~= nil, "markdown header")
assert_true(md:find("fake/review.lua", 1, true) ~= nil, "markdown contains file")
assert_true(md:find("lines: 2%-3") ~= nil or md:find("lines: 2-3", 1, true) ~= nil, "markdown contains lines")
assert_true(md:find("first comment about hello", 1, true) ~= nil, "markdown contains body 1")
assert_true(md:find("second comment on return", 1, true) ~= nil, "markdown contains body 2")
assert_true(md:find("### code", 1, true) ~= nil, "markdown has code section")
assert_true(md:find("### comment", 1, true) ~= nil, "markdown has comment section")
assert_true(md:find("## 1. ", 1, true) ~= nil, "markdown heading includes index and location")
assert_true(md:find("thbishop/rv @ pr#1", 1, true) ~= nil, "markdown heading includes repo @ ref")
assert_true(md:find("- repo: (none)", 1, true) ~= nil, "missing repo rendered as (none)")

-- Yank registers
comment.yank_markdown()
assert_true(vim.fn.getreg("+"):find("first comment", 1, true) ~= nil, "yank + register")
assert_true(vim.fn.getreg("*"):find("second comment", 1, true) ~= nil, "yank * register")

-- Remove one
assert_true(comment.remove(c1.id) == true, "remove c1")
assert_true(#comment.list() == 1, "list length 1 after remove")

-- Clear
comment.clear()
assert_true(#comment.list() == 0, "list empty after clear")
local md_empty = comment.to_markdown()
assert_true(md_empty:find("# rv review comments", 1, true) ~= nil, "empty markdown still has header")
assert_true(md_empty:find("## 1", 1, true) == nil, "empty markdown has no items")

-- set_locator override
comment.set_locator(function(_bufnr, line1, line2)
  return {
    file = "mapped/path.lua",
    start_line = line1 + 10,
    end_line = line2 + 10,
    side = "new",
    repo = "owner/name",
    ref = "branch",
    target_id = "t1",
    code = "mapped code",
  }
end)
local c3 = comment.add({ bufnr = buf, start_line = 1, end_line = 1, body = "mapped" })
assert_true(c3.file == "mapped/path.lua", "locator override file")
assert_true(c3.start_line == 11, "locator override start_line")
assert_true(c3.repo == "owner/name", "locator override repo")
assert_true(c3.code == "mapped code", "locator override code")

comment.clear()

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all assertions passed")
  vim.cmd("qa!")
end
