# lima.nvim

> [!WARNING]
> This project is fully AI-generated, and I have not reviewed the code. Use it at your own risk.

Manage [Lima](https://lima-vm.io) VMs from Neovim: a live dashboard, async start/stop/create/delete,
shells and commands in terminal windows, `lima.yaml` editing with validation, logs, and a statusline component.

Requires Neovim ≥ 0.10 and `limactl` in `$PATH`.

## Install

```lua
-- lazy.nvim
{
  "you/lima.nvim",
  cmd = "Lima",
  keys = {
    { "<leader>ll", "<cmd>Lima<cr>", desc = "Lima dashboard" },
    { "<leader>ls", "<cmd>Lima shell<cr>", desc = "Lima shell" },
  },
  opts = {},
}
```

`setup()` is optional; the `:Lima` command works without it.

## Commands

| Command | Description |
| --- | --- |
| `:Lima` | Open the dashboard |
| `:Lima shell [name]` | Interactive shell (uses Neovim's cwd when it's mounted) |
| `:Lima exec {cmd}` | Run `{cmd}` in the default instance in a terminal |
| `:Lima start/stop/restart [name]` | Async; `:Lima! stop` forces |
| `:Lima create [template] [name]` | Create from a template (completes templates), file, or URL; the final dialog can start it, create only, customize CPUs/memory/disk, mount your home, or copy a directory in. New VMs get no host mounts unless you pick "Mount home" (or set `create.mount_home = true`). "Copy a directory…" (default: Neovim's cwd) starts the VM and copies the directory to the guest's `~/<name>` with `limactl copy -r`: a writable copy whose changes stay in the VM, e.g. a repo for an AI agent to work on |
| `:Lima delete [name]` | Delete (asks to confirm) |
| `:Lima edit [name]` | Edit `lima.yaml`, validated on write |
| `:Lima info [name]` | Full instance details (YAML) |
| `:Lima journal [name] [args...]` | The guest's journald logs for the current boot (`sudo journalctl -b`), in a buffer; extra args go to journalctl, e.g. `-u docker`. `R` reloads |
| `:Lima logs [serial] [name]` | Host agent log, or serial console log |
| `:Lima rename [old] [new]` | Rename a stopped instance |
| `:Lima resources [name]` | Change CPUs, memory and disk (`limactl edit`); offers a restart if running |
| `:Lima mounts [name]` | Edit host directories mounted in the VM, one per line: `ro\|rw <host path> [-> <guest path>]`. `:w` applies (`limactl edit`) and offers a restart if running; no lines means no mounts |
| `:Lima clone [name] [new]` | Clone an instance |
| `:Lima reset [name]` | Factory reset (wipes the disk; asks to confirm) |
| `:Lima autostart [name] [on\|off]` | Start the VM at login (`limactl autostart`); toggles without on/off. Shown as 󰐥 in the dashboard |
| `:Lima files [name] [path]` | Browse/edit files in the guest (default: home). `<CR>` opens, `-` goes up, `:w` saves (offers sudo on permission denied) |
| `:Lima copy SRC... DST` | `limactl copy -r`; guest paths as `instance:path`, host paths expand `%`/`~` |
| `:Lima protect/unprotect [name]` | Toggle delete protection |
| `:Lima use [name]` | Set the default instance for this session |
| `:Lima images [cached\|available]` | Cached VM images (size, date, which instances use them; `d` delete, `P` prune unused) or every distro image Lima's templates can download for your arch. `<Tab>` switches, `c` creates a VM from an available image, `y` yanks the URL |
| `:Lima output` | Streamed output of all actions |

With no name you get a picker (`vim.ui.select`); if only one instance fits, it's used directly.
Unknown names are rejected (plain `limactl start <name>` would create a new VM).

Default instance for `shell`/`exec`: `:Lima use` → `default_instance` → `$LIMA_INSTANCE` → the only instance → prompt.

## Dashboard keys

`<CR>`/`x` shell · `s` start · `S` stop · `r` restart · `D` delete · `c` create · `e` edit ·
`i` info · `l` journal · `L` host agent log · `n` rename · `p` protect · `u` use · `o` output · `I` images · `M` resources · `C` clone · `F` factory reset · `f` files · `m` mounts · `a` autostart · `R` refresh · `?` help · `q` close

`:Lima toggle` reopens whatever you were last on: the dashboard where you left it (cursor, scroll,
help list), or the shell you opened from it, still running. Run it again to hide it.

## Configuration

```lua
require("lima").setup({
  cmd = "limactl",
  default_instance = nil,
  notify = true,
  dashboard = {
    layout = "float", -- float | split | vsplit | tab
    width = 0.8, height = 0.5,
    watch = true, -- refresh on `limactl watch` events instead of polling
    watch_poll_interval = 30000, -- slow poll alongside watch
    refresh_interval = 3000, -- poll interval without watch (ms, 0 = off)
    keymaps = { shell = { "<CR>", "x" }, start = "s", stop = "S", --[[ ... ]] },
  },
  terminal = {
    layout = "float", -- float | split | vsplit | tab | current
    size = 0.4, width = 0.85, height = 0.8,
    close_on_exit = true,
  },
  shell = { start = true, shell = nil },
  create = {
    start = "ask", -- true | false | "ask"
    mount_home = false, -- true keeps the template's mounts (usually ~, read-only)
  },
  statusline = { interval = 10000, icon = "󰍛 " },
})
```

## Statusline

```lua
-- lualine
sections = { lualine_x = { require("lima").statusline } }
```

Returns running instance names (e.g. `󰍛 ctr`) and never blocks.

## API & events

```lua
local lima = require("lima")
lima.open() lima.toggle() lima.shell(name) lima.exec("make test", name)
lima.start(name) lima.stop(name, force) lima.create("docker", "dev")
lima.list(function(instances, err) end)
```

`User LimaUpdate` fires when an action starts or finishes, or (while the dashboard is open) when
`limactl watch` reports a state change.

The dashboard listens to `limactl watch --json` instead of polling, and shows boot progress
(e.g. `3/6 Persistent SSH ControlMaster`) for instances started anywhere. Without `watch` (older
Lima) it falls back to polling every `refresh_interval`.

`<Plug>(lima-dashboard)` and `<Plug>(lima-shell)` are available for mappings.

Guest files open as `limafs://<instance>/<path>` buffers (`limafs://ctr/etc/hosts`,
`limafs://ctr/~/.bashrc`); you can also `:edit` those names directly. Reads and writes go
through `limactl shell`, so the instance must be running.

Run `:checkhealth lima` to diagnose setup.
