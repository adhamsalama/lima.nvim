local config = require("lima.config")

local M = {}

local function dim(v, total)
  if v <= 1 then
    return math.max(1, math.floor(total * v))
  end
  return math.floor(v)
end

--- Open a window according to `layout` and return its id.
function M.open_window(layout, opts)
  opts = opts or {}
  if layout == "float" then
    local width = dim(opts.width or 0.8, vim.o.columns)
    local height = dim(opts.height or 0.8, vim.o.lines - 2)
    local buf = vim.api.nvim_create_buf(false, true)
    local border = opts.border
    if border == nil and (vim.o.winborder or "") == "" then
      border = "rounded"
    end
    return vim.api.nvim_open_win(buf, true, {
      relative = "editor",
      width = width,
      height = height,
      row = math.floor((vim.o.lines - 2 - height) / 2),
      col = math.floor((vim.o.columns - width) / 2),
      style = "minimal",
      border = border,
      title = opts.title and (" " .. opts.title .. " ") or nil,
      title_pos = opts.title and "center" or nil,
      footer = opts.footer,
      footer_pos = opts.footer and "center" or nil,
    }),
      buf
  elseif layout == "tab" then
    vim.cmd("tabnew")
  elseif layout == "vsplit" then
    vim.cmd(("botright %dvsplit"):format(dim(opts.size or 0.4, vim.o.columns)))
  elseif layout == "split" then
    vim.cmd(("botright %dsplit"):format(dim(opts.size or 0.4, vim.o.lines)))
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(0, buf)
  return vim.api.nvim_get_current_win(), buf
end

--- The shell the user was last in, so the plugin can return to it (see dashboard.toggle).
---@type integer?
M.last = nil

--- Show an existing terminal buffer again.
function M.show(buf)
  local topts = config.options.terminal
  local win, placeholder = M.open_window(topts.layout, { width = topts.width, height = topts.height, size = topts.size })
  vim.api.nvim_win_set_buf(win, buf)
  pcall(vim.api.nvim_buf_delete, placeholder, { force = true })
  vim.cmd.startinsert()
end

--- Run `cmd` in a terminal window. With `keep`, closing the window hides the terminal
--- instead of deleting it, so it can be shown again.
---@param cmd string[]
---@param opts? { title?: string, cwd?: string, layout?: string, keep?: boolean, on_close?: fun() }
--- on_close runs after a clean exit closed the (visible) terminal window.
function M.run(cmd, opts)
  opts = opts or {}
  local topts = config.options.terminal
  local _, buf = M.open_window(opts.layout or topts.layout, {
    width = topts.width,
    height = topts.height,
    size = topts.size,
    title = opts.title,
  })
  if opts.keep then
    vim.bo[buf].bufhidden = "hide"
  end
  local job_opts = {
    cwd = opts.cwd,
    on_exit = function(_, code)
      vim.schedule(function()
        if M.last == buf then
          M.last = nil
        end
        if code == 0 and topts.close_on_exit then
          local visible = #vim.fn.win_findbuf(buf) > 0
          -- it may have been hidden and shown again in another window since it started
          for _, w in ipairs(vim.fn.win_findbuf(buf)) do
            if #vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(w)) > 1 then
              pcall(vim.api.nvim_win_close, w, true)
            end
          end
          if vim.api.nvim_buf_is_valid(buf) then
            pcall(vim.api.nvim_buf_delete, buf, { force = true })
          end
          if visible and opts.on_close then
            opts.on_close()
          end
        end
      end)
    end,
  }
  local ok, err
  if vim.fn.has("nvim-0.11") == 1 then
    job_opts.term = true
    ok, err = pcall(vim.fn.jobstart, cmd, job_opts)
  else
    ok, err = pcall(vim.fn.termopen, cmd, job_opts)
  end
  if not ok then
    vim.notify("lima.nvim: " .. tostring(err), vim.log.levels.ERROR)
    return
  end
  if opts.title then
    pcall(vim.api.nvim_buf_set_name, buf, ("lima://%s//%d"):format(opts.title, buf))
  end
  vim.cmd.startinsert()
  return buf
end

return M
