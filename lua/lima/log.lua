-- The lima://output buffer: streamed output of every limactl action.
local M = {}

local bufname = "lima://output"

local function get_buf(create)
  if M.buf and vim.api.nvim_buf_is_valid(M.buf) then
    return M.buf
  end
  if not create then
    return nil
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, bufname)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "limaoutput"
  vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, silent = true })
  M.buf = buf
  return buf
end

--- Turn logrus lines (`time=... level=info msg="..."`) into `[info] ...`.
local function pretty(line)
  line = line:gsub("\27%[[%d;?]*%a", "")
  local level, msg = line:match('level=(%w+) msg="(.-)"%s')
  if not level then
    level, msg = line:match('level=(%w+) msg="(.*)"$')
  end
  if level and msg then
    msg = msg:gsub('\\"', '"')
    local rest = line:match('msg=".-"%s+(.+)$')
    if rest and not rest:match("^time=") then
      msg = msg .. "  " .. rest
    end
    return ("[%s] %s"):format(level, msg), msg, level
  end
  return line, nil, nil
end

function M.append(lines)
  local buf = get_buf(true)
  vim.bo[buf].modifiable = true
  local count = vim.api.nvim_buf_line_count(buf)
  local first_empty = count == 1 and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
  vim.api.nvim_buf_set_lines(buf, first_empty and 0 or -1, -1, false, lines)
  vim.bo[buf].modifiable = false
  local last = vim.api.nvim_buf_line_count(buf)
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    vim.api.nvim_win_set_cursor(win, { last, 0 })
  end
end

function M.header(cmd)
  M.append({ "", ("── %s  $ %s"):format(os.date("%H:%M:%S"), table.concat(cmd, " ")) })
end

--- Returns a vim.system stdout/stderr handler that streams into the output buffer.
---@param on_msg? fun(msg: string, level?: string) called with each non-empty line (the message part for logrus lines)
function M.streamer(on_msg)
  local partial = ""
  local function flush(lines)
    vim.schedule(function()
      local out = {}
      for _, l in ipairs(lines) do
        local text, msg, level = pretty(l)
        table.insert(out, text)
        if on_msg and vim.trim(text) ~= "" then
          on_msg(msg or vim.trim(text), level)
        end
      end
      M.append(out)
    end)
  end
  return function(_, data)
    if not data then
      if partial ~= "" then
        flush({ partial })
        partial = ""
      end
      return
    end
    local text = partial .. (data:gsub("\r\n", "\n"))
    local lines = vim.split(text, "\n", { plain = true })
    partial = table.remove(lines)
    if #lines > 0 then
      flush(lines)
    end
  end
end

function M.open()
  local buf = get_buf(true)
  local win = vim.fn.bufwinid(buf)
  if win ~= -1 then
    vim.api.nvim_set_current_win(win)
  else
    vim.cmd("botright split")
    vim.api.nvim_win_set_buf(0, buf)
    vim.api.nvim_win_set_height(0, math.max(8, math.floor(vim.o.lines * 0.3)))
  end
  vim.api.nvim_win_set_cursor(0, { vim.api.nvim_buf_line_count(buf), 0 })
end

return M
