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

-- LimaUpdate for streamed action output, at most every 500ms: the dashboard shows the latest
-- line, and picks up a new instance as soon as limactl has created it
local progress_timer
local function progress()
  if progress_timer and progress_timer:is_active() then
    return
  end
  progress_timer = progress_timer or vim.uv.new_timer()
  progress_timer:start(500, 0, vim.schedule_wrap(changed))
end

--- Run a limactl action in the background, streaming output into lima://output.
---@param name string instance name
---@param label string e.g. "Starting"
---@param args string[]
---@param on_done? fun(ok: boolean)
---@param opts? { cwd?: string } cwd for limactl (default: Neovim's)
local function exec(name, label, args, on_done, opts)
  if M.pending[name] then
    return notify(("%s is busy (%s)"):format(name, M.pending[name].label:lower()), vim.log.levels.WARN)
  end
  M.pending[name] = { label = label }
  log.header(cli.build(args))
  notify(("%s %s…"):format(label, name))
  changed()
  local last, last_error -- last output line, and last error/fatal message, for the failure notice
  local stream = log.streamer(function(msg, level)
    last = msg
    if level == "error" or level == "fatal" then
      last_error = msg
    end
    if M.pending[name] then
      M.pending[name].msg = msg
      progress()
    end
  end)
  cli.run(args, { stdout = stream, stderr = stream, cwd = opts and opts.cwd }, function(res)
    M.pending[name] = nil
    if res.code == 0 then
      notify(("%s %s: done"):format(label, name))
    else
      local reason = last_error or last
      notify(
        ("%s %s failed%s\n(details: :Lima output)"):format(label, name, reason and (": " .. reason) or (" (exit " .. res.code .. ")")),
        vim.log.levels.ERROR
      )
    end
    changed()
    if on_done then
      on_done(res.code == 0)
    end
  end)
end

--- Run a limactl action keyed by instance (public for other modules).
M.run = exec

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

local GiB = 1024 * 1024 * 1024

--- Prompt for CPUs, memory and disk. Blank keeps the current/template value.
---@param cb fun(flags?: string[]) nil when cancelled or invalid
---@param current? { cpus?: number, memory?: number, disk?: number } bytes for memory/disk; shown and kept on blank
function M.ask_resources(cb, current)
  current = current or {}
  local function gib(b)
    return b and b > 0 and (("%.1f"):format(b / GiB):gsub("%.0$", "")) or nil
  end
  local cur = { cpus = current.cpus and tostring(current.cpus), memory = gib(current.memory), disk = gib(current.disk) }
  local fields = {
    { flag = "cpus", label = "CPUs", int = true },
    { flag = "memory", label = "Memory in GiB" },
    { flag = "disk", label = "Disk in GiB" },
  }
  local flags = {}
  local function ask(i)
    local f = fields[i]
    if not f then
      return cb(flags)
    end
    local hint = cur[f.flag] and ("[%s]"):format(cur[f.flag]) or "(blank = template default)"
    vim.ui.input({ prompt = ("%s %s: "):format(f.label, hint) }, function(v)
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
        if f.flag == "disk" and cur.disk and num < tonumber(cur.disk) then
          notify(("Lima can't shrink a disk (currently %sGiB); enter %s or more"):format(cur.disk, cur.disk), vim.log.levels.ERROR)
          return cb(nil)
        end
        if not (cur[f.flag] and tonumber(cur[f.flag]) == num) then
          table.insert(flags, ("--%s=%s"):format(f.flag, v))
        end
      end
      ask(i + 1)
    end)
  end
  ask(1)
end

--- Change CPUs, memory and disk of an existing instance (`limactl edit`).
--- Takes effect on the next start; a running instance is offered a restart.
function M.resources(name)
  M.pick(name, { prompt = "Change resources of" }, function(n)
    local inst = find(cli.cache.instances, n) or {}
    M.ask_resources(function(flags)
      if not flags then
        return
      end
      if #flags == 0 then
        return notify("No changes")
      end
      local args = { "edit", "--tty=false" }
      vim.list_extend(args, flags)
      table.insert(args, n)
      -- run from the instance dir: on invalid YAML Lima saves lima.REJECTED.yaml in the cwd
      exec(n, "Editing", args, function(ok)
        if ok and inst.status == "Running" then
          if vim.fn.confirm(("Restart %q to apply %s?"):format(n, table.concat(flags, " ")), "&Yes\n&No", 1) == 1 then
            M.restart(n)
          end
        end
      end, { cwd = cli.instance_dir(n) })
    end, inst)
  end)
end

--- Turn start-at-login on/off (`limactl autostart`). `on == nil` toggles.
function M.autostart(name, on)
  M.pick(name, { prompt = "Autostart for" }, function(n)
    local function go(enable)
      local args = enable and { "autostart", "enable", "--tty=false", n } or { "autostart", "disable", "--tty=false", n }
      exec(n, enable and "Enabling autostart for" or "Disabling autostart for", args)
    end
    if on ~= nil then
      return go(on)
    end
    local status = cli.autostart_status(n)
    if status == nil then
      local choice = vim.fn.confirm(("Autostart %q at login?"):format(n), "&Enable\n&Disable\n&Cancel", 3)
      if choice == 1 or choice == 2 then
        go(choice == 1)
      end
      return
    end
    go(not status)
  end)
end

--- Clone an instance (`limactl clone`).
function M.clone(name, new)
  M.pick(name, { prompt = "Clone instance" }, function(n)
    local function go(to)
      if to and to ~= "" and to ~= n then
        exec(to, "Cloning " .. n .. " to", { "clone", "--tty=false", n, to })
      end
    end
    if new then
      return go(new)
    end
    vim.ui.input({ prompt = ("Clone %s as: "):format(n), default = n .. "-clone" }, go)
  end)
end

--- Reset an instance to a freshly created state (`limactl factory-reset`).
function M.factory_reset(name)
  M.pick(name, { always_prompt = true, prompt = "Factory reset instance" }, function(n)
    local msg = ("Factory reset %q? Its disk is wiped; the VM boots fresh from the image next time."):format(n)
    if vim.fn.confirm(msg, "&Yes\n&No", 2) ~= 1 then
      return
    end
    exec(n, "Resetting", { "factory-reset", n })
  end)
end

--- Create (and optionally start) a new instance.
---@param template? string template name, file path or URL
---@param name? string
---@param opts? { on_start?: fun(name: string) } on_start runs once the limactl job is launched
function M.create(template, name, opts)
  opts = opts or {}
  local function with_start(t, n)
    local resources = {} -- extra --cpus/--memory/--disk flags
    local mount_home = config.options.create.mount_home -- false: --mount-none
    local copy_dir -- host directory to copy into the guest's home once it's running

    -- `limactl copy` into the guest home's absolute path: an existing target dir gets
    -- <home>/<basename> with both the scp and rsync backends
    local function copy_in()
      M.pending[n] = { label = "Preparing to copy into" } -- stay busy between start and copy
      changed()
      cli.config(n, function(cfg, err)
        M.pending[n] = nil
        changed()
        local home = cfg and cfg.user and cfg.user.home
        if not home or home == "" then
          return notify(("Can't copy %s into %s: %s"):format(copy_dir, n, err or "unknown guest home"), vim.log.levels.ERROR)
        end
        local base = vim.fs.basename(copy_dir)
        exec(n, ("Copying %s into"):format(base), { "copy", "-r", copy_dir, n .. ":" .. home }, function(ok)
          if ok then
            notify(("Copied %s to %s:~/%s"):format(copy_dir, n, base))
          end
        end)
      end)
    end

    local function run(start)
      local args = { start and "start" or "create", "--tty=false", "--name=" .. n }
      vim.list_extend(args, resources)
      if not mount_home then
        table.insert(args, "--mount-none")
      end
      table.insert(args, template_arg(t))
      exec(n, start and "Creating & starting" or "Creating", args, function(ok)
        if ok and start and copy_dir then
          copy_in()
        end
      end)
      if opts.on_start then
        opts.on_start(n)
      end
    end

    local function decide(allow_customize)
      local opt = config.options.create.start
      local buttons
      if copy_dir then
        buttons = { "&Start" } -- copying needs a running VM
      else
        buttons = opt == "ask" and { "&Start", "&Create only" } or { "&Create" }
      end
      if allow_customize then
        table.insert(buttons, "C&ustomize resources…")
      end
      table.insert(buttons, mount_home and "No &mounts" or "Mount &home")
      table.insert(buttons, "Cop&y a directory…")
      table.insert(buttons, "Ca&ncel")
      local summary = "\nMounts: " .. (mount_home and "the template's (usually your home, read-only)" or "none")
      if copy_dir then
        summary = summary .. ("\nCopy: %s → ~/%s (a copy: changes stay in the VM)"):format(copy_dir, vim.fs.basename(copy_dir))
      end
      if #resources > 0 then
        summary = summary .. "\n" .. table.concat(resources, " ")
      end
      local choice = buttons[vim.fn.confirm(("Create %q from %s?%s"):format(n, t, summary), table.concat(buttons, "\n"), 1)]
      if choice == "&Start" then
        run(true)
      elseif choice == "&Create only" then
        run(false)
      elseif choice == "&Create" then
        run(opt and true or false)
      elseif choice == "Mount &home" or choice == "No &mounts" then
        mount_home = not mount_home
        decide(allow_customize)
      elseif choice == "Cop&y a directory…" then
        vim.ui.input({
          prompt = "Copy into the VM's home (blank = none): ",
          default = copy_dir or vim.fn.getcwd(),
          completion = "dir",
        }, function(v)
          if v == nil then
            return decide(allow_customize) -- <Esc>: back to the dialog unchanged
          end
          v = vim.trim(v)
          if v == "" then
            copy_dir = nil
          else
            local dir = vim.fn.fnamemodify(vim.fn.expand(v), ":p"):gsub("/+$", "")
            if vim.fn.isdirectory(dir) == 0 then
              notify("Not a directory: " .. v, vim.log.levels.ERROR)
            else
              copy_dir = dir ~= "" and dir or "/"
            end
          end
          decide(allow_customize)
        end)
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
---@param opts? { on_close?: fun() } on_close runs after `exit` closes the shell window
function M.shell(name, opts)
  M.pick(name, { use_default = true, prompt = "Shell into" }, function(n)
    terminal.last = terminal.run(shell_cmd(n), {
      title = "lima:" .. n,
      cwd = vim.fn.getcwd(),
      keep = true,
      on_close = opts and opts.on_close,
    })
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

--- Show the guest's systemd journal (current boot) in a buffer. `extra` is passed to journalctl,
--- e.g. { "-u", "docker" } or { "-n", "10000" }. R reloads, q closes.
---@param extra? string[]
function M.journal(name, extra)
  M.pick(name, { filter = is_running, prompt = "Journal of" }, function(n)
    local inst = find(cli.cache.instances, n)
    if inst and inst.status ~= "Running" then
      return notify(("%s is not running (start it with :Lima start %s)"):format(n, n), vim.log.levels.WARN)
    end
    -- sudo: the guest user can't read system logs otherwise; Lima's user has passwordless sudo
    local args = { "shell", "--workdir", "/", n, "sudo", "journalctl", "-b", "--no-pager", "-o", "short-iso", "-n", "2000" }
    vim.list_extend(args, extra or {})

    local bufname = ("lima://%s/journal"):format(n)
    local buf = vim.fn.bufnr(bufname)
    if buf == -1 then
      buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(buf, bufname)
      vim.bo[buf].bufhidden = "wipe"
      vim.bo[buf].filetype = "limajournal"
    end
    local win = vim.fn.bufwinid(buf)
    if win == -1 then
      vim.cmd("botright split")
      vim.api.nvim_win_set_buf(0, buf)
      win = vim.api.nvim_get_current_win()
    else
      vim.api.nvim_set_current_win(win)
    end

    local function set(lines)
      if not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      vim.bo[buf].modifiable = true
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].modifiable = false
      for _, w in ipairs(vim.fn.win_findbuf(buf)) do
        vim.api.nvim_win_set_cursor(w, { #lines, 0 })
      end
    end

    local function load()
      set({ "Loading journal of " .. n .. "…" })
      cli.run(args, {}, function(res)
        if res.code ~= 0 then
          local err = vim.trim(res.stderr or "")
          return set({ "journalctl failed: " .. (err:match('msg="(.-)"') or err) })
        end
        set(vim.split(res.stdout or "", "\n", { trimempty = true }))
      end)
    end

    local opts = { buffer = buf, silent = true, nowait = true }
    vim.keymap.set("n", "R", load, opts)
    vim.keymap.set("n", "q", "<cmd>close<cr>", opts)
    load()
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
