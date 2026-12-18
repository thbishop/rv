-- Multi-line signs + virt_lines under block + quickfix list.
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
        status = "M",
        hunks = {
          {
            id = "h1",
            header = "@@ -1,1 +1,3 @@",
            old_start = 1,
            old_count = 1,
            new_start = 1,
            new_count = 3,
            lines = {
              { type = " ", text = "a", old_line = 1, new_line = 1 },
              { type = "+", text = "b", new_line = 2 },
              { type = "+", text = "c", new_line = 3 },
            },
          },
        },
      },
    },
  },
})

review.open_model(model)
local buf = review.get_state().main_bufnr
ok(buf ~= nil, "review buf")
comment.set_review_buf(buf)

local l2, l3
for lnum = 1, vim.api.nvim_buf_line_count(buf) do
  local meta = render.get_meta(buf, lnum)
  if meta and meta.kind == "line" and meta.new_line == 2 then
    l2 = lnum
  end
  if meta and meta.kind == "line" and meta.new_line == 3 then
    l3 = lnum
  end
end
ok(l2 ~= nil and l3 ~= nil, "found buffer lines for new 2/3")

comment.add({
  file = "foo.lua",
  start_line = 2,
  end_line = 3,
  side = "new",
  target_id = "local:main...feature",
  body = "covers two lines",
  code = "b\nc",
})
comment.refresh_decorations()

local lines = comment._buffer_lines_for_comment(buf, comment.list()[1])
ok(#lines >= 2, "buffer_lines covers >=2: " .. #lines)
ok(vim.tbl_contains(lines, l2) and vim.tbl_contains(lines, l3), "includes both mapped lines")

local marks = vim.api.nvim_buf_get_extmarks(buf, comment._NS, 0, -1, { details = true })
local sign_rows = {}
local virt_below_row = nil
for _, m in ipairs(marks) do
  local row = m[2]
  local det = m[4] or {}
  if det.sign_text then
    sign_rows[row] = true
  end
  if det.virt_lines and #det.virt_lines > 0 then
    virt_below_row = row
  end
end
ok(sign_rows[l2 - 1] == true, "sign on first covered line")
ok(sign_rows[l3 - 1] == true, "sign on second covered line")
ok(virt_below_row == (l3 - 1), "virt_lines under last covered line")

-- quickfix
comment.open_list()
local qf = vim.fn.getqflist({ title = 1, items = 0 })
ok(qf.title == "rv comments", "qf title")
ok(#vim.fn.getqflist() >= 1, "qf has items")
vim.cmd("cclose")

comment.clear()
if failed > 0 then
  print(failed .. " FAIL")
  vim.cmd("cquit 1")
else
  print("all assertions passed")
  vim.cmd("qa!")
end
