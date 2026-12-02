-- Edit the host directories mounted into an instance (`limactl edit --set '.mounts = [...]'`).
local actions = require("lima.actions")
local cli = require("lima.cli")
local terminal = require("lima.terminal")

local M = {}

local HELP = {
  "# One mount per line: ro|rw <host path> [-> <guest path>]",
  "# :w applies (a running VM is offered a restart) · q closes · no lines = no mounts",
}

local function same(a, b)
  return vim.fs.normalize(a) == vim.fs.normalize(b)
end

---@param mounts table[] lima.yaml mounts
---@return string[]
function M.format(mounts)
  local lines = {}
  for _, m in ipairs(mounts or {}) do
    local line = (m.writable and "rw " or "ro ") .. m.location
    if m.mountPoint and m.mountPoint ~= "" and not same(m.mountPoint, m.location) then
      line = line .. " -> " .. m.mountPoint
    end
    table.insert(lines, line)
  end
  return lines
end

---@param lines string[]
---@return { location: string, writable: boolean, mountPoint?: string }[]? entries
---@return string? err
function M.parse(lines)
  local entries, seen = {}, {}
  for i, raw in ipairs(lines) do
    local l = vim.trim(raw)
    if l ~= "" and not l:match("^#") then
      local mode, rest = l:match("^(%S+)%s+(.+)$")
      local writable = ({ ro = false, rw = true })[mode]
      if writable == nil then
        return nil, ("line %d: start with ro or rw, then the host path"):format(i)
      end
      local loc, mp = rest:match("^(.-)%s+%->%s+(.+)$")
      loc = vim.trim(loc or rest)
      if not loc:match("^[/~]") then
        return nil, ("line %d: host path must be absolute or start with ~: %s"):format(i, loc)
      end
      if mp and not mp:match("^[/~]") then
        return nil, ("line %d: guest path must be absolute or start with ~: %s"):format(i, mp)
      end
      local key = vim.fs.normalize(loc)
      if seen[key] then
        return nil, ("line %d: %s is already mounted"):format(i, loc)
      end
      seen[key] = true
      table.insert(entries, { location = loc, writable = writable, mountPoint = mp })
    end
  end
  return entries
end

--- The `--set` expression for `entries`. A mount that already exists keeps its other settings
--- (sshfs/9p/virtiofs options); a dropped `-> guest path` falls back to Lima's default.
---@param existing table[] current mounts (from `limactl list`)
function M.expression(entries, existing)
  local list = {}
  for _, e in ipairs(entries) do
    local obj = {}
    for _, m in ipairs(existing or {}) do
      if same(m.location, e.location) then
        obj = vim.deepcopy(m)
        break
      end
    end
    obj.location = e.location
    obj.writable = e.writable
    obj.mountPoint = e.mountPoint
    table.insert(list, obj)
  end
  -- cjson writes "/" as "\/"; keep paths readable for yq
  local json = #list == 0 and "[]" or vim.json.encode(list):gsub("\\/", "/")
  return ".mounts = " .. json
end

--- Current mounts of an instance, from `limactl list --format json`.
---@param cb fun(mounts?: table[], err?: string)
local function load(name, cb)
  cli.run({ "list", "--format", "json", name }, {}, function(res)
    local line = res.code == 0 and (res.stdout or ""):match("[^\n]+")
    local ok, obj = pcall(vim.json.decode, line or "", { luanil = { object = true, array = true } })
    if not ok or type(obj) ~= "table" or type(obj.config) ~= "table" then
      return cb(nil, vim.trim(res.stderr or "") ~= "" and vim.trim(res.stderr) or "could not read the instance config")
    end
    cb(obj.config.mounts or {})
  end)
end

local function warn_missing(entries)
  local missing = {}
  for _, e in ipairs(entries) do
    if vim.fn.isdirectory(vim.fs.normalize(e.location)) == 0 then
      table.insert(missing, e.location)
    end
  end
  if #missing > 0 then
    actions.notify("Not a directory on this host: " .. table.concat(missing, ", "), vim.log.levels.WARN)
  end
end

--- Open the mount editor for an instance.
function M.open(name)
  actions.pick(name, { prompt = "Edit mounts of" }, function(n)
    load(n, function(mounts, err)
      if not mounts then
        return actions.notify(("Mounts of %s: %s"):format(n, err), vim.log.levels.ERROR)
      end
      local bufname = ("lima://%s/mounts"):format(n)
      local old = vim.fn.bufnr(bufname)
      if old ~= -1 then
        pcall(vim.api.nvim_buf_delete, old, { force = true })
      end
      local win, buf = terminal.open_window("float", { width = 0.6, height = 0.4, title = "lima: mounts of " .. n })
      vim.api.nvim_buf_set_name(buf, bufname)
      vim.bo[buf].buftype = "acwrite"
      vim.bo[buf].bufhidden = "wipe"
      vim.bo[buf].swapfile = false
      vim.bo[buf].filetype = "limamounts"
      vim.wo[win].wrap = false

      local function set(list)
        mounts = list
        local lines = vim.list_extend(vim.deepcopy(HELP), M.format(list))
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        vim.bo[buf].modified = false
      end
      set(mounts)
      vim.api.nvim_win_set_cursor(win, { math.min(#HELP + 1, vim.api.nvim_buf_line_count(buf)), 0 })
      vim.api.nvim_buf_call(buf, function()
        vim.cmd([[syntax match Comment /^\s*#.*/]])
        vim.cmd([[syntax match Keyword /^\s*\(ro\|rw\)\>/]])
        vim.cmd([[syntax match Operator /\s->\s/]])
      end)

      vim.api.nvim_create_autocmd("BufWriteCmd", {
        buffer = buf,
        callback = function()
          local entries, perr = M.parse(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
          if not entries then
            return actions.notify("Mounts not saved: " .. perr, vim.log.levels.ERROR)
          end
          if table.concat(M.format(entries), "\n") == table.concat(M.format(mounts), "\n") then
            vim.bo[buf].modified = false
            return actions.notify("No changes")
          end
          warn_missing(entries)
          local inst
          for _, i in ipairs(cli.cache.instances) do
            if i.name == n then
              inst = i
            end
          end
          local args = { "edit", "--tty=false", "--set", M.expression(entries, mounts), n }
          -- run from the instance dir: on invalid YAML Lima saves lima.REJECTED.yaml in the cwd
          actions.run(n, "Editing mounts of", args, function(ok)
            if not ok then
              return
            end
            load(n, function(list)
              if list and vim.api.nvim_buf_is_valid(buf) then
                set(list)
              end
            end)
            if inst and inst.status == "Running" then
              if vim.fn.confirm(("Restart %q to apply the new mounts?"):format(n), "&Yes\n&No", 1) == 1 then
                actions.restart(n)
              end
            end
          end, { cwd = cli.instance_dir(n) })
        end,
      })
      vim.keymap.set("n", "q", function()
        if vim.bo[buf].modified and vim.fn.confirm("Discard unsaved mount changes?", "&Yes\n&No", 2) ~= 1 then
          return
        end
        vim.cmd("close!")
      end, { buffer = buf, silent = true, nowait = true })
    end)
  end)
end

return M
