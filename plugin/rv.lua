if vim.g.loaded_rv then
  return
end
vim.g.loaded_rv = true

local function load()
  return require("rv")
end

vim.api.nvim_create_user_command("Rv", function(opts)
  local rv = load()
  local args = opts.fargs
  local sub = args[1]
  if not sub then
    vim.notify(
      "[rv] usage: :Rv open|add [--cwd path] … | remove|refresh|mode|comments|targets",
      vim.log.levels.INFO
    )
    return
  end
  if sub == "open" or sub == "add" then
    local cwd
    local targets = {}
    local i = 2
    while i <= #args do
      if (args[i] == "--cwd" or args[i] == "--local-path") and args[i + 1] then
        cwd = args[i + 1]
        i = i + 2
      else
        targets[#targets + 1] = args[i]
        i = i + 1
      end
    end
    if sub == "open" then
      rv.open({ targets = targets, cwd = cwd })
    else
      rv.add({ targets = targets, cwd = cwd })
    end
  elseif sub == "remove" then
    rv.remove({ unpack(args, 2) })
  elseif sub == "refresh" then
    rv.refresh()
  elseif sub == "mode" then
    local m = args[2]
    if not m or m == "toggle" then
      rv.mode("toggle")
    else
      rv.mode(m)
    end
  elseif sub == "targets" then
    local targets = rv.list_targets()
    if #targets == 0 then
      print("no targets")
      return
    end
    for _, t in ipairs(targets) do
      print(string.format("%s\t%s", t.id, t.label or t.raw or ""))
    end
  elseif sub == "comments" then
    local action = args[2] or "list"
    if action == "list" then
      rv.comments.list_ui()
    elseif action == "print" then
      local list = rv.comments.list()
      if #list == 0 then
        print("no comments")
        return
      end
      for _, c in ipairs(list) do
        print(string.format("%s %s:%d-%d %s", c.id, c.file, c.start_line, c.end_line, (c.body:gsub("\n", " "))))
      end
    elseif action == "yank" then
      rv.comments.yank()
    elseif action == "clear" then
      rv.comments.clear()
    elseif action == "add" then
      rv.comments.add_visual()
    elseif action == "edit" then
      if args[3] then
        rv.comments.edit(args[3])
      else
        rv.comments.edit_under_cursor()
      end
    elseif action == "next" then
      rv.comments.next()
    elseif action == "prev" then
      rv.comments.prev()
    else
      vim.notify("[rv] unknown comments action: " .. action, vim.log.levels.ERROR)
    end
  else
    vim.notify("[rv] unknown subcommand: " .. sub, vim.log.levels.ERROR)
  end
end, {
  nargs = "*",
  range = true,
  complete = function(arglead, cmdline, _)
    local parts = vim.split(cmdline, "%s+")
    if #parts <= 2 then
      return vim.tbl_filter(function(s)
        return vim.startswith(s, arglead)
      end, { "open", "add", "remove", "refresh", "mode", "targets", "comments" })
    end
    if parts[2] == "mode" then
      return { "unified", "tree", "toggle" }
    end
    if parts[2] == "comments" then
      return { "list", "print", "yank", "clear", "add", "edit", "next", "prev" }
    end
    return {}
  end,
})
