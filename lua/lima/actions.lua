local cli = require("lima.cli")
local config = require("lima.config")
local log = require("lima.log")
local terminal = require("lima.terminal")

local M = {}

---@type table<string, { label: string, msg?: string }>
M.pending = {}

-- Session default instance, set via :Lima use
M.current = nil

local function notify(msg, level)
  if config.options.notify or (level and level >= vim.log.levels.WARN) then
    vim.notify(msg, level or vim.log.levels.INFO, { title = "Lima" })
  end
end
M.notify = notify

local function changed()
  vim.api.nvim_exec_autocmds("User", { pattern = "LimaUpdate", modeline = false })
end
M.changed = changed

--- Run a limactl action in the background, streaming output into lima://output.
---@param name string instance name
---@param label string e.g. "Starting"
---@param args string[]
---@param on_done? fun(ok: boolean)
local function exec(name, label, args, on_done)
  if M.pending[name] then
    return notify(("%s is busy (%s)"):format(name, M.pending[name].label:lower()), vim.log.levels.WARN)
  end
  M.pending[name] = { label = label }
  log.header(cli.build(args))
  notify(("%s %s…"):format(label, name))
  changed()
  local stream = log.streamer(function(msg)
    if M.pending[name] then
      M.pending[name].msg = msg
    end
  end)
  cli.run(args, { stdout = stream, stderr = stream }, function(res)
    M.pending[name] = nil
    if res.code == 0 then
      notify(("%s %s: done"):format(label, name))
    else
      notify(("%s %s failed (exit %d). See :Lima output"):format(label, name, res.code), vim.log.levels.ERROR)
    end
    changed()
    if on_done then
      on_done(res.code == 0)
    end
  end)
end

local function find(instances, name)
  for _, i in ipairs(instances) do
    if i.name == name then
      return i
    end
  end
end

function M.default_name()
  return M.current or config.options.default_instance or vim.env.LIMA_INSTANCE
end

--- Resolve an instance name, prompting if needed.
---@param name? string
---@param opts { filter?: fun(i): boolean, use_default?: boolean, prompt?: string }
---@param cb fun(name: string)
function M.pick(name, opts, cb)
  cli.list(function(instances, err)
    if not instances then
      return notify(err, vim.log.levels.ERROR)
    end
    if name and name ~= "" then
      -- never pass unknown names through: `limactl start <unknown>` silently creates a VM
      if not find(instances, name) then
        return notify(("No Lima instance named %q (use :Lima create)"):format(name), vim.log.levels.ERROR)
      end
      return cb(name)
    end
    if opts.use_default then
      local def = M.default_name()
      if def and find(instances, def) then
        return cb(def)
      end
    end
    if opts.filter then
      instances = vim.tbl_filter(opts.filter, instances)
    end
    if #instances == 0 then
      return notify("No matching Lima instances", vim.log.levels.WARN)
    end
    if #instances == 1 and not opts.always_prompt then
      return cb(instances[1].name)
    end
    vim.ui.select(instances, {
      prompt = opts.prompt or "Lima instance",
      format_item = function(i)
        return ("%s  (%s)"):format(i.name, i.status)
      end,
    }, function(choice)
      if choice then
        cb(choice.name)
      end
    end)
  end)
end

local function is_running(i)
  return i.status == "Running"
end
local function not_running(i)
  return i.status ~= "Running"
end

function M.start(name)
  M.pick(name, { filter = not_running, prompt = "Start instance" }, function(n)
    exec(n, "Starting", { "start", "--tty=false", n })
  end)
end

function M.stop(name, force)
  M.pick(name, { filter = is_running, prompt = "Stop instance" }, function(n)
    local args = { "stop", n }
    if force then
      table.insert(args, 2, "--force")
    end
    exec(n, "Stopping", args)
  end)
end

function M.restart(name)
  M.pick(name, { filter = is_running, prompt = "Restart instance" }, function(n)
    exec(n, "Restarting", { "restart", "--tty=false", n })
  end)
end

function M.delete(name)
  M.pick(name, { always_prompt = true, prompt = "Delete instance" }, function(n)
    if vim.fn.confirm(("Delete Lima instance %q? This removes its disk."):format(n), "&Yes\n&No", 2) ~= 1 then
      return
    end
    exec(n, "Deleting", { "delete", "--force", n })
  end)
end

function M.protect(name, on)
  M.pick(name, { prompt = on and "Protect instance" or "Unprotect instance" }, function(n)
    if on == nil then
      local inst = find(cli.cache.instances, n)
      on = not (inst and inst.protected)
    end
    exec(n, on and "Protecting" or "Unprotecting", { on and "protect" or "unprotect", n })
  end)
end

function M.rename(name, new)
  M.pick(name, { filter = not_running, prompt = "Rename instance (must be stopped)" }, function(n)
    local function go(to)
      if to and to ~= "" and to ~= n then
        exec(n, "Renaming", { "rename", n, to })
      end
    end
    if new then
      return go(new)
    end
    vim.ui.input({ prompt = ("Rename %s to: "):format(n), default = n }, go)
  end)
end

function M.use(name)
  M.pick(name, { always_prompt = true, prompt = "Default instance" }, function(n)
    M.current = n
    notify(("Default instance: %s"):format(n))
    changed()
  end)
end

local function template_arg(t)
  if t:match("^template:") or t:match("^template://") or t:match("[/\\]") or t:match("%.ya?ml$") or t == "-" then
    return t
  end
  return "template:" .. t
end

--- Prompt for CPUs, memory and disk. Blank keeps the template's value.
---@param cb fun(flags?: string[]) nil when cancelled or invalid
function M.ask_resources(cb)
  local fields = {
    { flag = "cpus", prompt = "CPUs (blank = template default): ", int = true },
    { flag = "memory", prompt = "Memory in GiB (blank = template default): " },
    { flag = "disk", prompt = "Disk in GiB (blank = template default): " },
  }
  local flags = {}
  local function ask(i)
    local f = fields[i]
    if not f then
      return cb(flags)
    end
    vim.ui.input({ prompt = f.prompt }, function(v)
      if v == nil then
        return cb(nil) -- <Esc>
      end
      v = vim.trim(v)
      if v ~= "" then
        local num = tonumber(v)
        if not num or num <= 0 or (f.int and num % 1 ~= 0) then
          notify(("Invalid %s: %q"):format(f.flag, v), vim.log.levels.ERROR)
          return cb(nil)
        end
        table.insert(flags, ("--%s=%s"):format(f.flag, v))
      end
      ask(i + 1)
    end)
  end
  ask(1)
end

--- Create (and optionally start) a new instance.
---@param template? string template name, file path or URL
---@param name? string
---@param opts? { on_start?: fun(name: string) } on_start runs once the limactl job is launched
function M.create(template, name, opts)
  opts = opts or {}
  local function with_start(t, n)
    local resources = {} -- extra --cpus/--memory/--disk flags

    local function run(start)
      local args = { start and "start" or "create", "--tty=false", "--name=" .. n }
      vim.list_extend(args, resources)
      table.insert(args, template_arg(t))
      exec(n, start and "Creating & starting" or "Creating", args)
      if opts.on_start then
        opts.on_start(n)
      end
    end

    local function decide(allow_customize)
      local opt = config.options.create.start
      local buttons = opt == "ask" and { "&Start", "&Create only" } or { "&Create" }
      if allow_customize then
        table.insert(buttons, "C&ustomize resources…")
      end
      table.insert(buttons, "Ca&ncel")
      local summary = #resources > 0 and ("\n" .. table.concat(resources, " ")) or ""
      local choice = buttons[vim.fn.confirm(("Create %q from %s?%s"):format(n, t, summary), table.concat(buttons, "\n"), 1)]
      if choice == "&Start" then
        run(true)
      elseif choice == "&Create only" then
        run(false)
      elseif choice == "&Create" then
        run(opt and true or false)
      elseif choice == "C&ustomize resources…" then
        M.ask_resources(function(flags)
          if flags then
            resources = flags
            decide(false)
          end
        end)
      end
    end

    decide(true)
  end

  local function with_name(t)
    if name and name ~= "" then
      return with_start(t, name)
    end
    local default = vim.fs.basename(t):gsub("^template:/*", ""):gsub("%.ya?ml$", "")
    if default == "_default" or default == "" then
      default = "default"
    end
    vim.ui.input({ prompt = "Instance name: ", default = default }, function(n)
      if n and n ~= "" then
        with_start(t, n)
      end
    end)
  end

  if template and template ~= "" then
    return with_name(template)
  end
  local templates = cli.templates_sync()
  if #templates == 0 then
    templates = { "default" }
  end
  vim.ui.select(templates, { prompt = "Lima template" }, function(t)
    if t then
      with_name(t)
    end
  end)
end

local function shell_cmd(name, extra)
  local cmd = cli.build({ "shell" })
  local sopts = config.options.shell
  if sopts.start then
    table.insert(cmd, "--start")
  end
  if sopts.shell then
    table.insert(cmd, "--shell=" .. sopts.shell)
  end
  table.insert(cmd, name)
  vim.list_extend(cmd, extra or {})
  return cmd
end

--- Open an interactive shell. Lima uses Neovim's cwd as workdir when it is mounted.
function M.shell(name)
  M.pick(name, { use_default = true, prompt = "Shell into" }, function(n)
    terminal.run(shell_cmd(n), { title = "lima:" .. n, cwd = vim.fn.getcwd() })
  end)
end

--- Run a command inside an instance in a terminal.
---@param command string|string[]
function M.exec(command, name)
  if not command or command == "" or (type(command) == "table" and #command == 0) then
    return notify("Usage: :Lima exec {cmd}", vim.log.levels.WARN)
  end
  local argv = type(command) == "table" and command or { "sh", "-c", command }
  M.pick(name, { use_default = true, prompt = "Run in" }, function(n)
    terminal.run(shell_cmd(n, argv), {
      title = "lima:" .. n .. ":" .. (type(command) == "table" and command[1] or command),
      cwd = vim.fn.getcwd(),
    })
  end)
end

local function config_path(n)
  return vim.fs.joinpath(cli.instance_dir(n), "lima.yaml")
end

--- Edit an instance's lima.yaml; validated on write.
function M.edit(name)
  M.pick(name, { prompt = "Edit config of" }, function(n)
    local path = config_path(n)
    if not vim.uv.fs_stat(path) then
      return notify("Not found: " .. path, vim.log.levels.ERROR)
    end
    vim.cmd.edit(vim.fn.fnameescape(path))
    local buf = vim.api.nvim_get_current_buf()
    vim.b[buf].lima_instance = n
    vim.api.nvim_create_autocmd("BufWritePost", {
      buffer = buf,
      group = vim.api.nvim_create_augroup("lima_edit_" .. buf, { clear = true }),
      callback = function()
        cli.run({ "validate", path }, {}, function(res)
          if res.code ~= 0 then
            local msg = vim.trim((res.stderr or "") .. (res.stdout or ""))
            notify("lima.yaml is invalid:\n" .. msg, vim.log.levels.ERROR)
            return
          end
          local inst = find(cli.cache.instances, n)
          local hint = inst and inst.status == "Running" and (" — restart %s to apply"):format(n) or ""
          notify("lima.yaml is valid" .. hint)
        end)
      end,
    })
  end)
end

--- Show `limactl list --format yaml` for an instance in a float.
function M.info(name)
  M.pick(name, { prompt = "Info for" }, function(n)
    cli.run({ "list", "--format", "yaml", n }, {}, function(res)
      if res.code ~= 0 then
        return notify(vim.trim(res.stderr or ""), vim.log.levels.ERROR)
      end
      local win, buf = terminal.open_window("float", { width = 0.7, height = 0.7, title = "lima: " .. n })
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(res.stdout, "\n", { trimempty = true }))
      vim.bo[buf].filetype = "yaml"
      vim.bo[buf].modifiable = false
      vim.bo[buf].bufhidden = "wipe"
      vim.wo[win].wrap = false
      for _, key in ipairs({ "q", "<Esc>" }) do
        vim.keymap.set("n", key, "<cmd>close<cr>", { buffer = buf, silent = true })
      end
    end)
  end)
end

--- Open the host agent log (default) or serial console log.
---@param kind? "ha"|"serial"
function M.logs(name, kind)
  M.pick(name, { prompt = "Logs of" }, function(n)
    local dir = cli.instance_dir(n)
    local file = kind == "serial" and "serialv.log" or "ha.stderr.log"
    local path = vim.fs.joinpath(dir, file)
    if kind == "serial" and not vim.uv.fs_stat(path) then
      path = vim.fs.joinpath(dir, "serial.log")
    end
    if not vim.uv.fs_stat(path) then
      return notify("Not found: " .. path, vim.log.levels.WARN)
    end
    vim.cmd("botright split " .. vim.fn.fnameescape(path))
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].readonly = true
    vim.bo[buf].autoread = true
    vim.cmd("normal! G")
  end)
end

return M
