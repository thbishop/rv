-- nvim --headless -u NONE -c "set rtp+=." -l tests/manual/test_git_parse.lua

local git = require("rv.git")

local failures = 0

local function assert_eq(a, b, msg)
  if a ~= b then
    failures = failures + 1
    io.stderr:write(string.format("FAIL: %s (got %s, want %s)\n", msg, vim.inspect(a), vim.inspect(b)))
  else
    print("ok: " .. msg)
  end
end

local function assert_true(cond, msg)
  if not cond then
    failures = failures + 1
    io.stderr:write("FAIL: " .. msg .. "\n")
  else
    print("ok: " .. msg)
  end
end

local sample = [[
diff --git a/old.txt b/new.txt
similarity index 80%
rename from old.txt
rename to new.txt
index 1111111..2222222 100644
--- a/old.txt
+++ b/new.txt
@@ -1,3 +1,4 @@ header note
 line1
-line2
+line2 changed
 line3
+line4
diff --git a/gone.txt b/gone.txt
deleted file mode 100644
index abcdef0..0000000
--- a/gone.txt
+++ /dev/null
@@ -1,2 +0,0 @@
-a
-b
diff --git a/fresh.txt b/fresh.txt
new file mode 100644
index 0000000..abcdef1
--- /dev/null
+++ b/fresh.txt
@@ -0,0 +1,2 @@
+x
+y
diff --git a/mod.lua b/mod.lua
index 1234567..89abcde 100644
--- a/mod.lua
+++ b/mod.lua
@@ -10 +10 @@ function foo()
-  return 1
+  return 2
]]

local files = git.parse_unified_diff(sample)

assert_eq(#files, 4, "four file diffs")

local rename = files[1]
assert_eq(rename.status, "R", "rename status")
assert_eq(rename.old_path, "old.txt", "rename old_path")
assert_eq(rename.new_path, "new.txt", "rename new_path")
assert_eq(#rename.hunks, 1, "rename one hunk")
assert_eq(rename.hunks[1].old_start, 1, "rename old_start")
assert_eq(rename.hunks[1].old_count, 3, "rename old_count")
assert_eq(rename.hunks[1].new_start, 1, "rename new_start")
assert_eq(rename.hunks[1].new_count, 4, "rename new_count")
assert_eq(rename.hunks[1].header, "header note", "rename hunk header")
assert_eq(#rename.hunks[1].lines, 5, "rename hunk lines (ctx/-/+/ctx/+)")

local deleted = files[2]
assert_eq(deleted.status, "D", "deleted status")
assert_eq(deleted.old_path, "gone.txt", "deleted old_path")
assert_true(deleted.new_path == nil, "deleted new_path nil")
assert_eq(deleted.hunks[1].old_start, 1, "deleted old_start")
assert_eq(deleted.hunks[1].old_count, 2, "deleted old_count")
assert_eq(deleted.hunks[1].new_start, 0, "deleted new_start")
assert_eq(deleted.hunks[1].new_count, 0, "deleted new_count")
assert_eq(#deleted.hunks[1].lines, 2, "deleted hunk lines")

local added = files[3]
assert_eq(added.status, "A", "added status")
assert_true(added.old_path == nil, "added old_path nil")
assert_eq(added.new_path, "fresh.txt", "added new_path")
assert_eq(added.hunks[1].old_start, 0, "added old_start")
assert_eq(added.hunks[1].old_count, 0, "added old_count")
assert_eq(added.hunks[1].new_start, 1, "added new_start")
assert_eq(added.hunks[1].new_count, 2, "added new_count")
assert_eq(#added.hunks[1].lines, 2, "added hunk lines")

local mod = files[4]
assert_eq(mod.status, "M", "modified status")
assert_eq(mod.old_path, "mod.lua", "mod old_path")
assert_eq(mod.new_path, "mod.lua", "mod new_path")
assert_eq(mod.hunks[1].old_start, 10, "mod old_start (no comma count)")
assert_eq(mod.hunks[1].old_count, 1, "mod old_count default 1")
assert_eq(mod.hunks[1].new_start, 10, "mod new_start")
assert_eq(mod.hunks[1].new_count, 1, "mod new_count default 1")
assert_eq(#mod.hunks[1].lines, 2, "mod hunk lines")

if failures > 0 then
  io.stderr:write(string.format("%d assertion(s) failed\n", failures))
  vim.cmd("cquit 1")
else
  print("all assertions passed")
  vim.cmd("qa!")
end
