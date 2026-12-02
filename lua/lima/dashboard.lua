local actions = require("lima.actions")
local cli = require("lima.cli")
local config = require("lima.config")
local terminal = require("lima.terminal")
local watch = require("lima.watch")

local M = {}

local ns = vim.api.nvim_create_namespace("lima_dashboard")

---@type { buf?: integer, win?: integer, timer?: uv.uv_timer_t, watching?: boolean, lines: table<integer, string>, instances: table[], err?: string, help: boolean, augroup?: integer }
local state = { lines = {}, instances = {}, help = false }

function M.set_hl()
  local links = {
    LimaRunning = "DiagnosticOk",
    LimaStopped = "Comment",
    LimaBroken = "DiagnosticError",
    LimaPending = "DiagnosticWarn",
    LimaHeader = "Title",
    LimaColumn = "Comment",
    LimaName = "Identifier",
    LimaDefault = "Special",
    LimaKey = "Special",
  }
  for group, link in pairs(links) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
end

local function bytes(n)
  if type(n) ~= "number" or n <= 0 then
    return "-"
  end
  local units = { "B", "KiB", "MiB", "GiB", "TiB" }
  local i = 1
  while n >= 1024 and i < #units do
    n = n / 1024
    i = i + 1
  end
  return (n == math.floor(n) and "%d%s" or "%.1f%s"):format(n, units[i])
end

local function status_hl(status, pending)
  if pending then
    return "LimaPending"
  elseif status == "Running" then
    return "LimaRunning"
  elseif status == "Stopped" then
    return "LimaStopped"
  end
  return "LimaBroken"
end

local function is_open()
  return state.win and vim.api.nvim_win_is_valid(state.win) and state.buf and vim.api.nvim_buf_is_valid(state.buf)
end

local help_lines = {
  { "<CR>/x", "shell" },
  { "s", "start" },
  { "S", "stop (! force: use :Lima! stop)" },
  { "r", "restart" },
  { "D", "delete" },
  { "c", "create" },
  { "e", "edit lima.yaml" },
  { "i", "info" },
  { "l", "journal (journald logs)" },
  { "L", "host agent log" },
  { "n", "rename" },
  { "p", "toggle protect" },
  { "u", "use as default" },
  { "o", "output of actions" },
  { "I", "cached images" },
  { "M", "change CPUs/memory/disk" },
  { "C", "clone" },
  { "F", "factory reset" },
  { "f", "browse files" },
  { "m", "edit mounts" },
  { "a", "toggle autostart at login" },
  { "R", "refresh" },
  { "q", "close" },
}

function M.render()
  if not is_open() then
    return
  end
  local buf = state.buf
  local rows, hls = {}, {}
  -- read the cursor's instance before the line map is rebuilt
  local cursor = vim.api.nvim_win_get_cursor(state.win)
  local cursor_name = state.lines[cursor[1]]
  state.lines = {}

  local function add(text, marks)
    table.insert(rows, text)
    for _, m in ipairs(marks or {}) do
      table.insert(hls, { #rows - 1, m[1], m[2], m[3] })
    end
  end

  local cols = { "NAME", "STATUS", "VM", "ARCH", "CPUS", "MEMORY", "DISK", "SSH" }
  local data = {}
  local default = actions.default_name()
  -- actions on instances `limactl list` doesn't show yet (create, clone) get a placeholder row
  local instances, listed, extra = vim.list_slice(state.instances), {}, {}
  for _, inst in ipairs(instances) do
    listed[inst.name] = true
  end
  for name in pairs(actions.pending) do
    if not listed[name] then
      table.insert(extra, { name = name })
    end
  end
  table.sort(extra, function(a, b)
    return a.name < b.name
  end)
  vim.list_extend(instances, extra)
  for _, inst in ipairs(instances) do
    local p = actions.pending[inst.name]
    -- structured boot progress from `limactl watch`, else the last log line of our own action
    local msg = watch.progress[inst.name] or (p and p.msg)
    local status = p and (p.label .. "…") or inst.status or "?"
    local ssh = inst.status == "Running" and inst.sshLocalPort and inst.sshLocalPort > 0
        and ("%s:%d"):format(inst.sshAddress or "127.0.0.1", inst.sshLocalPort)
      or "-"
    local name = inst.name
      .. (inst.name == default and " *" or "")
      .. (inst.protected and " 󰌾" or "")
      .. (cli.autostart_status(inst.name) and " 󰐥" or "")
    table.insert(data, {
      inst = inst,
      pending = p or (msg and true) or nil,
      msg = msg,
      cells = {
        name,
        status,
        inst.vmType or "-",
        inst.arch or "-",
        inst.cpus and tostring(inst.cpus) or "-",
        bytes(inst.memory),
        bytes(inst.disk),
        ssh,
      },
    })
  end

  local widths = {}
  for i, c in ipairs(cols) do
    widths[i] = vim.fn.strdisplaywidth(c)
    for _, d in ipairs(data) do
      widths[i] = math.max(widths[i], vim.fn.strdisplaywidth(d.cells[i]))
    end
  end
  local function fmt(cells)
    local parts, offsets, pos = {}, {}, 2
    for i, c in ipairs(cells) do
      local pad = widths[i] - vim.fn.strdisplaywidth(c)
      offsets[i] = { pos, pos + #c }
      table.insert(parts, c .. string.rep(" ", pad))
      pos = pos + #c + pad + 3
    end
    return ("  " .. table.concat(parts, "   ")):gsub("%s+$", ""), offsets
  end

  add("")
  if state.err then
    add("  " .. state.err, { { 2, -1, "LimaBroken" } })
  elseif #data == 0 then
    add("  No instances. Press c to create one.", { { 2, -1, "LimaStopped" } })
  else
    add((fmt(cols)), { { 0, -1, "LimaColumn" } })
    for _, d in ipairs(data) do
      local text, off = fmt(d.cells)
      local marks = {
        { off[1][1], off[1][2], d.inst.name == default and "LimaDefault" or "LimaName" },
        { off[2][1], off[2][2], status_hl(d.inst.status, d.pending) },
      }
      add(text, marks)
      state.lines[#rows] = d.inst.name
      if d.msg then
        add("    ↳ " .. d.msg, { { 0, -1, "LimaPending" } })
        state.lines[#rows] = d.inst.name
      end
    end
  end

  if state.help then
    add("")
    for _, h in ipairs(help_lines) do
      add(("  %-8s %s"):format(h[1], h[2]), { { 2, 2 + #h[1], "LimaKey" } })
    end
  end

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, rows)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, h in ipairs(hls) do
    local line_len = #rows[h[1] + 1]
    vim.api.nvim_buf_set_extmark(buf, ns, h[1], math.min(h[2], line_len), {
      end_col = h[3] == -1 and line_len or math.min(h[3], line_len),
      hl_group = h[4],
    })
  end

  -- Keep the cursor where it was across refreshes: on an instance line, follow that
  -- instance (its row can move when a progress line appears); anywhere else (help,
  -- blank lines) leave it on the same row. Only fall back to the first instance
  -- when the cursor had nothing to stay on (first render).
  local target
  if cursor_name then
    for lnum, name in pairs(state.lines) do
      if name == cursor_name and (not target or lnum < target) then
        target = lnum
      end
    end
  end
  if target then
    pcall(vim.api.nvim_win_set_cursor, state.win, { target, cursor[2] })
  elseif cursor[1] > 1 and cursor[1] <= #rows then
    pcall(vim.api.nvim_win_set_cursor, state.win, cursor)
  else
    for lnum in pairs(state.lines) do
      target = (not target or lnum < target) and lnum or target
    end
    if target then
      pcall(vim.api.nvim_win_set_cursor, state.win, { target, 2 })
    end
  end

  if vim.api.nvim_win_get_config(state.win).relative ~= "" then
    local running = #vim.tbl_filter(function(i)
      return i.status == "Running"
    end, state.instances)
    pcall(vim.api.nvim_win_set_config, state.win, {
      title = (" Lima · %d/%d running "):format(running, #state.instances),
      title_pos = "center",
    })
  end
end

function M.refresh()
  if not is_open() then
    return
  end
  cli.list(function(instances, err)
    state.err = err
    state.instances = instances or {}
    M.render()
  end)
end

local function current()
  if not is_open() then
    return nil
  end
  return state.lines[vim.api.nvim_win_get_cursor(state.win)[1]]
end

local function stop_timer()
  if state.timer then
    state.timer:stop()
    state.timer:close()
    state.timer = nil
  end
end

local function start_timer(interval)
  stop_timer()
  if interval and interval > 0 then
    state.timer = vim.uv.new_timer()
    state.timer:start(interval, interval, vim.schedule_wrap(M.refresh))
  end
end

--- Remember where the cursor was (instance + view), so reopening returns there.
local function save_view()
  if state.win and vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_win_get_buf(state.win) == state.buf then
    state.view = vim.api.nvim_win_call(state.win, vim.fn.winsaveview)
    state.view_name = state.lines[state.view.lnum]
  end
end

local function restore_view()
  if not (state.view and is_open()) then
    return
  end
  local view = vim.deepcopy(state.view)
  -- prefer the instance the cursor was on (its row may have moved); else the same row
  local row
  for lnum, name in pairs(state.lines) do
    if name == state.view_name and (not row or lnum < row) then
      row = lnum
    end
  end
  view.lnum = math.min(row or view.lnum, vim.api.nvim_buf_line_count(state.buf))
  vim.api.nvim_win_call(state.win, function()
    vim.fn.winrestview(view)
  end)
end

function M.close()
  save_view()
  stop_timer()
  if state.watching then
    state.watching = false
    watch.release()
  end
  if state.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
    state.augroup = nil
  end
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    if #vim.api.nvim_list_wins() > 1 then
      pcall(vim.api.nvim_win_close, state.win, true)
    end
  end
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    pcall(vim.api.nvim_buf_delete, state.buf, { force = true })
  end
  state.win, state.buf = nil, nil
end

-- dashboard key handlers
local handlers = {
  shell = function(n)
    if not n then
      return
    end
    M.close()
    -- exiting the shell returns to the dashboard it was opened from
    actions.shell(n, { on_close = M.open })
  end,
  start = function(n)
    if n then
      actions.start(n)
    end
  end,
  stop = function(n)
    if n then
      actions.stop(n)
    end
  end,
  restart = function(n)
    if n then
      actions.restart(n)
    end
  end,
  delete = function(n)
    if n then
      actions.delete(n)
    end
  end,
  create = function()
    actions.create()
  end,
  edit = function(n)
    if not n then
      return
    end
    M.close()
    actions.edit(n)
  end,
  info = function(n)
    if n then
      actions.info(n)
    end
  end,
  logs = function(n)
    if not n then
      return
    end
    M.close()
    actions.logs(n)
  end,
  journal = function(n)
    if not n then
      return
    end
    M.close()
    actions.journal(n)
  end,
  rename = function(n)
    if n then
      actions.rename(n)
    end
  end,
  protect = function(n)
    if n then
      actions.protect(n)
    end
  end,
  use = function(n)
    if n then
      actions.use(n)
    end
  end,
  output = function()
    M.close()
    require("lima.log").open()
  end,
  resources = function(n)
    if n then
      actions.resources(n)
    end
  end,
  clone = function(n)
    if n then
      actions.clone(n)
    end
  end,
  factory_reset = function(n)
    if n then
      actions.factory_reset(n)
    end
  end,
  autostart = function(n)
    if n then
      actions.autostart(n)
    end
  end,
  files = function(n)
    if not n then
      return
    end
    M.close()
    require("lima.files").open(n)
  end,
  mounts = function(n)
    if n then
      require("lima.mounts").open(n)
    end
  end,
  images = function()
    require("lima.images").open()
  end,
  refresh = function()
    M.refresh()
  end,
  help = function()
    state.help = not state.help
    M.render()
  end,
  close = function()
    M.close()
  end,
}

function M.open()
  if is_open() then
    vim.api.nvim_set_current_win(state.win)
    return M.refresh()
  end
  terminal.last = nil -- the dashboard is now the thing to return to
  M.set_hl()
  local dopts = config.options.dashboard
  local win, buf = terminal.open_window(dopts.layout, {
    width = dopts.width,
    height = dopts.height,
    size = dopts.height,
    border = dopts.border,
    title = "Lima",
    footer = " <CR> shell · s start · S stop · c create · D delete · ? help ",
  })
  state.win, state.buf = win, buf
  vim.bo[buf].filetype = "lima"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = false
  pcall(vim.api.nvim_buf_set_name, buf, "lima://dashboard")
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"

  for action, keys in pairs(dopts.keymaps) do
    if keys and handlers[action] then
      for _, key in ipairs(type(keys) == "table" and keys or { keys }) do
        vim.keymap.set("n", key, function()
          handlers[action](current())
        end, { buffer = buf, nowait = true, silent = true, desc = "lima: " .. action })
      end
    end
  end

  state.augroup = vim.api.nvim_create_augroup("lima_dashboard", { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = state.augroup,
    pattern = "LimaUpdate",
    callback = M.refresh,
  })
  vim.api.nvim_create_autocmd({ "BufWipeout", "WinClosed" }, {
    group = state.augroup,
    buffer = buf,
    callback = function()
      save_view() -- the window still exists here; M.close runs after it's gone
      vim.schedule(M.close)
    end,
  })
  if vim.api.nvim_win_get_config(win).relative ~= "" then
    vim.api.nvim_create_autocmd("WinLeave", {
      group = state.augroup,
      buffer = buf,
      callback = function()
        -- close the float when focus moves elsewhere (but not into vim.ui prompts)
        vim.schedule(function()
          local cur = vim.api.nvim_get_current_win()
          if cur ~= state.win and vim.api.nvim_win_get_config(cur).relative == "" and vim.fn.mode() == "n" then
            M.close()
          end
        end)
      end,
    })
  end

  -- Prefer events from `limactl watch`, with a slow poll for changes that emit none
  -- (e.g. an instance deleted from a terminal). Fall back to fast polling without it.
  if dopts.watch and watch.acquire(function()
    if is_open() then
      start_timer(dopts.refresh_interval)
    end
  end) then
    state.watching = true
    start_timer(dopts.watch_poll_interval)
  else
    start_timer(dopts.refresh_interval)
  end

  state.instances = cli.cache.instances
  M.render()
  restore_view()
  M.refresh()
end

--- Show or hide the plugin, returning to whatever was last open: the dashboard, or the shell
--- opened from it.
function M.toggle()
  if is_open() then
    return M.close()
  end
  local shell = terminal.last
  if shell and vim.api.nvim_buf_is_valid(shell) then
    local win = vim.fn.bufwinid(shell)
    if win ~= -1 then
      return vim.api.nvim_win_close(win, false) -- hide; the shell keeps running
    end
    return terminal.show(shell)
  end
  M.open()
end

return M
