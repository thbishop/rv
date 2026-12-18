-- Toggle mode + edit comment under cursor.
local review = require("rv.review")
local comment = require("rv.comment")
local model_mod = require("rv.diff.model")
local render = require("rv.diff.render")

local failed = 0
local function ok(cond, msg)
  if cond then
    print("ok: " .. msg)
  else
    failed = failed + 1
    print("FAIL: " .. msg)
  end
end

comment.clear()

local model = model_mod.build({
  {
    target = {
      id = "local:main...feature",
      kind = "local_branch",
      raw = "main...feature",
      label = "main...feature",
      base = "main",
      head = "feature",
    },
    status = "ready",
    base = "main",
    head = "feature",
    files = {
      {
        path = "foo.lua",
        old_path = "foo.lua",
        new_path = "foo.lua",
        status = "M",
        hunks = {
          {
            id = "h1",
            old_start = 1,
            old_count = 1,
            new_start = 1,
            new_count = 2,
            header = "@@ -1,1 +1,2 @@",
            lines = {
              { type = " ", text = "keep", old_line = 1, new_line = 1 },
              { type = "+", text = "added", new_line = 2 },
            },
          },
        },
      },
    },
  },
})

review.open_model(model)
ok(review.get_mode() == "unified", "starts unified")
ok(review.toggle_mode() == "tree", "toggle to tree")
ok(review.get_mode() == "tree", "mode is tree")
ok(review.toggle_mode() == "unified", "toggle back to unified")

local buf = review.get_state().main_bufnr
ok(type(buf) == "number" and vim.api.nvim_buf_is_valid(buf), "main buf")

-- Find a + line with new_line=2
local hit_lnum
for lnum = 1, vim.api.nvim_buf_line_count(buf) do
  local meta = render.get_meta(buf, lnum)
  if meta and meta.kind == "line" and meta.new_line == 2 then
    hit_lnum = lnum
    break
  end
end
ok(hit_lnum ~= nil, "found new_line=2 buffer line")

vim.api.nvim_set_current_buf(buf)
vim.api.nvim_win_set_cursor(0, { hit_lnum, 0 })

local c = comment.add({
  file = "foo.lua",
  start_line = 2,
  end_line = 2,
  side = "new",
  target_id = "local:main...feature",
  body = "edit me",
  code = "added",
})
ok(c ~= nil and c.id ~= nil, "comment added")
comment.set_review_buf(buf)
comment.refresh_decorations()

local hits = comment.find_at_cursor(buf)
ok(#hits >= 1, "find_at_cursor hits")
ok(hits[1].id == c.id, "find_at_cursor id matches")
ok(hits[1].body == "edit me", "find_at_cursor body")

-- edit() opens float; save via store update path already tested — call edit_under_cursor
-- and verify it selects the right id (float open is enough; close without save)
local edited = false
local orig_edit = comment.edit
comment.edit = function(id)
  edited = (id == c.id)
end
ok(comment.edit_under_cursor() == true, "edit_under_cursor returns true")
ok(edited, "edit_under_cursor targeted comment id")
comment.edit = orig_edit

comment.clear()

if failed > 0 then
  print(failed .. " FAIL")
  vim.cmd("cquit 1")
else
  print("all assertions passed")
  vim.cmd("qa!")
end
