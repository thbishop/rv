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

-- PR targets should export ref as pr#N (not raw OID).
local pr_model = model_mod.build({
  {
    target = {
      id = "pr:octocat/Hello-World#6",
      kind = "pr",
      number = 6,
      owner = "octocat",
      repo = "Hello-World",
      label = "octocat/Hello-World#6",
      raw = "octocat/Hello-World#6",
      base = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      head = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    },
    status = "ready",
    repo_path = "/tmp/fake",
    base = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    head = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    files = {
      {
        path = "README",
        status = "modified",
        hunks = {
          {
            id = "h1",
            header = "@@ -1 +1 @@",
            old_start = 1,
            old_count = 1,
            new_start = 1,
            new_count = 1,
            lines = {
              { type = "-", text = "old", old_line = 1 },
              { type = "+", text = "new", new_line = 1 },
            },
          },
        },
      },
    },
  },
})

local ok_pr = pcall(review.open_model, pr_model, { mode = "unified" })
assert_true(ok_pr, "open_model PR target")
local pr_buf = review.get_state().main_bufnr
local pr_line
local pr_meta_all = render.get_all_meta(pr_buf)
for lnum, meta in pairs(pr_meta_all) do
  if meta.kind == "line" and meta.new_line then
    pr_line = lnum
    break
  end
end
assert_true(pr_line ~= nil, "PR model has line meta")
local cpr = comment.add({
  bufnr = pr_buf,
  start_line = pr_line,
  end_line = pr_line,
  body = "pr ref check",
})
assert_true(cpr.ref == "pr#6", "PR comment ref is pr#N not OID")
assert_true(cpr.repo == "octocat/Hello-World", "PR comment repo")

comment.clear()

-- Multi-file selection: locator stops at first file boundary.
do
  local multi = model_mod.build({
    {
      target = {
        id = "local:multi",
        kind = "local_branch",
        label = "multi",
        raw = "multi",
        base = "main",
        head = "feature",
      },
      status = "ready",
      repo_path = "/tmp/fake",
      base = "main",
      head = "feature",
      files = {
        {
          path = "a.lua",
          status = "modified",
          hunks = {
            {
              id = "ha",
              header = "@@ -1 +1 @@",
              old_start = 1,
              old_count = 1,
              new_start = 1,
              new_count = 1,
              lines = {
                { type = "+", text = "aaa", new_line = 1 },
              },
            },
          },
        },
        {
          path = "b.lua",
          status = "modified",
          hunks = {
            {
              id = "hb",
              header = "@@ -1 +1 @@",
              old_start = 1,
              old_count = 1,
              new_start = 1,
              new_count = 1,
              lines = {
                { type = "+", text = "bbb", new_line = 1 },
              },
            },
          },
        },
      },
    },
  })
  assert_true(pcall(review.open_model, multi, { mode = "unified" }), "open multi-file model")
  local mbuf = review.get_state().main_bufnr
  local line_a, line_b
  for lnum, meta in pairs(render.get_all_meta(mbuf)) do
    if meta.kind == "line" and meta.file == "a.lua" and meta.new_line then
      line_a = lnum
    elseif meta.kind == "line" and meta.file == "b.lua" and meta.new_line then
      line_b = lnum
    end
  end
  assert_true(line_a ~= nil and line_b ~= nil and line_a < line_b, "found a.lua then b.lua lines")
  local loc = comment.get_locator()(mbuf, line_a, line_b)
  assert_true(loc.file == "a.lua", "multi-file locator stays on first file")
  assert_true(loc.code:find("bbb", 1, true) == nil, "multi-file locator excludes second file code")
end

comment.clear()

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all assertions passed")
  vim.cmd("qa!")
end

