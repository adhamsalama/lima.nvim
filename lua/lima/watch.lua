-- Event stream from `limactl watch --json`, used instead of polling while the dashboard is open.
local cli = require("lima.cli")

local M = {}

--- instance name -> current start progress, e.g. "3/6 Persistent SSH ControlMaster"
---@type table<string, string>
M.progress = {}

local proc ---@type vim.SystemObj?
local users = 0
local debounce ---@type uv.uv_timer_t?
local on_lost ---@type fun()?
local ports = {} ---@type table<string, integer>

local function notify_change()
  if not debounce then
    debounce = vim.uv.new_timer()
  end
  -- coalesce bursts (a boot emits dozens of events) into one refresh
  debounce:start(150, 0, vim.schedule_wrap(function()
    vim.api.nvim_exec_autocmds("User", { pattern = "LimaUpdate", modeline = false })
  end))
end

--- Handle one event line. Returns true when it should trigger a refresh.
function M.handle(line)
  local ok, obj = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
  if not ok or type(obj) ~= "table" or not obj.instance or type(obj.event) ~= "table" then
    return false
  end
  local name, status = obj.instance, obj.event.status or {}
  if status.running or status.exiting then
    M.progress[name] = nil
    return true
  end
  local p = status.requirementProgress
  if type(p) == "table" and p.description then
    local text ---@type string?
    if not p.done then
      text = ("%s/%s %s"):format(p.step or "?", p.total or "?", p.description)
    end
    if M.progress[name] ~= text then
      M.progress[name] = text
      return true
    end
    return false
  end
  -- sshLocalPort repeats on every event; only a new port matters. Port forwards etc.
  -- don't change anything the dashboard shows.
  if status.sshLocalPort and ports[name] ~= status.sshLocalPort then
    ports[name] = status.sshLocalPort
    return true
  end
  return false
end

local function start()
  local partial = ""
  local ok, p = pcall(vim.system, cli.build({ "watch", "--json" }), {
    text = true,
    stdout = function(_, data)
      if not data then
        return
      end
      local lines = vim.split(partial .. data, "\n", { plain = true })
      partial = table.remove(lines)
      local changed = false
      for _, l in ipairs(lines) do
        changed = M.handle(l) or changed
      end
      if changed then
        vim.schedule(notify_change)
      end
    end,
  }, function()
    vim.schedule(function()
      local was_wanted = users > 0 and proc ~= nil
      proc = nil
      M.progress = {}
      if was_wanted and on_lost then
        on_lost() -- watch exited on its own (old Lima, crash): caller falls back to polling
      end
    end)
  end)
  if not ok then
    return false
  end
  proc = p
  return true
end

--- Start watching (ref-counted). Returns false if `limactl watch` could not be started.
---@param lost? fun() called if the watch process exits while still in use
function M.acquire(lost)
  users = users + 1
  on_lost = lost or on_lost
  if proc then
    return true
  end
  return start()
end

function M.release()
  users = math.max(0, users - 1)
  if users == 0 and proc then
    local p = proc
    proc = nil
    pcall(p.kill, p, 15)
    M.progress = {}
  end
end

function M.active()
  return proc ~= nil
end

return M
