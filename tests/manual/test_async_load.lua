-- Async load: UI/event loop stays responsive while subprocesses run.
-- nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_async_load.lua

local plugin_root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
if not package.loaded["rv"] then
  vim.opt.rtp:prepend(plugin_root)
end

local util = require("rv.util")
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

-- util.system_async must not block the event loop (:wait would freeze timers).
do
  local ticks = 0
  local timer = vim.uv.new_timer()
  timer:start(30, 30, function()
    ticks = ticks + 1
  end)

  local done = false
  util.system_async({ "sleep", "0.25" }, {
    on_exit = function(_, _, code)
      done = code == 0
    end,
  })

  local waited = vim.wait(3000, function()
    return done
  end, 20)
  timer:stop()
  timer:close()

  assert_true(waited and done, "system_async sleep completed")
  assert_true(ticks >= 3, "timers advanced during system_async (ticks=" .. tostring(ticks) .. ")")
end

-- review._run_job schedules cb on main thread with ok flag
do
  local got = nil
  review._run_job({ "true" }, {}, function(ok, _stdout, _stderr, code)
    got = { ok = ok, code = code }
  end)
  local waited = vim.wait(2000, function()
    return got ~= nil
  end, 20)
  assert_true(waited and got and got.ok == true and got.code == 0, "run_job true succeeds")
end

-- Local review load: status starts loading; timers tick before ready
do
  local UNIQUE = "RV_ASYNC_LOAD_MARKER_7e1b"
  local dir = string.format("/tmp/rv-async-load-%d", vim.fn.getpid())
  vim.fn.delete(dir, "rf")
  vim.fn.mkdir(dir, "p")

  local function git(args)
    local r = vim.system(vim.list_extend({ "git", "-C", dir }, args), { text = true }):wait()
    if r.code ~= 0 then
      error(table.concat(args, " ") .. ": " .. (r.stderr or ""))
    end
  end

  git({ "init", "-b", "main" })
  git({ "config", "user.email", "rv-async@example.com" })
  git({ "config", "user.name", "rv async" })
  vim.fn.writefile({ "base" }, dir .. "/a.txt")
  git({ "add", "a.txt" })
  git({ "commit", "-m", "base" })
  git({ "checkout", "-b", "feature" })
  vim.fn.writefile({ "feature", UNIQUE }, dir .. "/b.txt")
  git({ "add", "b.txt" })
  git({ "commit", "-m", "feat" })

  local ticks = 0
  local timer = vim.uv.new_timer()
  timer:start(15, 15, function()
    ticks = ticks + 1
  end)

  local rv = require("rv")
  local ok_open, err_open = pcall(rv.open, {
    cwd = dir,
    targets = { "main...HEAD" },
  })
  assert_true(ok_open, "rv.open" .. (ok_open and "" or (": " .. tostring(err_open))))

  local st = review.get_state()
  local td0 = st.model.targets[1]
  assert_true(td0 and td0.status == "loading", "target status is loading immediately after open")

  local waited = vim.wait(8000, function()
    local td = review.get_state().model.targets[1]
    return td and (td.status == "ready" or td.status == "error")
  end, 20)
  timer:stop()
  timer:close()

  assert_true(waited, "async local load finished")
  local td = review.get_state().model.targets[1]
  if td.status == "error" then
    assert_true(false, "load error: " .. tostring(td.error))
  else
    assert_true(td.status == "ready", "target ready")
    local text = table.concat(vim.api.nvim_buf_get_lines(st.main_bufnr, 0, -1, false), "\n")
    assert_true(text:find(UNIQUE, 1, true) ~= nil, "diff contains unique marker")
  end
  assert_true(ticks >= 1, "event loop ticked during local load (ticks=" .. tostring(ticks) .. ")")

  pcall(vim.fn.delete, dir, "rf")
end

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all async load assertions passed")
  vim.cmd("qa!")
end
