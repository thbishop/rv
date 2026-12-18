-- nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_model_lines.lua

local model = require("rv.diff.model")

local failures = 0

local function assert_eq(a, b, msg)
  if a ~= b then
    failures = failures + 1
    io.stderr:write(string.format("FAIL: %s (got %s, want %s)\n", msg, vim.inspect(a), vim.inspect(b)))
  else
    print("ok: " .. msg)
  end
end

local function assert_true(cond, msg)
  if not cond then
    failures = failures + 1
    io.stderr:write("FAIL: " .. msg .. "\n")
  else
    print("ok: " .. msg)
  end
end

-- Off-by-one: assign before increment.
local files = model.normalize_files({
  {
    path = "a.lua",
    hunks = {
      {
        old_start = 1,
        old_count = 3,
        new_start = 1,
        new_count = 4,
        header = "",
        lines = {
          " line1",
          "-line2",
          "+line2 changed",
          " line3",
          "+line4",
          "\\ No newline at end of file",
        },
      },
    },
  },
})

local h = files[1].hunks[1]
assert_eq(h.header, "@@ -1,3 +1,4 @@", "empty header rebuilt to full @@")
assert_eq(h.lines[1].old_line, 1, "first context old_line=1")
assert_eq(h.lines[1].new_line, 1, "first context new_line=1")
assert_eq(h.lines[2].old_line, 2, "delete old_line=2")
assert_true(h.lines[2].new_line == nil, "delete has no new_line")
assert_eq(h.lines[3].new_line, 2, "add new_line=2")
assert_eq(h.lines[4].old_line, 3, "second context old_line=3")
assert_eq(h.lines[4].new_line, 3, "second context new_line=3")
assert_eq(h.lines[5].new_line, 4, "second add new_line=4")
assert_eq(h.lines[6].type, "\\", "no-newline marker type")
assert_true(h.lines[6].old_line == nil and h.lines[6].new_line == nil, "no-newline not numbered")

-- Pre-numbered table entries preserved (no double +1).
local preserved = model.normalize_files({
  {
    path = "b.lua",
    hunks = {
      {
        old_start = 5,
        old_count = 1,
        new_start = 5,
        new_count = 1,
        header = "@@ -5,1 +5,1 @@",
        lines = {
          { type = " ", text = "x", old_line = 5, new_line = 5 },
        },
      },
    },
  },
})
assert_eq(preserved[1].hunks[1].lines[1].old_line, 5, "preserved old_line stays 5")
assert_eq(preserved[1].hunks[1].lines[1].new_line, 5, "preserved new_line stays 5")

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all assertions passed")
  vim.cmd("qa!")
end
