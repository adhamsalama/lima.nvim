local config = require("lima.config")

local M = {}

local function build(args)
  local cmd = { config.options.cmd }
  vim.list_extend(cmd, args)
  return cmd
end

M.build = build

--- Run limactl asynchronously. `cb` is called on the main loop with the vim.system result.
---@param args string[]
---@param opts? { stdout?: fun(err, data), stderr?: fun(err, data), cwd?: string }
---@param cb fun(res: vim.SystemCompleted)
function M.run(args, opts, cb)
  opts = opts or {}
  local ok, proc = pcall(vim.system, build(args), {
    text = true,
    stdout = opts.stdout,
    stderr = opts.stderr,
    cwd = opts.cwd,
  }, function(res)
    vim.schedule(function()
      cb(res)
    end)
  end)
  if not ok then
    vim.schedule(function()
      cb({ code = -1, signal = 0, stdout = "", stderr = tostring(proc) })
    end)
    return nil
  end
  return proc
end

--- Run limactl synchronously (for completion etc.).
---@return vim.SystemCompleted
function M.run_sync(args, timeout)
  local ok, proc = pcall(vim.system, build(args), { text = true })
  if not ok then
    return { code = -1, signal = 0, stdout = "", stderr = tostring(proc) }
  end
  return proc:wait(timeout or 3000)
end

local function parse_list(stdout)
  local instances = {}
  for line in (stdout or ""):gmatch("[^\n]+") do
    local ok, obj = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
    if ok and type(obj) == "table" and obj.name then
      obj.config = nil -- large and unused by the UI
      table.insert(instances, obj)
    end
  end
  table.sort(instances, function(a, b)
    return a.name < b.name
  end)
  return instances
end

M.cache = { instances = {}, time = 0 }

local function store(instances)
  M.cache = { instances = instances, time = vim.uv.now() }
  return instances
end

--- List instances asynchronously.
---@param cb fun(instances?: table[], err?: string)
function M.list(cb)
  M.run({ "list", "--format", "json" }, {}, function(res)
    if res.code ~= 0 then
      return cb(nil, vim.trim(res.stderr or "limactl list failed"))
    end
    cb(store(parse_list(res.stdout)))
  end)
end

function M.list_sync()
  local res = M.run_sync({ "list", "--format", "json" }, 2000)
  if res.code ~= 0 then
    return {}
  end
  return store(parse_list(res.stdout))
end

--- An instance's full (filled-in) config, from `limactl list --format json NAME`.
---@param cb fun(config?: table, err?: string)
function M.config(name, cb)
  M.run({ "list", "--format", "json", name }, {}, function(res)
    local line = res.code == 0 and (res.stdout or ""):match("[^\n]+")
    local ok, obj = pcall(vim.json.decode, line or "", { luanil = { object = true, array = true } })
    if not ok or type(obj) ~= "table" or type(obj.config) ~= "table" then
      local err = vim.trim(res.stderr or "")
      return cb(nil, err ~= "" and err or "could not read the instance config")
    end
    cb(obj.config)
  end)
end

local templates
function M.templates_sync()
  if templates then
    return templates
  end
  local res = M.run_sync({ "create", "--list-templates" }, 3000)
  if res.code ~= 0 then
    return {}
  end
  templates = vim.split(vim.trim(res.stdout or ""), "\n", { trimempty = true })
  return templates
end

--- Autostart registration: "login", "boot", false (off), or nil when unknown (non-macOS).
--- Lima writes a launchd plist named io.lima-vm.autostart.<instance>.
function M.autostart_status(name)
  if vim.fn.has("mac") ~= 1 then
    return nil
  end
  local label = "io.lima-vm.autostart." .. name .. ".plist"
  if vim.uv.fs_stat(vim.fs.joinpath(vim.uv.os_homedir(), "Library", "LaunchAgents", label)) then
    return "login"
  end
  if vim.uv.fs_stat(vim.fs.joinpath("/Library", "LaunchDaemons", label)) then
    return "boot"
  end
  return false
end

function M.lima_home()
  return vim.env.LIMA_HOME or vim.fs.joinpath(vim.uv.os_homedir(), ".lima")
end

function M.instance_dir(name)
  for _, inst in ipairs(M.cache.instances) do
    if inst.name == name and inst.dir then
      return inst.dir
    end
  end
  return vim.fs.joinpath(M.lima_home(), name)
end

return M
