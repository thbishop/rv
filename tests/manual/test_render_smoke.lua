-- nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_render_smoke.lua

local model_mod = require("rv.diff.model")
local render = require("rv.diff.render")
local review = require("rv.review")

local failures = 0

local function assert_true(cond, msg)
  if not cond then
    failures = failures + 1
    io.stderr:write("FAIL: " .. msg .. "\n")
  else
    print("ok: " .. msg)
  end
end

local fake = model_mod.build({
  {
    target = {
      id = "local:main...feature",
      kind = "local_branch",
      label = "main...feature",
      raw = "main...feature",
      base = "main",
      head = "feature",
    },
    status = "ready",
    repo_path = "/tmp/fake",
    base = "main",
    head = "feature",
    files = {
      {
        path = "lua/rv/init.lua",
        status = "modified",
        hunks = {
          {
            id = "h1",
            header = "@@ -1,3 +1,4 @@",
            old_start = 1,
            old_count = 3,
            new_start = 1,
            new_count = 4,
            lines = {
              { type = " ", text = "local M = {}", old_line = 1, new_line = 1 },
              { type = "-", text = "return M", old_line = 2 },
              { type = "+", text = "-- review", new_line = 2 },
              { type = "+", text = "return M", new_line = 3 },
            },
          },
        },
      },
      {
        path = "README.md",
        status = "added",
        hunks = {
          {
            id = "h2",
            header = "@@ -0,0 +1,2 @@",
            old_start = 0,
            old_count = 0,
            new_start = 1,
            new_count = 2,
            lines = {
              { type = "+", text = "# rv", new_line = 1 },
              { type = "+", text = "Neovim review", new_line = 2 },
            },
          },
        },
      },
    },
  },
})

assert_true(#fake.files == 2, "model indexes 2 files")
assert_true(#fake.hunks == 2, "model indexes 2 hunks")

local buf = vim.api.nvim_create_buf(false, true)
vim.bo[buf].buftype = "nofile"
vim.bo[buf].filetype = "rv"

local count = render.render(buf, fake, { title = "rv review" })
local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)

assert_true(count > 0, "render line count > 0")
assert_true(#lines > 0, "buffer has lines")

local text = table.concat(lines, "\n")
assert_true(text:find("# main%.%.%.feature", 1) ~= nil or text:find("# main...feature", 1, true) ~= nil, "target header present")
assert_true(text:find("## lua/rv/init.lua", 1, true) ~= nil, "file header init.lua present")
assert_true(text:find("## README.md", 1, true) ~= nil, "file header README present")
assert_true(text:find("@@ %-1,3 %+1,4 @@", 1) ~= nil or text:find("@@ -1,3 +1,4 @@", 1, true) ~= nil, "hunk header present")

local meta = render.get_meta(buf, 1)
assert_true(meta ~= nil, "line 1 has meta")

-- open_model helper should not error
local ok_open = pcall(review.open_model, fake, { mode = "unified" })
assert_true(ok_open, "review.open_model accepts prebuilt model")

local main = review.get_state().main_bufnr
assert_true(type(main) == "number" and vim.api.nvim_buf_is_valid(main), "review main buffer created")
local review_lines = vim.api.nvim_buf_get_lines(main, 0, -1, false)
assert_true(#review_lines > 0, "review buffer rendered")
assert_true(table.concat(review_lines, "\n"):find("## README.md", 1, true) ~= nil, "review buffer has README header")

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all assertions passed")
  vim.cmd("qa!")
end
