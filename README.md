# rv

Neovim multi-target code review plugin. Open GitHub PRs, remote compares, and local git ranges in one unified review buffer (or tree mode), annotate with comments, and yank markdown for agents.

## Features

- **Unified buffer** — one `filetype=rv` review buffer across all targets
- **Tree mode** — file tree + detail pane (`:Rv mode tree`)
- **Multi-repo PRs + local** — `owner/repo#N`, PR URLs, `owner/repo:base...head`, local `base...head`, commit SHAs, and `base..head` ranges
- **Comments** — visual/`c` add, list/edit/remove/clear; signs + virtual text
- **Markdown yank** — `:Rv comments yank` / `gy` for clipboard export
- **Agent session** — `RV_SESSION` + listen sock under XDG runtime for remote control

## Requirements

- Neovim **0.10+**
- **gh** (GitHub CLI) for PR / remote targets
- **git**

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

## Keymaps

Buffer-local (when `keymaps = true`, default):

| Key | Action |
|-----|--------|
| `]h` / `[h` | next / prev hunk |
| `]f` / `[f` | next / prev file |
| `]t` / `[t` | next / prev target |
| `za` / `<leader>re` | expand context |
| `gf` / `<CR>` | open file at cursor |
| `c` (n/v) | add comment |
| `gy` | yank comments as markdown |
| `q` | close review |

Tree pane: `<CR>` opens file detail; `q` closes.

Comment float: `ZZ` / `<C-s>` save; `ZQ` / `q` cancel.

## Paths (XDG)

| Kind | Location |
|------|----------|
| Cache (bare clones, meta) | `$XDG_CACHE_HOME/rv/` (fallback: `stdpath("cache")/rv`) |
| Session state | `$XDG_STATE_HOME/rv/sessions/<id>.json` |
| Listen sock | `$XDG_RUNTIME_DIR/rv/<id>.sock` (fallback: `$TMPDIR/rv` or `/tmp/rv`) |
