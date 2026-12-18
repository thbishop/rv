-- Race: finish_target must not resurrect a removed target or apply a stale load_gen.
-- nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_load_race.lua

local model_mod = require("rv.diff.model")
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

local function ready_td(id)
  return {
    target = {
      id = id,
      kind = "local_branch",
      label = id,
      raw = id,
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
  }
end

-- --- Remove race: finish after remove must not re-append ---
do
  local id = "race:remove-me"
  local model = model_mod.build({ ready_td(id) })
  review.open_model(model, { mode = "unified" })

  local st = review.get_state()
  assert_true(#st.targets == 1 and st.targets[1].id == id, "target present after open_model")
  assert_true(select(1, model_mod.find_target(st.model, id)) ~= nil, "model has target")

  local gen = review._load_gen()
  review.remove({ id })
  st = review.get_state()
  assert_true(#st.targets == 0, "targets empty after remove")
  assert_true(select(1, model_mod.find_target(st.model, id)) == nil, "model cleared after remove")

  -- Simulate a late async finish for the removed target.
  local t = ready_td(id).target
  review._finish_target(ready_td(id), t, gen)
  -- Drain scheduled re_render/persist
  vim.wait(50)

  st = review.get_state()
  assert_true(#st.targets == 0, "finish after remove does not re-append target")
  assert_true(select(1, model_mod.find_target(st.model, id)) == nil, "finish after remove does not resurrect model entry")
end

-- --- Gen mismatch: stale finish must no-op ---
do
  local id = "race:stale-gen"
  local model = model_mod.build({ ready_td(id) })
  review.open_model(model, { mode = "unified" })

  local old_gen = review._load_gen()
  local new_gen = review._bump_load_gen()
  assert_true(new_gen ~= old_gen, "bump_load_gen increments")

  -- Mark loading then try stale finish with "error" — should not apply.
  model_mod.upsert_target(review.get_state().model, {
    target = ready_td(id).target,
    files = {},
    status = "loading",
  })

  review._finish_target({
    target = ready_td(id).target,
    files = {},
    status = "error",
    error = "stale",
  }, ready_td(id).target, old_gen)
  vim.wait(50)

  local td = select(1, model_mod.find_target(review.get_state().model, id))
  assert_true(td ~= nil and td.status == "loading", "stale gen finish does not change status")
  assert_true(td.error == nil, "stale gen finish does not set error")

  -- Matching gen still applies
  review._finish_target(ready_td(id), ready_td(id).target, new_gen)
  vim.wait(50)
  td = select(1, model_mod.find_target(review.get_state().model, id))
  assert_true(td ~= nil and td.status == "ready", "matching gen finish applies")
end

-- --- M.add must not reset ready targets to loading when reopening UI ---
do
  local id1 = "race:keep-ready"
  local model = model_mod.build({ ready_td(id1) })
  review.open_model(model, { mode = "unified" })
  local td1 = select(1, model_mod.find_target(review.get_state().model, id1))
  assert_true(td1.status == "ready", "baseline ready")

  -- Close main buf so add takes reopen path
  local st = review.get_state()
  if st.main_bufnr and vim.api.nvim_buf_is_valid(st.main_bufnr) then
    pcall(vim.api.nvim_buf_delete, st.main_bufnr, { force = true })
  end
  st.main_bufnr = nil

  local id2 = "race:new-loading"
  review.add({
    {
      id = id2,
      kind = "local_branch",
      label = id2,
      raw = id2,
      base = "main",
      head = "other",
      local_path = "/tmp", -- will likely error; status becomes error/loading not our assert focus
    },
  })
  vim.wait(100)

  td1 = select(1, model_mod.find_target(review.get_state().model, id1))
  assert_true(td1 ~= nil and td1.status == "ready", "add/reopen does not reset existing ready target")
  local td2 = select(1, model_mod.find_target(review.get_state().model, id2))
  assert_true(td2 ~= nil, "new target present in model")
  assert_true(td2.status == "loading" or td2.status == "error" or td2.status == "ready", "new target was loaded")
end

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all load race assertions passed")
  vim.cmd("qa!")
end
