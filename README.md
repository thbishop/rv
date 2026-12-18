# rv

Neovim multi-target code review plugin. Open GitHub PRs, remote compares, and local git ranges in one unified review buffer (or tree mode), annotate with comments, and yank markdown for agents.

## Features

- **Unified buffer** — one `filetype=rv` review buffer across all targets
- **Side-by-side split** — Diffview-style `OLD | NEW` with `diffthis` for a selected file (`gf` / `<CR>` / `gp`)
- **Tree mode** — file tree + detail pane (`:Rv mode tree`); `<CR>` opens side-by-side for the file
- **Multi-repo PRs + local** — `owner/repo#N`, PR URLs, `owner/repo:base...head`, local `base...head`, commit SHAs, and `base..head` ranges
- **Comments** — visual/`c` add, list/edit/remove/clear; signs + virtual text
- **Markdown yank** — `:Rv comments yank` / `gy` for clipboard export
- **Agent session** — `RV_SESSION` + listen sock under XDG runtime for remote control

## Requirements

- Neovim **0.10+**
- **gh** (GitHub CLI) for PR / remote targets
- **git**

Set `GH_HOST` for GitHub Enterprise (same as `gh`). Shorthand targets like `owner/repo#123` and bare clones use that host; full PR URLs still take the host from the URL. `gh pr` calls use `--repo HOST/OWNER/REPO`; `gh api` uses `--hostname`.

## Install

### lazy.nvim (local path)

```lua
{
  dir = "/Users/tbishop/dev/github.com/thbishop/rv",
  name = "rv",
  opts = {},
}
```

### lazy.nvim (GitHub)

```lua
{
  "thbishop/rv",
  opts = {},
}
```

## Usage

```vim
:Rv open owner/repo#123
:Rv add main...feature
:Rv open --cwd /path/to/worktree main...HEAD
:Rv comments yank
:Rv refresh
:Rv mode tree
:Rv targets
```

Lua:

```lua
require("rv").open({
  targets = {
    "owner/repo#123",
    "main...feature",
    "HEAD~1..HEAD",
  },
})
```

Comment API: `require("rv").comments.list()` / `.yank()` / `.clear()` / `.add_visual()`.

## Agent launch

Start Neovim listening on the session sock so an agent can attach:

```bash
SESSION="${RV_SESSION:-$(uuidgen | tr '[:upper:]' '[:lower:]' | cut -c1-8)}"
export RV_SESSION="$SESSION"
SOCK="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/rv/${SESSION}.sock"
nvim --listen "$SOCK"
```

Inside Neovim, `require("rv").open(...)` calls `session.ensure()`, which sets `RV_SESSION` and starts a listen server on `$XDG_RUNTIME_DIR/rv/<id>.sock` when none exists yet.

### Local / unpushed reviews (agents)

Local targets (`main...HEAD`, commit SHAs, `base..head`) always read the **on-disk git worktree**, never the remote COW/cache. Agents often have commits that are not pushed — pass the worktree explicitly so nvim’s `getcwd()` does not matter:

```lua
require("rv").open({
  cwd = "/path/to/agent/worktree", -- or local_path =
  targets = { "main...HEAD", "HEAD~1..HEAD" },
})
```

`cwd` / `local_path` binds every local target to `git_root(cwd)`. Table specs may still set a per-target `local_path`. Without `cwd`, parse uses nvim’s current directory and fails if that is not the repo.

## Keymaps

Buffer-local (when `keymaps = true`, default):

| Key | Action |
|-----|--------|
| `]h` / `[h` | next / prev hunk |
| `]f` / `[f` | next / prev file |
| `]t` / `[t` | next / prev target |
| `T` | toggle tree / unified |
| `za` / `<leader>re` | expand context |
| `gf` / `<CR>` / `gp` | open Diffview-style side-by-side (`OLD \| NEW`, `diffthis`) |
| `c` (n/v) | add comment |
| `e` | edit comment under cursor |
| `gl` | comment quickfix list |
| `]c` / `[c` | next / prev comment |
| `gy` | yank comments as markdown |
| `q` | close review (in split panes: close split, return to unified/tree) |

Multi-line comments: gutter sign on every covered line; gray text (`virt_lines`) under the block.

Tree pane: `<CR>` / `gf` opens side-by-side for the file; `T` toggles back to unified; `q` closes.

Config: `diff.split = true` (default) enables the side-by-side view; set `false` to keep single-pane `gf`.

Also: `:Rv mode` / `:Rv mode toggle`, `:Rv comments list|edit|next|prev`.

Comment float: `ZZ` / `<C-s>` save; `ZQ` / `q` cancel.

## Paths (XDG)

| Kind | Location |
|------|----------|
| Cache (bare clones, meta) | `$XDG_CACHE_HOME/rv/` (fallback: `stdpath("cache")/rv`) |
| Session state | `$XDG_STATE_HOME/rv/sessions/<id>.json` |
| Listen sock | `$XDG_RUNTIME_DIR/rv/<id>.sock` (fallback: `$TMPDIR/rv` or `/tmp/rv`) |
