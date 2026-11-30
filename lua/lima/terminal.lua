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

--- Run `cmd` in a terminal window.
---@param cmd string[]
---@param opts? { title?: string, cwd?: string, layout?: string }
function M.run(cmd, opts)
  opts = opts or {}
  local topts = config.options.terminal
  local win, buf = M.open_window(opts.layout or topts.layout, {
    width = topts.width,
    height = topts.height,
    size = topts.size,
    title = opts.title,
  })
  local job_opts = {
    cwd = opts.cwd,
    on_exit = function(_, code)
      if code == 0 and topts.close_on_exit then
        vim.schedule(function()
          if vim.api.nvim_win_is_valid(win) and #vim.api.nvim_tabpage_list_wins(0) > 1 then
            pcall(vim.api.nvim_win_close, win, true)
          end
          if vim.api.nvim_buf_is_valid(buf) then
            pcall(vim.api.nvim_buf_delete, buf, { force = true })
          end
        end)
      end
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
