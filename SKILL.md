---
name: rv
description: >-
  Drive the rv Neovim multi-target code review plugin: open/add PRs and local
  diffs, attach via session socket, yank review comments as markdown. Use when
  reviewing GitHub PRs or local/unpushed changes in Neovim with rv, or when the
  user mentions rv review, :Rv, or agent code review in nvim.
---

# rv

Neovim plugin for multi-target code review. Requires Neovim 0.10+, `git`, and `gh` (for remote PRs).

Plugin: https://github.com/thbishop/rv

## Install plugin

lazy.nvim:

```lua
{ "thbishop/rv", opts = {} }
```

Enterprise: set `GH_HOST` (same as `gh`).

## Agent session

One nvim process per agent. Use a **unique** `RV_SESSION` so sockets and COW git caches never clash.

```bash
export RV_SESSION="${RV_SESSION:-$(uuidgen | tr '[:upper:]' '[:lower:]' | cut -c1-8)}"
SOCK="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/rv/${RV_SESSION}.sock"
nvim --listen "$SOCK"
```

Reattach:

```bash
nvim --server "$SOCK" --remote-expr "luaeval(\"require('rv').add({'owner/repo#1'})\")"
```

## Open a review

```lua
require("rv").open({
  session = vim.env.RV_SESSION, -- optional; auto-ensured
  targets = {
    "owner/repo#123",
    "https://github.com/owner/repo/pull/123",
    "owner/repo:main...feature",
  },
})
```

Mutate session:

```lua
require("rv").add({ "owner/repo#456" })
require("rv").remove({ "pr:github.com/owner/repo#123" })
require("rv").list_targets()
require("rv").refresh()
```

Commands: `:Rv open …`, `:Rv add …`, `:Rv remove …`, `:Rv targets`, `:Rv mode` / `toggle` / `tree` / `unified`, `:Rv comments edit`.

Review keys: `T` toggle tree/unified; `gf`/`<CR>`/`gp` open Diffview-style `OLD|NEW` side-by-side (`diffthis`); `q` in split returns to unified/tree; `c` add; `e` edit under cursor; `gl` comment quickfix; `]c`/`[c` next/prev; `gy` yank.

Comment UI: signs on every covered line; gray virt_lines under the block (not eol-only).

Side-by-side: unified keeps the review buffer; split replaces the tab with old|new (tree mode keeps the left tree). `diff.split = true` by default.

### Target kinds

| Spec | Kind |
|------|------|
| `owner/repo#N` or PR URL | GitHub PR (uses session COW cache) |
| `owner/repo:base...head` | Remote compare |
| `base...head` | Local branch compare |
| `sha` / `a..b` | Local commit / range |

### Local / unpushed (required)

Local targets read the **agent worktree**, not the remote cache. Always pass `cwd` (or `local_path`):

```lua
require("rv").open({
  cwd = "/absolute/path/to/agent/worktree",
  targets = { "main...HEAD", "HEAD~1..HEAD" },
})
```

CLI: `:Rv open --cwd /path/to/worktree main...HEAD`

Without `cwd`, nvim’s current directory must already be that repo.

## Comments

Human reviews in the unified buffer. Agent reads exported markdown (clipboard or API).

```lua
require("rv").comments.yank()           -- clipboard (+/*)
print(require("rv").comments.export_markdown())
require("rv").comments.list()
require("rv").comments.clear()
```

Export shape (act on **file + lines**, respect **repo/ref**):

```markdown
# rv review comments

## 1. path/file.go:40-52 (owner/repo @ pr#123)

- repo: owner/repo
- ref: pr#123
- file: path/file.go
- lines: 40-52

### code
```go
...
```

### comment
...
```

Line numbers are **new-file** lines for the reviewed revision.

## Rules

1. Unique `RV_SESSION` per concurrent agent.
2. Remote PRs → normal targets; local/unpushed → always `cwd`.
3. Do not assume comments were posted to GitHub (local only for now).
4. Prefer Lua API from agents; use `--listen` / `--server` for attach.
