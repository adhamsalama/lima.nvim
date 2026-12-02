if vim.g.loaded_lima then
  return
end
vim.g.loaded_lima = true

local function instances()
  return vim.tbl_map(function(i)
    return i.name
  end, require("lima.cli").list_sync())
end

---@type table<string, { run: fun(args: string[], bang: boolean), complete?: fun(arglead: string, args: string[]): string[] }>
local subcommands = {}

local function simple(action)
  return {
    run = function(args, bang)
      require("lima.actions")[action](args[1], bang or nil)
    end,
    complete = function(_, args)
      return #args <= 1 and instances() or {}
    end,
  }
end

for _, name in ipairs({ "start", "stop", "restart", "delete", "edit", "info", "shell", "use" }) do
  subcommands[name] = simple(name)
end

subcommands.open = {
  run = function()
    require("lima.dashboard").open()
  end,
}
subcommands.toggle = {
  run = function()
    require("lima.dashboard").toggle()
  end,
}
subcommands.images = {
  run = function(args)
    require("lima.images").open(args[1])
  end,
  complete = function(_, args)
    return #args <= 1 and { "cached", "available" } or {}
  end,
}
subcommands.output = {
  run = function()
    require("lima.log").open()
  end,
}
subcommands.protect = {
  run = function(args)
    require("lima.actions").protect(args[1], true)
  end,
  complete = subcommands.start.complete,
}
subcommands.unprotect = {
  run = function(args)
    require("lima.actions").protect(args[1], false)
  end,
  complete = subcommands.start.complete,
}
subcommands.resources = simple("resources")
subcommands.mounts = {
  run = function(args)
    require("lima.mounts").open(args[1])
  end,
  complete = subcommands.start.complete,
}
subcommands.reset = {
  run = function(args)
    require("lima.actions").factory_reset(args[1])
  end,
  complete = subcommands.start.complete,
}
subcommands.clone = {
  run = function(args)
    require("lima.actions").clone(args[1], args[2])
  end,
  complete = function(_, args)
    return #args <= 1 and instances() or {}
  end,
}
subcommands.autostart = {
  run = function(args)
    local on = ({ on = true, off = false })[args[2]]
    require("lima.actions").autostart(args[1], on)
  end,
  complete = function(_, args)
    if #args <= 1 then
      return instances()
    end
    return #args == 2 and { "on", "off" } or {}
  end,
}
subcommands.files = {
  run = function(args)
    require("lima.files").open(args[1], args[2])
  end,
  complete = function(_, args)
    return #args <= 1 and instances() or {}
  end,
}
subcommands.copy = {
  run = function(args)
    require("lima.files").copy(args)
  end,
  complete = function(arglead)
    return require("lima.files").complete_copy(arglead)
  end,
}
subcommands.rename = {
  run = function(args)
    require("lima.actions").rename(args[1], args[2])
  end,
  complete = function(_, args)
    return #args <= 1 and instances() or {}
  end,
}
subcommands.journal = {
  -- :Lima journal [name] [journalctl args...], e.g. :Lima journal ctr -u docker
  run = function(args)
    local name = table.remove(args, 1)
    require("lima.actions").journal(name, args)
  end,
  complete = function(_, args)
    return #args <= 1 and instances() or {}
  end,
}
subcommands.logs = {
  run = function(args)
    local kind
    if args[1] == "serial" or args[1] == "ha" then
      kind = table.remove(args, 1)
    end
    require("lima.actions").logs(args[1], kind)
  end,
  complete = function(_, args)
    if #args <= 1 then
      return vim.list_extend({ "serial" }, instances())
    end
    return #args == 2 and instances() or {}
  end,
}
subcommands.create = {
  run = function(args)
    require("lima.actions").create(args[1], args[2])
  end,
  complete = function(_, args)
    return #args <= 1 and require("lima.cli").templates_sync() or {}
  end,
}
subcommands.exec = {
  -- :Lima exec {cmd}   — runs in the default instance (see :Lima use)
  run = function(_, _, rest)
    require("lima.actions").exec(rest)
  end,
}

vim.api.nvim_create_user_command("Lima", function(cmd)
  local args = vim.deepcopy(cmd.fargs)
  local sub = table.remove(args, 1)
  if not sub then
    return require("lima.dashboard").open()
  end
  local spec = subcommands[sub]
  if not spec then
    return vim.notify("Lima: unknown subcommand " .. sub, vim.log.levels.ERROR)
  end
  local rest = vim.trim((cmd.args:gsub("^%s*%S+", "", 1)))
  spec.run(args, cmd.bang, rest)
end, {
  nargs = "*",
  bang = true,
  desc = "Lima VM manager",
  complete = function(arglead, line)
    local words = vim.split((line:gsub("^%s*%S+!?%s*", "")), "%s+")
    if #words <= 1 then
      return vim.tbl_filter(function(s)
        return vim.startswith(s, arglead)
      end, vim.tbl_keys(subcommands))
    end
    local spec = subcommands[table.remove(words, 1)]
    if not spec or not spec.complete then
      return {}
    end
    return vim.tbl_filter(function(s)
      return vim.startswith(s, arglead)
    end, spec.complete(arglead, words))
  end,
})

-- limafs://<instance>/<path> buffers: files inside a guest (see :Lima files)
local fs_group = vim.api.nvim_create_augroup("lima_files", { clear = true })
vim.api.nvim_create_autocmd("BufReadCmd", {
  group = fs_group,
  pattern = "limafs://*",
  callback = function(ev)
    require("lima.files").read(ev.buf, ev.match)
  end,
})
vim.api.nvim_create_autocmd({ "BufWriteCmd", "FileWriteCmd" }, {
  group = fs_group,
  pattern = "limafs://*",
  callback = function(ev)
    require("lima.files").write(ev.buf, ev.match)
  end,
})

vim.keymap.set("n", "<Plug>(lima-dashboard)", function()
  require("lima.dashboard").toggle()
end, { desc = "Lima dashboard" })
vim.keymap.set("n", "<Plug>(lima-shell)", function()
  require("lima.actions").shell()
end, { desc = "Lima shell" })
