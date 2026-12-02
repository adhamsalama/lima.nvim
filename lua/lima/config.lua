local M = {}

---@class lima.Config
M.defaults = {
  -- limactl executable
  cmd = "limactl",
  -- Instance used by :Lima shell/exec when none is given. Falls back to $LIMA_INSTANCE,
  -- then to the only instance if there is exactly one, otherwise you are prompted.
  default_instance = nil,
  -- Show vim.notify messages for actions
  notify = true,
  dashboard = {
    layout = "float", -- "float" | "split" | "vsplit" | "tab"
    width = 0.8, -- float only; <=1 is a fraction of the editor
    height = 0.5,
    border = nil, -- nil uses 'winborder' (or "rounded")
    watch = true, -- refresh on `limactl watch` events instead of polling
    watch_poll_interval = 30000, -- ms; slow poll alongside watch, for changes without events
    refresh_interval = 3000, -- ms; poll interval when watch is off or unavailable (0 disables)
    keymaps = {
      shell = { "<CR>", "x" },
      start = "s",
      stop = "S",
      restart = "r",
      delete = "D",
      create = "c",
      edit = "e",
      info = "i",
      journal = "l", -- guest's journald logs
      logs = "L", -- host agent log
      rename = "n",
      protect = "p",
      use = "u",
      output = "o",
      images = "I",
      resources = "M",
      clone = "C",
      factory_reset = "F",
      files = "f",
      mounts = "m",
      autostart = "a",
      refresh = "R",
      help = "?",
      close = { "q", "<Esc>" },
    },
  },
  terminal = {
    layout = "float", -- "float" | "split" | "vsplit" | "tab" | "current"
    size = 0.4, -- split height/width (fraction or absolute)
    width = 0.85, -- float only
    height = 0.8,
    close_on_exit = true, -- close the window when the process exits with code 0
  },
  shell = {
    start = true, -- pass --start to start a stopped instance
    shell = nil, -- e.g. "/bin/zsh"
  },
  create = {
    start = "ask", -- true | false | "ask": start the instance after creating it
    mount_home = false, -- keep the template's mounts (usually ~); false creates with no mounts
  },
  statusline = {
    interval = 10000, -- ms between background refreshes
    icon = "󰍛 ",
  },
}

---@type lima.Config
M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  -- keymap lists should replace, not merge by index
  if opts and opts.dashboard and opts.dashboard.keymaps then
    for k, v in pairs(opts.dashboard.keymaps) do
      M.options.dashboard.keymaps[k] = v
    end
  end
end

return M
