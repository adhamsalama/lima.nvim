-- Browse and edit files inside an instance: limafs://<instance>/<path> buffers.
--   limafs://ctr/etc/hosts      absolute path
--   limafs://ctr/~/.bashrc      relative to the guest user's home
-- Reads and writes go through `limactl shell`, so they work wherever the shell does.
local actions = require("lima.actions")
local cli = require("lima.cli")

local M = {}

local SCHEME = "limafs://"

--- Shell prelude: expand a leading ~ in $1 into $p (paths are passed as arguments, never interpolated).
local PRELUDE = [[p=$1; case $p in "~") p=$HOME;; "~/"*) p=$HOME/${p#"~/"};; esac; ]]

local READ = PRELUDE
  .. [[if [ -d "$p" ]; then echo DIR; cd -- "$p" && pwd && ls -1Ap; ]]
  .. [[elif [ -e "$p" ]; then echo FILE; cat -- "$p"; else echo NEW; fi]]
local WRITE = PRELUDE .. [[cat > "$p"]]
local WRITE_SUDO = PRELUDE .. [[sudo tee -- "$p" > /dev/null]]

---@return string? instance, string? path
function M.parse(url)
  local inst, rest = url:match("^" .. vim.pesc(SCHEME) .. "([^/]+)(/?.*)$")
  if not inst then
    return nil
  end
  if rest == "" or rest == "/~" then
    return inst, "~"
  end
  if rest:sub(1, 3) == "/~/" then
    return inst, rest:sub(2)
  end
  return inst, rest
end

function M.url(inst, path)
  if path:sub(1, 1) == "~" then
    return SCHEME .. inst .. "/" .. path
  end
  return SCHEME .. inst .. path
end

local function join(dir, entry)
  return (dir:gsub("/+$", "")) .. "/" .. entry
end

local function parent(dir)
  local up = dir:gsub("/+$", ""):match("^(.*)/[^/]*$")
  return (up == nil or up == "") and "/" or up
end

--- Run a script in the guest synchronously (buffer reads/writes must finish before returning).
local function remote(inst, script, path, stdin)
  local cmd = cli.build({ "shell", "--workdir", "/", inst, "sh", "-c", script, "sh", path })
  local ok, proc = pcall(vim.system, cmd, { text = true, stdin = stdin })
  if not ok then
    return { code = -1, stdout = "", stderr = tostring(proc) }
  end
  return proc:wait(30000)
end

local function explain(inst, res)
  local err = vim.trim(res.stderr or "")
  if err:match("is stopped") or err:match("not running") then
    return ("%s is not running (start it with :Lima start %s)"):format(inst, inst)
  end
  err = err:match('msg="(.-)"') or err -- logrus line from limactl itself
  return err ~= "" and err or ("exit code " .. tostring(res.code))
end

local function split_output(out)
  local lines = vim.split(out or "", "\n", { plain = true })
  local eol = lines[#lines] == ""
  if eol then
    table.remove(lines)
  end
  return lines, eol
end

local function set_lines(buf, lines)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
end

local function show_dir(buf, inst, abs, entries)
  set_lines(buf, entries)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  vim.bo[buf].filetype = "limafs"
  vim.b[buf].limafs = { inst = inst, dir = abs }
  local function open_entry()
    local entry = vim.api.nvim_get_current_line()
    if entry ~= "" then
      vim.cmd.edit(vim.fn.fnameescape(M.url(inst, join(abs, entry))))
    end
  end
  local opts = { buffer = buf, silent = true, nowait = true }
  vim.keymap.set("n", "<CR>", open_entry, opts)
  vim.keymap.set("n", "-", function()
    vim.cmd.edit(vim.fn.fnameescape(M.url(inst, parent(abs))))
  end, opts)
  vim.keymap.set("n", "R", "<cmd>edit!<cr>", opts)
end

--- BufReadCmd handler
function M.read(buf, url)
  local inst, path = M.parse(url)
  if not inst then
    return
  end
  local res = remote(inst, READ, path)
  if res.code ~= 0 then
    actions.notify(("Cannot read %s: %s"):format(url, explain(inst, res)), vim.log.levels.ERROR)
    return
  end
  local lines, eol = split_output(res.stdout)
  local kind = table.remove(lines, 1)
  if kind == "DIR" then
    local abs = table.remove(lines, 1) or path
    return show_dir(buf, inst, abs, lines)
  end
  if kind == "FILE" then
    set_lines(buf, lines)
    vim.bo[buf].eol = eol or #lines == 0
    vim.bo[buf].fixeol = eol or #lines == 0
  else -- NEW
    set_lines(buf, {})
  end
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modified = false
  local ft = vim.filetype.match({ filename = path:gsub("^~", "/root"), buf = buf })
  if ft then
    vim.bo[buf].filetype = ft
  end
end

--- BufWriteCmd handler. `url` is the target (it differs from the buffer name for `:w limafs://...`).
function M.write(buf, url)
  local inst, path = M.parse(url)
  if not inst then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local data = table.concat(lines, "\n")
  if #lines > 0 and (vim.bo[buf].eol or vim.bo[buf].fixeol) then
    data = data .. "\n"
  end
  local res = remote(inst, WRITE, path, data)
  if res.code ~= 0 and (res.stderr or ""):lower():match("permission denied") then
    if vim.fn.confirm(("Permission denied writing %s. Write with sudo?"):format(path), "&Yes\n&No", 1) == 1 then
      res = remote(inst, WRITE_SUDO, path, data)
    end
  end
  if res.code ~= 0 then
    actions.notify(("Cannot write %s: %s"):format(url, explain(inst, res)), vim.log.levels.ERROR)
    return
  end
  if url == vim.api.nvim_buf_get_name(buf) then
    vim.bo[buf].modified = false
  end
  actions.notify(("Wrote %s:%s (%d lines)"):format(inst, path, #lines))
end

--- :Lima files [name] [path] — open a directory (default: home) or file in the guest.
function M.open(name, path)
  actions.pick(name, { use_default = true, prompt = "Browse files of" }, function(n)
    vim.cmd.edit(vim.fn.fnameescape(M.url(n, path and path ~= "" and path or "~")))
  end)
end

--- :Lima copy SRC... DST — `limactl copy -r`; guest paths are written INSTANCE:PATH.
---@param args string[]
function M.copy(args)
  if #args < 2 then
    return actions.notify("Usage: :Lima copy SRC... DST (guest paths as instance:path)", vim.log.levels.WARN)
  end
  local argv = { "copy", "-r" }
  local inst
  for _, a in ipairs(args) do
    local guest = a:match("^([%w._-]+):")
    if guest then
      inst = inst or guest
      table.insert(argv, a)
    else
      table.insert(argv, vim.fn.expand(a)) -- host path: expand %, ~, etc.
    end
  end
  if not inst then
    return actions.notify("One of the paths must be in the guest (instance:path)", vim.log.levels.WARN)
  end
  actions.run(inst, "Copying", argv)
end

--- Completion for :Lima copy: host files, plus "instance:" prefixes.
function M.complete_copy(arglead)
  if arglead:match("^[%w._-]+:") then
    return {}
  end
  local items = vim.fn.getcompletion(arglead, "file")
  for _, inst in ipairs(cli.list_sync()) do
    table.insert(items, inst.name .. ":")
  end
  return items
end

return M
