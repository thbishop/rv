-- nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_integration_locator.lua

local model_mod = require("rv.diff.model")
local render = require("rv.diff.render")
local review = require("rv.review")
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
    },
  },
})

comment.clear()

local ok_open = pcall(review.open_model, fake, { mode = "unified" })
assert_true(ok_open, "review.open_model accepts prebuilt model")

local main = review.get_state().main_bufnr
assert_true(type(main) == "number" and vim.api.nvim_buf_is_valid(main), "review main buffer created")
assert_true(comment.get_review_buf() == main, "comment review buf wired to main")

-- Find a hunk body line with new_line metadata (must differ from buffer lnum).
local buf_line, meta_new, meta_file
local all = render.get_all_meta(main)
for lnum, meta in pairs(all) do
  if meta.kind == "line" and meta.new_line and meta.file == "lua/rv/init.lua" then
    local text = (vim.api.nvim_buf_get_lines(main, lnum - 1, lnum, false)[1]) or ""
    if text:sub(1, 1) == "+" and meta.new_line == 2 then
      buf_line = lnum
      meta_new = meta.new_line
      meta_file = meta.file
      break
    end
  end
end

assert_true(buf_line ~= nil, "found + line with new_line=2 metadata")
assert_true(buf_line ~= meta_new, "buffer line differs from new-file line")

-- Simulate visual selection on that buffer line and add via locator path.
vim.api.nvim_set_current_buf(main)
vim.api.nvim_win_set_buf(0, main)
pcall(vim.api.nvim_win_set_cursor, 0, { buf_line, 0 })

local c = comment.add({
  bufnr = main,
  start_line = buf_line,
  end_line = buf_line,
  body = "locator should use file line",
})

assert_true(c.file == meta_file, "comment file from metadata")
assert_true(c.start_line == meta_new, "comment.start_line is NEW file line from metadata")
assert_true(c.start_line ~= buf_line, "comment.start_line is not unified-buffer line")
assert_true(c.side == "new", "comment side is new")
assert_true(c.target_id == "local:main...feature", "comment target_id from metadata")
assert_true(c.ref == "feature", "comment ref from target head")
assert_true(c.code:find("review", 1, true) ~= nil, "comment code extracted from buffer")

-- Decorations refresh without error after save
local ok_refresh = pcall(comment.refresh_decorations)
assert_true(ok_refresh, "refresh_decorations after add")

comment.clear()
assert_true(#comment.list() == 0, "comments cleared")

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all assertions passed")
  vim.cmd("qa!")
end
