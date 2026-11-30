local M = {}

function M.check()
  local health = vim.health
  local config = require("lima.config").options
  local cli = require("lima.cli")

  health.start("lima.nvim")
  if vim.fn.has("nvim-0.10") == 1 then
    health.ok("Neovim " .. tostring(vim.version()))
  else
    health.error("Neovim >= 0.10 is required")
  end

  if vim.fn.executable(config.cmd) ~= 1 then
    health.error(("`%s` not found in $PATH"):format(config.cmd), { "Install Lima: https://lima-vm.io (e.g. `brew install lima`)" })
    return
  end
  local res = cli.run_sync({ "--version" })
  if res.code == 0 then
    health.ok(vim.trim(res.stdout))
  else
    health.warn("`limactl --version` failed: " .. vim.trim(res.stderr or ""))
  end

  health.info("LIMA_HOME: " .. cli.lima_home())
  local instances = cli.list_sync()
  health.ok(("%d instance(s): %s"):format(
    #instances,
    table.concat(
      vim.tbl_map(function(i)
        return ("%s (%s)"):format(i.name, i.status)
      end, instances),
      ", "
    )
  ))
end

return M
