-- :Lima images — the VM images Lima has downloaded into its cache.
local actions = require("lima.actions")
local cli = require("lima.cli")
local log = require("lima.log")
local terminal = require("lima.terminal")

local M = {}

local ns = vim.api.nvim_create_namespace("lima_images")

function M.cache_dir()
  if vim.fn.has("mac") == 1 then
    return vim.fs.joinpath(vim.uv.os_homedir(), "Library", "Caches", "lima")
  end
  local xdg = vim.env.XDG_CACHE_HOME or vim.fs.joinpath(vim.uv.os_homedir(), ".cache")
  return vim.fs.joinpath(xdg, "lima")
end

local function read(path)
  local f = io.open(path, "r")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  return vim.trim(s)
end

local function dir_size(dir)
  local total = 0
  for name, type in vim.fs.dir(dir, { depth = 10 }) do
    if type == "file" then
      local st = vim.uv.fs_stat(vim.fs.joinpath(dir, name))
      -- disk usage, not apparent size: converted raw images are sparse
      total = total + (st and (st.blocks and st.blocks * 512 or st.size) or 0)
    end
  end
  return total
end

--- Instance name -> contents of its lima.yaml, to see which instances use an image.
local function instance_configs()
  local configs = {}
  for _, inst in ipairs(cli.list_sync()) do
    configs[inst.name] = read(vim.fs.joinpath(cli.instance_dir(inst.name), "lima.yaml")) or ""
  end
  return configs
end

---@return { dir: string, url: string, file: string, size: integer, complete: boolean, mtime: integer, used_by: string[] }[]
function M.list()
  local root = vim.fs.joinpath(M.cache_dir(), "download", "by-url-sha256")
  if not vim.uv.fs_stat(root) then
    return {}
  end
  local configs = instance_configs()
  local images = {}
  for hash, type in vim.fs.dir(root) do
    local dir = vim.fs.joinpath(root, hash)
    local url = type == "directory" and read(vim.fs.joinpath(dir, "url"))
    if url then
      local data = vim.uv.fs_stat(vim.fs.joinpath(dir, "data"))
      local used_by = {}
      for name, yaml in pairs(configs) do
        if yaml:find(url, 1, true) then
          table.insert(used_by, name)
        end
      end
      table.sort(used_by)
      table.insert(images, {
        dir = dir,
        url = url,
        file = url:match("([^/]+)$") or url,
        size = dir_size(dir),
        complete = data ~= nil,
        mtime = data and data.mtime.sec or 0,
        used_by = used_by,
      })
    end
  end
  table.sort(images, function(a, b)
    return a.mtime > b.mtime
  end)
  return images
end

local function bytes(n)
  local units = { "B", "KiB", "MiB", "GiB", "TiB" }
  local i = 1
  while n >= 1024 and i < #units do
    n = n / 1024
    i = i + 1
  end
  return ("%.1f%s"):format(n, units[i])
end

local state = { mode = "cached" }

local function host_arch()
  local m = vim.uv.os_uname().machine
  return (m == "arm64" or m == "aarch64") and "aarch64" or m
end

--- Parse the `images:` list of a Lima template (entries always start with `- location:`).
local function parse_images(path)
  local f = io.open(path, "r")
  if not f then
    return {}
  end
  local entries, cur, in_images = {}, nil, false
  for line in f:lines() do
    if line:match("^images:") then
      in_images = true
    elseif in_images and line:match("^%a") then
      break
    elseif in_images then
      local loc = line:match('^%- location:%s*"?([^"%s]+)"?')
      if loc then
        cur = { location = loc }
        table.insert(entries, cur)
      elseif cur then
        local key, val = line:match('^  (%a+):%s*"?([^"%s]+)"?')
        if key == "arch" or key == "variant" or key == "archVariant" then
          cur[key] = val
        end
      end
    end
  end
  f:close()
  return entries
end

local available_cache

--- Distro images Lima's templates can download for this host's architecture.
---@return { name: string, template: string, url: string, urls: string[], variant?: string }[]
function M.available()
  if available_cache then
    return available_cache
  end
  local res = cli.run_sync({ "info" }, 5000)
  local ok, info = pcall(vim.json.decode, res.stdout or "")
  if res.code ~= 0 or not ok or type(info) ~= "table" then
    return {}
  end
  local top = {}
  for _, t in ipairs(info.templates or {}) do
    top[t.name] = true
  end
  local arch = host_arch()
  local list = {}
  for _, t in ipairs(info.templates or {}) do
    local name = t.name:match("^_images/(.+)$")
    if name then
      local urls = {}
      local variant
      for _, e in ipairs(parse_images(t.location)) do
        if e.arch == arch and not e.archVariant then
          variant = variant or e.variant
          table.insert(urls, e.location)
        end
      end
      if #urls > 0 then
        table.insert(list, {
          name = name,
          -- prefer the top-level template (adds default mounts etc.) over the bare image
          template = top[name] and name or ("_images/" .. name),
          url = urls[1],
          urls = urls,
          variant = variant,
        })
      end
    end
  end
  table.sort(list, function(a, b)
    return a.name < b.name
  end)
  available_cache = list
  return list
end

local function build_cached(rows, hls)
  local images = M.list()
  local total = 0
  if #images == 0 then
    table.insert(rows, "  No cached images in " .. M.cache_dir())
    return images, total
  end
  local fw = 4
  for _, img in ipairs(images) do
    fw = math.max(fw, #img.file)
  end
  table.insert(rows, ("  %-9s  %-10s  %-" .. fw .. "s  %s"):format("SIZE", "DATE", "FILE", "USED BY"))
  table.insert(hls, { #rows - 1, 0, -1, "LimaColumn" })
  for _, img in ipairs(images) do
    total = total + img.size
    local date = img.complete and os.date("%Y-%m-%d", img.mtime) or "partial"
    local used = #img.used_by > 0 and table.concat(img.used_by, ", ") or "-"
    table.insert(rows, ("  %-9s  %-10s  %-" .. fw .. "s  %s"):format(bytes(img.size), date, img.file, used))
    state.lines[#rows] = img
    local lnum = #rows - 1
    if not img.complete then
      table.insert(hls, { lnum, 13, 23, "LimaBroken" })
    end
    table.insert(hls, { lnum, 25, 25 + #img.file, "LimaName" })
    if #img.used_by == 0 then
      table.insert(hls, { lnum, 27 + fw, -1, "LimaStopped" })
    end
  end
  return images, total
end

local function build_available(rows, hls)
  local list = M.available()
  if #list == 0 then
    table.insert(rows, "  Could not read Lima templates (limactl info failed)")
    return list
  end
  local cached = {}
  for _, img in ipairs(M.list()) do
    if img.complete then
      cached[img.url] = true
    end
  end
  local nw = 4
  for _, a in ipairs(list) do
    nw = math.max(nw, #a.name)
  end
  table.insert(rows, ("  %-" .. nw .. "s  %-6s  %s"):format("NAME", "CACHED", "IMAGE (" .. host_arch() .. ")"))
  table.insert(hls, { #rows - 1, 0, -1, "LimaColumn" })
  for _, a in ipairs(list) do
    a.cached = false
    for _, u in ipairs(a.urls) do
      a.cached = a.cached or cached[u] or false
    end
    local file = a.url:match("([^/]+)$") or a.url
    -- string.format pads by bytes, so build the (multibyte) mark cell by hand
    local cell = a.cached and ("✓" .. string.rep(" ", 5)) or string.rep(" ", 6)
    table.insert(rows, ("  %-" .. nw .. "s  %s  %s"):format(a.name, cell, file))
    state.lines[#rows] = a
    local lnum = #rows - 1
    table.insert(hls, { lnum, 2, 2 + #a.name, "LimaName" })
    if a.cached then
      table.insert(hls, { lnum, 4 + nw, 4 + nw + #"✓", "LimaRunning" })
    end
    table.insert(hls, { lnum, 6 + nw + #cell, -1, "LimaStopped" })
  end
  return list
end

local function render()
  local buf, win = state.buf, state.win
  if not (buf and vim.api.nvim_buf_is_valid(buf) and win and vim.api.nvim_win_is_valid(win)) then
    return
  end
  state.lines = {}
  local rows, hls = { "" }, {}
  local title, hint
  if state.mode == "available" then
    local list = build_available(rows, hls)
    title = (" Lima images · available · %d "):format(#list)
    hint = "  <Tab> cached · c create VM · y yank URL · R refresh · q close"
  else
    local images, total = build_cached(rows, hls)
    title = (" Lima images · cached · %d · %s "):format(#images, bytes(total))
    hint = "  <Tab> available · d delete · P prune unused · y yank URL · R refresh · q close"
  end
  table.insert(rows, "")
  table.insert(rows, hint)
  table.insert(hls, { #rows - 1, 0, -1, "Comment" })

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, rows)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, h in ipairs(hls) do
    local len = #rows[h[1] + 1]
    vim.api.nvim_buf_set_extmark(buf, ns, h[1], math.min(h[2], len), {
      end_col = h[3] == -1 and len or math.min(h[3], len),
      hl_group = h[4],
    })
  end
  pcall(vim.api.nvim_win_set_config, win, { title = title, title_pos = "center" })
  if not state.lines[vim.api.nvim_win_get_cursor(win)[1]] and state.lines[3] then
    vim.api.nvim_win_set_cursor(win, { 3, 2 })
  end
end

local function current()
  return state.lines and state.win and state.lines[vim.api.nvim_win_get_cursor(state.win)[1]]
end

local function delete()
  local img = current()
  if not img or state.mode ~= "cached" then
    return
  end
  local warn = #img.used_by > 0 and ("\nUsed by: %s (they keep their own disk copy)"):format(table.concat(img.used_by, ", "))
    or ""
  if vim.fn.confirm(("Delete cached image %s (%s)?%s"):format(img.file, bytes(img.size), warn), "&Yes\n&No", 2) ~= 1 then
    return
  end
  vim.fn.delete(img.dir, "rf")
  actions.notify("Deleted cached image " .. img.file)
  render()
end

local function prune()
  if state.mode ~= "cached" then
    return
  end
  if vim.fn.confirm("Prune cached images not referenced by any instance or template?", "&Yes\n&No", 2) ~= 1 then
    return
  end
  local args = { "prune", "--keep-referred" }
  log.header(cli.build(args))
  local stream = log.streamer()
  cli.run(args, { stdout = stream, stderr = stream }, function(res)
    if res.code == 0 then
      actions.notify("Pruned unused images")
    else
      actions.notify("limactl prune failed. See :Lima output", vim.log.levels.ERROR)
    end
    render()
  end)
end

---@param mode? "cached"|"available"
function M.open(mode)
  if mode then
    state.mode = mode
  end
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    vim.api.nvim_set_current_win(state.win)
    return render()
  end
  require("lima.dashboard").set_hl()
  local win, buf = terminal.open_window("float", { width = 0.8, height = 0.6, title = "Lima images" })
  state.win, state.buf = win, buf
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "limaimages"
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false
  local function map(key, fn)
    vim.keymap.set("n", key, fn, { buffer = buf, nowait = true, silent = true })
  end
  map("d", delete)
  map("D", delete)
  map("P", prune)
  map("R", function()
    available_cache = nil
    render()
  end)
  map("c", function()
    local a = current()
    if state.mode ~= "available" or not a then
      return actions.notify("Switch to the available view (<Tab>) to create a VM from an image", vim.log.levels.WARN)
    end
    actions.create(a.template, nil, {
      on_start = function()
        if state.win and vim.api.nvim_win_is_valid(state.win) then
          vim.api.nvim_win_close(state.win, true)
        end
        require("lima.dashboard").open()
      end,
    })
  end)
  map("<Tab>", function()
    state.mode = state.mode == "cached" and "available" or "cached"
    vim.api.nvim_win_set_cursor(state.win, { 1, 0 })
    render()
  end)
  map("y", function()
    local img = current()
    if img then
      vim.fn.setreg(vim.v.register, img.url)
      actions.notify("Yanked " .. img.url)
    end
  end)
  for _, key in ipairs({ "q", "<Esc>" }) do
    map(key, "<cmd>close<cr>")
  end
  render()
end

return M
