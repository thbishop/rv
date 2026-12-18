-- GitHub PR E2E: open real public PR(s), wait for async load, comment, export.
-- Prefer: tests/manual/e2e_github.sh
-- Or: nvim --headless -u NONE -c "set rtp+=..." -l tests/manual/test_e2e_github.lua
--
-- Targets (tiny public PRs — no throwaway repo needed):
--   primary:  octocat/Hello-World#6  (1-line README newline fix)
--   second:   octocat/Hello-World#1  (multi-target; same tiny repo)

local plugin_root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

local PRIMARY = "octocat/Hello-World#6"
local SECONDARY = "octocat/Hello-World#1"
local WAIT_MS = 60000

local failures = 0

local function assert_true(cond, msg)
  if not cond then
    failures = failures + 1
    io.stderr:write("FAIL: " .. msg .. "\n")
  else
    print("ok: " .. msg)
  end
end

if not package.loaded["rv"] then
  vim.opt.rtp:prepend(plugin_root)
end

-- plugin/rv.lua registers :Rv; ensure it is sourced for smoke coverage later
vim.cmd("runtime plugin/rv.lua")

local rv = require("rv")
local review = require("rv.review")
local comment = require("rv.comment")
local target = require("rv.target")
local render = require("rv.diff.render")

print("primary target: " .. PRIMARY)
print("secondary target: " .. SECONDARY)

local parsed = target.parse(PRIMARY)
assert_true(parsed.kind == "pr", "parse kind pr: " .. tostring(parsed.kind))
assert_true(parsed.owner == "octocat" and parsed.repo == "Hello-World", "parse owner/repo")
assert_true(parsed.number == 6, "parse number 6")

-- --- open primary ---
local ok_open, err_open = pcall(rv.open, { targets = { PRIMARY } })
assert_true(ok_open, "rv.open" .. (ok_open and "" or (": " .. tostring(err_open))))

local function target_done(td)
  return td and (td.status == "ready" or td.status == "error")
end

local waited = vim.wait(WAIT_MS, function()
  local st = review.get_state()
  if not st or not st.main_bufnr or not vim.api.nvim_buf_is_valid(st.main_bufnr) then
    return false
  end
  local td = st.model and st.model.targets and st.model.targets[1]
  return target_done(td)
end, 100)

assert_true(waited, "async load finished within " .. WAIT_MS .. "ms")

local st = review.get_state()
local buf = st.main_bufnr
assert_true(type(buf) == "number" and vim.api.nvim_buf_is_valid(buf), "review buffer exists")
assert_true(vim.bo[buf].filetype == "rv" or vim.bo[buf].buftype == "nofile", "filetype rv")

local td = st.model.targets[1]
if not td then
  assert_true(false, "model has target")
elseif td.status == "error" then
  assert_true(false, "target load error: " .. tostring(td.error))
else
  assert_true(td.status == "ready", "target status ready")
  assert_true(type(td.repo_path) == "string" and td.repo_path ~= "", "repo_path set")
  assert_true(type(td.base) == "string" and td.base ~= "", "base ref/oid set")
  assert_true(type(td.head) == "string" and td.head ~= "", "head ref/oid set")
end

local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
local text = table.concat(lines, "\n")
assert_true(#lines > 1, "buffer has content (#lines=" .. #lines .. ")")
assert_true(
  text:find("README", 1, true) ~= nil
    or text:find("@@", 1, true) ~= nil
    or text:find("^+", 1) ~= nil
    or text:find("^-", 1) ~= nil,
  "buffer has file header or +/-/@@ markers"
)
assert_true(
  text:find("^+", 1) ~= nil or text:find("^-", 1) ~= nil or text:find("diff --git", 1, true) ~= nil or text:find(
    "README",
    1,
    true
  ) ~= nil,
  "buffer shows diff content"
)

-- list_targets should reflect ready session target
local listed = review.list_targets()
assert_true(#listed >= 1, "list_targets non-empty")

-- --- comment via locator-driven buffer lines when possible ---
comment.set_review_buf(buf)
local comment_line
local all_meta = render.get_all_meta and render.get_all_meta(buf) or {}
for lnum, meta in pairs(all_meta) do
  if meta.kind == "line" and (meta.new_line or meta.old_line) then
    comment_line = lnum
    break
  end
end

local c
if comment_line then
  c = comment.add({
    bufnr = buf,
    start_line = comment_line,
    end_line = comment_line,
    body = "e2e github comment (locator)",
  })
  assert_true(c ~= nil and c.body:find("locator", 1, true), "locator comment.add")
  assert_true(type(c.file) == "string" and c.file ~= "", "locator comment has file")
else
  -- Fallback: explicit fields (still exercises comment store + export)
  print("note: no line meta for locator; using explicit comment fields")
  c = comment.add({
    file = "README",
    start_line = 1,
    end_line = 1,
    body = "e2e github comment (explicit)",
    code = "Hello World!",
    side = "new",
    target_id = td and td.target and td.target.id,
  })
  assert_true(c ~= nil and c.body:find("explicit", 1, true), "explicit comment.add")
end

local md = comment.to_markdown()
print("--- markdown export ---")
print(md)
print("--- end markdown ---")
assert_true(type(md) == "string" and #md > 0, "markdown export non-empty")
assert_true(md:find("e2e github comment", 1, true) ~= nil, "markdown contains comment body")
if comment_line then
  assert_true(md:find("pr#6", 1, true) ~= nil, "markdown uses pr#N ref (not raw OID)")
end

local yanked = comment.yank_markdown()
assert_true(yanked:find("e2e github comment", 1, true) ~= nil, "yank markdown")

-- --- multi-target: add second small PR ---
local multi_ok = true
local multi_reason = nil
do
  local ok_add, err_add = pcall(rv.add, { SECONDARY })
  if not ok_add then
    multi_ok = false
    multi_reason = "rv.add failed: " .. tostring(err_add)
  else
    local waited2 = vim.wait(WAIT_MS, function()
      local s2 = review.get_state()
      local targets = s2.model and s2.model.targets or {}
      if #targets < 2 then
        return false
      end
      local all_done = true
      for _, t in ipairs(targets) do
        if not target_done(t) then
          all_done = false
          break
        end
      end
      return all_done
    end, 100)
    if not waited2 then
      multi_ok = false
      multi_reason = "second target did not finish within timeout"
    else
      local s2 = review.get_state()
      local statuses = {}
      for _, t in ipairs(s2.model.targets) do
        local label = (t.target and t.target.label) or (t.target and t.target.id) or "?"
        statuses[#statuses + 1] = string.format("%s=%s", label, t.status)
        if t.status == "error" then
          multi_ok = false
          multi_reason = "target error: " .. label .. ": " .. tostring(t.error)
        end
      end
      print("multi-target statuses: " .. table.concat(statuses, ", "))
      if multi_ok then
        local text2 = table.concat(vim.api.nvim_buf_get_lines(s2.main_bufnr, 0, -1, false), "\n")
        -- Expect both PR numbers or two file sections
        local has_both = (text2:find("#6", 1, true) or text2:find("Hello-World#6", 1, true))
          and (text2:find("#1", 1, true) or text2:find("Hello-World#1", 1, true))
        if not has_both then
          -- Still OK if both ready and buffer grew with README content
          local nready = 0
          for _, t in ipairs(s2.model.targets) do
            if t.status == "ready" then
              nready = nready + 1
            end
          end
          if nready < 2 then
            multi_ok = false
            multi_reason = "expected 2 ready targets in buffer"
          else
            print("note: buffer missing both # labels; both targets ready anyway")
          end
        end
      end
    end
  end
end

if multi_ok then
  assert_true(true, "multi-target load (Hello-World#6 + #1)")
else
  print("MULTI-TARGET SKIP/FAIL (documented): " .. tostring(multi_reason))
  -- Soft: do not fail whole suite solely on multi if primary passed — still count as fail for visibility
  assert_true(false, "multi-target: " .. tostring(multi_reason))
end

-- --- :Rv smoke (command already registered via runtime above) ---
local ok_cmd = vim.fn.exists(":Rv") == 2
assert_true(ok_cmd, ":Rv command registered")
local ok_targets_cmd, targets_out = pcall(function()
  vim.cmd("Rv targets")
end)
assert_true(ok_targets_cmd, ":Rv targets" .. (ok_targets_cmd and "" or (": " .. tostring(targets_out))))

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all github e2e assertions passed")
  vim.cmd("qa!")
end
