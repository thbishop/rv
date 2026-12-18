-- Side-by-side Diffview-style split: real temp git repo + open_split_at_cursor.
-- nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_split_diff.lua

local plugin_root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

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
  local dir = string.format("/tmp/rv-split-diff-%d", vim.fn.getpid())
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
  git({ "config", "user.email", "rv-split@example.com" })
  git({ "config", "user.name", "rv split" })

  local path = dir .. "/changed.txt"
  vim.fn.writefile({ "line one", "line two", "line three" }, path)
  git({ "add", "changed.txt" })
  git({ "commit", "-m", "first" })

  vim.fn.writefile({ "line one", "line two changed", "line three", "line four" }, path)
  git({ "add", "changed.txt" })
  git({ "commit", "-m", "second" })

  return dir
end

local fixture = make_fixture()
print("fixture: " .. fixture)
vim.cmd("lcd " .. vim.fn.fnameescape(fixture))

if not package.loaded["rv"] then
  vim.opt.rtp:prepend(plugin_root)
end

local rv = require("rv")
local review = require("rv.review")
local split = require("rv.diff.split")
local render = require("rv.diff.render")

rv.setup({ diff = { split = true } })

local ok_open, err_open = pcall(rv.open, { targets = { "HEAD~1...HEAD" }, cwd = fixture })
assert_true(ok_open, "rv.open" .. (ok_open and "" or (": " .. tostring(err_open))))

local waited = vim.wait(5000, function()
  local st = review.get_state()
  if not st or not st.main_bufnr or not vim.api.nvim_buf_is_valid(st.main_bufnr) then
    return false
  end
  local td = st.model and st.model.targets and st.model.targets[1]
  return td and (td.status == "ready" or td.status == "error")
end, 50)

assert_true(waited, "async load finished")

local st = review.get_state()
local buf = st.main_bufnr
assert_true(type(buf) == "number" and vim.api.nvim_buf_is_valid(buf), "review buffer exists")

local td = st.model.targets[1]
if td.status == "error" then
  assert_true(false, "target load error: " .. tostring(td.error))
else
  assert_true(td.status == "ready", "target status ready")
end

-- Focus a + line in the unified buffer
local hit_lnum
for lnum = 1, vim.api.nvim_buf_line_count(buf) do
  local meta = render.get_meta(buf, lnum)
  if meta and meta.kind == "line" and meta.file and (meta.new_line or meta.old_line) then
    local raw = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
    if raw:sub(1, 1) == "+" or raw:sub(1, 1) == "-" or raw:sub(1, 1) == " " then
      hit_lnum = lnum
      if raw:sub(1, 1) == "+" then
        break
      end
    end
  end
end
assert_true(hit_lnum ~= nil, "found a diff body line")

-- Ensure a window shows the review buffer
local main_win
for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
  if vim.api.nvim_win_get_buf(win) == buf then
    main_win = win
    break
  end
end
assert_true(main_win ~= nil, "main win exists")
vim.api.nvim_set_current_win(main_win)
vim.api.nvim_win_set_cursor(main_win, { hit_lnum, 0 })

assert_true(not split.is_open(), "split closed before open")

local opened = review.open_split_at_cursor()
assert_true(opened == true, "open_split_at_cursor returned true")
assert_true(split.is_open(), "split.is_open after open")
assert_true(review.preview_is_open(), "preview_is_open")

local wins = split.wins()
assert_true(type(wins.old) == "number" and vim.api.nvim_win_is_valid(wins.old), "old win valid")
assert_true(type(wins.new) == "number" and vim.api.nvim_win_is_valid(wins.new), "new win valid")
assert_true(wins.old ~= wins.new, "old and new are different wins")

local old_buf = vim.api.nvim_win_get_buf(wins.old)
local new_buf = vim.api.nvim_win_get_buf(wins.new)
assert_true(old_buf ~= new_buf, "old and new are different buffers")
assert_true(vim.wo[wins.old].diff == true, "old win diff=true")
assert_true(vim.wo[wins.new].diff == true, "new win diff=true")
assert_true(vim.wo[wins.old].scrollbind == true, "old scrollbind")
assert_true(vim.wo[wins.new].scrollbind == true, "new scrollbind")

-- sync_preview should replace/refresh and stay open
local synced = review.sync_preview()
assert_true(synced == true or split.is_open(), "sync_preview keeps/opens split")
assert_true(split.is_open(), "still open after sync")
wins = split.wins()
assert_true(vim.wo[wins.old].diff == true and vim.wo[wins.new].diff == true, "diff still on after sync")

review.close_split()
assert_true(not split.is_open(), "split closed after close_split")

-- Unified buffer should be visible again
local restored = false
for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
  if vim.api.nvim_win_get_buf(win) == buf then
    restored = true
    break
  end
end
assert_true(restored, "unified buffer restored after close_split")

-- Re-open via sync_preview and close via review.close
vim.api.nvim_set_current_win(main_win or vim.api.nvim_get_current_win())
-- main_win may be invalid after layout change; find again
for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
  if vim.api.nvim_win_get_buf(win) == buf then
    vim.api.nvim_set_current_win(win)
    vim.api.nvim_win_set_cursor(win, { hit_lnum, 0 })
    break
  end
end
review.sync_preview()
assert_true(split.is_open(), "re-opened via sync_preview")
review.close()
assert_true(not split.is_open(), "split closed with review.close")

pcall(vim.fn.delete, fixture, "rf")

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all split diff assertions passed")
  vim.cmd("qa!")
end
