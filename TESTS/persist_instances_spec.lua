-- Test code: when something here comes back nil -- a stored snapshot -- this file
-- must crash and name it. The nil guards LuaLS asks for below would hide the very
-- failure it exists to report.
---@diagnostic disable: need-check-nil
-- TESTS/persist_instances_spec.lua
-- Several Neovim instances on one project share one snapshot file. What one of
-- them does -- above all quitting -- must not lose what another one saved.
--
-- An "instance" is a private copy of the registry and of `persist`; the copies
-- share a store double, which stands in for the file.

local t = require("harness")

local M = {}

local KEY = "spotlight/state"
local OWN = { "spotlight.persist", "spotlight.core.registry", "spotlight.core.match" }

---@type table<string, any>
local disk = {}
local writes = 0
local store = {
  root = function()
    return "/proj/fake"
  end,
  save = function(key, data)
    writes = writes + 1
    disk[key] = vim.deepcopy(data)
    return true
  end,
  load = function(key)
    return vim.deepcopy(disk[key])
  end,
  clear = function(key)
    writes = writes + 1
    disk[key] = nil
    return true
  end,
}

---@internal
--- Start an instance: its own modules, the snapshot loaded, changes subscribed.
---@return table # add, remove, clear, quit, and the modules `registry` and `persist`.
local function start()
  local saved = {}
  for _, name in ipairs(OWN) do
    saved[name] = package.loaded[name]
    package.loaded[name] = nil
  end
  local registry, persist = require("spotlight.core.registry"), require("spotlight.persist")
  for _, name in ipairs(OWN) do
    package.loaded[name] = saved[name]
  end
  persist.setup()
  persist.load()
  return {
    registry = registry,
    persist = persist,
    add = function(text, origin)
      assert(registry.add({ text = text, kind = "literal" }, { origin = origin or false }))
    end,
    remove = function(text)
      assert(registry.remove(registry.find_by_text(text).id))
    end,
    clear = registry.clear,
    quit = persist.flush,
  }
end

---@internal
---@return string # The stored texts, sorted, comma-separated; "<none>" without a file.
local function stored()
  if not disk[KEY] then
    return "<none>"
  end
  local texts = {}
  for _, item in ipairs(disk[KEY].spotlights) do
    texts[#texts + 1] = item.text
  end
  table.sort(texts)
  return table.concat(texts, ",")
end

---@internal
--- The file as a session with these spotlights left it.
---@param ... string
local function project_with(...)
  disk[KEY] = nil
  local first = start()
  for _, text in ipairs({ ... }) do
    first.add(text)
  end
  first.quit()
  writes = 0
end

local function cases()
  -- ---------- an unchanged instance does not write on exit ----------
  project_with()
  local empty, busy = start(), start()
  busy.add("found")
  busy.quit()
  t.eq("unchanged: the other instance saved", stored(), "found")
  writes = 0
  empty.quit()
  t.eq("unchanged: quitting the empty one leaves the file alone", stored(), "found")
  t.eq("unchanged: ...and does not touch it", writes, 0)

  project_with("old")
  local idle, editing = start(), start()
  editing.add("new")
  editing.quit()
  idle.quit()
  t.eq("unchanged: quitting last does not restore the older state", stored(), "new,old")

  project_with("old")
  local alone = start()
  alone.clear()
  alone.quit()
  t.eq("changed: a cleared list is saved as cleared", stored(), "<none>")
end

function M.run()
  local config = require("spotlight.config")
  config.setup({ persist = { enable = true, default = true } })
  require("spotlight.core.palette").apply()
  t.with_modules({
    ["lib.nvim.store.project"] = store,
    -- Never fires: every write here is the one on exit.
    ["lib.nvim.debounce"] = {
      new = function()
        return { call = function() end, cancel = function() end }
      end,
    },
  }, cases)
  vim.fn.clearmatches()
  config.setup()
end

return M
