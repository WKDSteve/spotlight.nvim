-- TESTS/plugin_guard_spec.lua
-- `vim.g.loaded_spotlight = 1`, set before plugin/spotlight.lua runs, switches the plugin off.

local t = require("harness")

local M = {}

function M.run()
  local guard = vim.api.nvim_get_runtime_file("plugin/spotlight.lua", false)[1]
  local spotlight = require("spotlight")
  local function commands()
    return vim.fn.exists(":Spotlight") == 2
  end

  vim.g.loaded_spotlight, vim.g.spotlight_sourced = 1, nil
  vim.cmd.source(guard)
  spotlight.setup({})
  t.eq("switched off: setup() registers no command", commands(), false)

  vim.g.loaded_spotlight = nil
  vim.cmd.source(guard)
  vim.cmd.source(guard) -- a second source must not read as the user's switch
  spotlight.setup({})
  t.eq("switched on: setup() registers the command", commands(), true)
end

return M
