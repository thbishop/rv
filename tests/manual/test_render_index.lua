-- nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_render_index.lua

local model_mod = require("rv.diff.model")
local render = require("rv.diff.render")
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

local tid = "local:main...feature"
local fake = model_mod.build({
  {
    target = {
      id = tid,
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

local buf = vim.api.nvim_create_buf(false, true)
vim.bo[buf].buftype = "nofile"
vim.bo[buf].filetype = "rv"

local count = render.render(buf, fake, { title = "rv review" })
assert_true(count > 0, "render produced lines")
assert_true(type(render.lookup_line) == "function", "lookup_line exported")

-- Discover expected buffer line for new_line=2 via meta scan (ground truth).
local expected_buf
local all = render.get_all_meta(buf)
for lnum, meta in pairs(all) do
  if meta.kind == "line" and meta.file == "lua/rv/init.lua" and meta.new_line == 2 then
    expected_buf = lnum
    break
  end
end
assert_true(expected_buf ~= nil, "ground-truth meta has new_line=2")

local got = render.lookup_line(buf, {
  target_id = tid,
  file = "lua/rv/init.lua",
  side = "new",
  line = 2,
})
assert_true(got == expected_buf, "lookup_line returns expected buf line for new_line=2")

local old_got = render.lookup_line(buf, {
  target_id = tid,
  file = "lua/rv/init.lua",
  side = "old",
  line = 2,
})
assert_true(type(old_got) == "number", "lookup_line finds old_line=2")

local missing = render.lookup_line(buf, {
  target_id = tid,
  file = "lua/rv/init.lua",
  side = "new",
  line = 999,
})
assert_true(missing == nil, "lookup_line returns nil for unknown line")

-- Decorations refresh with 2 comments must not error.
comment.clear()
comment.set_review_buf(buf)
comment.add({
  file = "lua/rv/init.lua",
  start_line = 2,
  end_line = 2,
  side = "new",
  target_id = tid,
  code = "-- review",
  body = "index comment one",
})
comment.add({
  file = "lua/rv/init.lua",
  start_line = 3,
  end_line = 3,
  side = "new",
  target_id = tid,
  code = "return M",
  body = "index comment two",
})
assert_true(#comment.list() == 2, "two comments stored")

local ok_refresh = pcall(comment.refresh_decorations)
assert_true(ok_refresh, "refresh_decorations with 2 comments does not error")

-- Secondary indexes used by nav helpers
assert_true(render.find_hunk_line(buf, "h1") ~= nil, "find_hunk_line via index")
assert_true(render.find_file_line(buf, tid, "lua/rv/init.lua") ~= nil, "find_file_line via index")
assert_true(render.find_target_line(buf, tid) ~= nil, "find_target_line via index")

comment.clear()

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all assertions passed")
  vim.cmd("qa!")
end
