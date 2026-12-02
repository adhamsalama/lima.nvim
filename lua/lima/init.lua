local M = {}

function M.setup(opts)
  require("lima.config").setup(opts)
end

local function act(name)
  return function(...)
    return require("lima.actions")[name](...)
  end
end

M.start = act("start")
M.stop = act("stop")
M.restart = act("restart")
M.delete = act("delete")
M.create = act("create")
M.edit = act("edit")
M.info = act("info")
M.logs = act("logs")
M.shell = act("shell")
M.exec = act("exec")
M.rename = act("rename")
M.protect = act("protect")
M.use = act("use")
M.resources = act("resources")
M.clone = act("clone")
M.factory_reset = act("factory_reset")
M.autostart = act("autostart")
M.journal = act("journal")

--- Browse/edit files in a guest: require("lima").files("ctr", "/etc")
function M.files(name, path)
  require("lima.files").open(name, path)
end

--- Edit the host directories mounted into an instance
function M.mounts(name)
  require("lima.mounts").open(name)
end

function M.open()
  require("lima.dashboard").open()
end

function M.toggle()
  require("lima.dashboard").toggle()
end

---@param mode? "cached"|"available"
function M.images(mode)
  require("lima.images").open(mode)
end

function M.output()
  require("lima.log").open()
end

--- Async list of instances: `require("lima").list(function(instances, err) ... end)`
function M.list(cb)
  require("lima.cli").list(cb)
end

local last_refresh = 0
local refreshing = false

--- Statusline component: running instances, e.g. "󰍛 ctr default". Never blocks.
function M.statusline()
  local cli = require("lima.cli")
  local config = require("lima.config").options
  local now = vim.uv.now()
  if not refreshing and now - last_refresh > config.statusline.interval then
    refreshing = true
    last_refresh = now
    cli.list(function()
      refreshing = false
    end)
  end
  local names = {}
  for _, inst in ipairs(cli.cache.instances) do
    if inst.status == "Running" then
      table.insert(names, inst.name)
    end
  end
  if #names == 0 then
    return ""
  end
  return config.statusline.icon .. table.concat(names, " ")
end

return M
