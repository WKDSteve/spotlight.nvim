-- Test code: when something here comes back nil -- a stored snapshot -- this file
-- must crash and name it. The nil guards LuaLS asks for below would hide the very
-- failure it exists to report.
---@diagnostic disable: need-check-nil
-- TESTS/key_case_spec.lua
-- File keys on Windows: the same path in another case is the same file, for the
-- prefix of the project root as well as for an exception and an origin. And the
-- snapshots written before that was so: they load, and nothing in them is lost.
--
-- Both platforms are driven on any host, through the platform module. The store
-- is a double, the real one is never touched.

local t = require("harness")

local M = {}

local KEY = "spotlight/state"
local OWN = { "spotlight.persist", "spotlight.core.registry", "spotlight.core.match", "spotlight.sets" }

---@type table<string, any>
local disk = {}
local windows = true
local root = "/proj/fake"

local store = {
  root = function()
    return root
  end,
  save = function(key, data)
    disk[key] = vim.deepcopy(data)
    return true
  end,
  load = function(key)
    return vim.deepcopy(disk[key])
  end,
  clear = function(key)
    disk[key] = nil
    return true
  end,
}

---@internal
--- A session of its own on the stored state: private modules, the snapshot loaded.
---@return table registry, table persist, table sets
local function start()
  local saved = {}
  for _, name in ipairs(OWN) do
    saved[name] = package.loaded[name]
    package.loaded[name] = nil
  end
  local registry, persist = require("spotlight.core.registry"), require("spotlight.persist")
  local sets = require("spotlight.sets")
  for _, name in ipairs(OWN) do
    package.loaded[name] = saved[name]
  end
  persist.load()
  return registry, persist, sets
end

---@internal
--- A snapshot as an older version wrote it.
---@param exceptions table<string, boolean>
---@param origins table<string, string> # text -> origin
local function old_state(exceptions, origins)
  local spotlights = {}
  for _, text in ipairs(vim.fn.sort(vim.tbl_keys(origins))) do
    spotlights[#spotlights + 1] = { text = text, slot = #spotlights + 1, kind = "literal", origin = origins[text], locked = true }
  end
  disk[KEY] = { version = 1, spotlights = spotlights, persist_exceptions = exceptions }
end

---@internal
---@param list table[]
---@return string # The texts, sorted, comma-separated.
local function texts(list)
  local out = {}
  for _, item in ipairs(list) do
    out[#out + 1] = item.text
  end
  table.sort(out)
  return table.concat(out, ",")
end

---@internal
---@param tbl table<string, boolean>
---@return string
local function entries(tbl)
  local out = {}
  for key, value in pairs(tbl) do
    out[#out + 1] = key .. "=" .. tostring(value)
  end
  table.sort(out)
  return table.concat(out, ",")
end

local function lookups()
  local path = require("spotlight.util.path")

  -- ---------- the root prefix, with letters outside ASCII ----------
  root = "/PROJ/ÜBUNG"
  local buf = vim.api.nvim_create_buf(false, false)
  vim.api.nvim_buf_set_name(buf, "/proj/übung/Logs/Äpp.log")
  windows = true
  t.eq("windows: an umlaut in the root is matched in either case", path.buffer_key(buf), "Logs/Äpp.log")
  windows = false
  t.eq("posix: another case is another directory", path.buffer_key(buf), "/proj/übung/Logs/Äpp.log")
  vim.api.nvim_buf_delete(buf, { force = true })
  root = "/proj/fake"

  -- ---------- one exception per file, in whatever case it is asked for ----------
  windows, disk = true, {}
  local registry, persist, sets = start()
  registry.add({ text = "secret", kind = "literal" }, { origin = "logs/app.log" })
  registry.add({ text = "plain", kind = "literal" }, { origin = "logs/other.log" })
  persist.set_exception("Logs/App.LOG", false)
  t.eq("windows: an exception applies in another case", persist.persists("logs/app.log"), false)
  t.eq("windows: and is an override there", persist.has_override("logs/app.log"), true)
  t.eq("windows: another file is not affected", persist.persists("logs/other.log"), true)
  t.eq("windows: an export leaves the spotlight out", texts(sets.export()), "plain")
  persist.save_now()
  t.eq("windows: its spotlight is not written", texts(disk[KEY].spotlights), "plain")

  persist.set_exception("LOGS/app.log", true)
  t.eq("windows: setting it again changes the one entry", entries(persist.exceptions()), "Logs/App.LOG=true")
  persist.save_now()
  t.eq("windows: in the file as well", entries(disk[KEY].persist_exceptions), "Logs/App.LOG=true")
  persist.set_exception("logs/APP.log", nil)
  t.eq("windows: and it is cleared in any case", entries(persist.exceptions()), "")
  persist.save_now()
  t.eq("windows: in the file as well, cleared", entries(disk[KEY].persist_exceptions), "")

  -- Another instance wrote the same file in another case in between.
  disk[KEY].persist_exceptions = { ["LOGS/APP.LOG"] = true }
  persist.set_exception("logs/app.log", false)
  persist.save_now()
  t.eq("windows: two instances share the entry", entries(disk[KEY].persist_exceptions), "LOGS/APP.LOG=false")

  windows, disk = false, {}
  registry, persist = start()
  registry.add({ text = "secret", kind = "literal" }, { origin = "logs/app.log" })
  persist.set_exception("Logs/App.LOG", false)
  persist.set_exception("logs/APP.log", true)
  t.eq("posix: another case is another file", persist.has_override("logs/app.log"), false)
  persist.save_now()
  t.eq("posix: its spotlight is written", texts(disk[KEY].spotlights), "secret")
  t.eq("posix: both entries are kept", entries(disk[KEY].persist_exceptions), "Logs/App.LOG=false,logs/APP.log=true")
  t.eq("posix: the snapshot has no new field", disk[KEY].keys_ignore_case, nil)
end

local function old_snapshots()
  local config = require("spotlight.config")

  for _, case in ipairs({
    { "off for one case only", { ["Logs/App.log"] = false }, "Logs/App.log=false" },
    { "off and on", { ["Logs/App.log"] = false, ["logs/app.log"] = true }, "Logs/App.log=false" },
    { "on and off", { ["LOGS/app.log"] = true, ["Logs/App.log"] = false }, "LOGS/app.log=false" },
  }) do
    local name, stored, merged = case[1], case[2], case[3]
    windows = true
    old_state(stored, { one = "logs/app.log", two = "logs/other.log" })
    local registry, persist = start()
    t.eq(name .. ": every stored spotlight comes back", texts(registry.all()), "one,two")
    t.eq(name .. ": the entries are one, the exception stays", entries(persist.exceptions()), merged)
    t.eq(name .. ": with its lock", registry.find_by_text("one").locked, true)
    registry.add({ text = "secret", kind = "literal" }, { origin = "LOGS/APP.LOG" })
    persist.save_now()
    t.eq(name .. ": they stay in the file, a new one is not written", texts(disk[KEY].spotlights), "one,two")
    t.eq(name .. ": the file has one entry", entries(disk[KEY].persist_exceptions), merged)
    registry = start()
    t.eq(name .. ": and they come back once more", texts(registry.all()), "one,two")
  end

  -- A NUL in a hand-edited file must not keep the rest from coming back.
  windows = true
  old_state({ ["Logs/App.log"] = false }, { one = "logs\0X.log", two = "logs/other.log" })
  local loads, nul_registry = pcall(start)
  t.eq("a NUL in an origin: the file loads", loads, true)
  t.eq("a NUL in an origin: all come back", loads and texts(nul_registry.all()), "one,two")

  -- A session that never loaded the file merges it all the same.
  old_state({ ["Logs/App.log"] = false }, { one = "logs/app.log" })
  local registry, persist = start()
  old_state({ ["Logs/App.log"] = false }, { one = "logs/app.log", late = "logs/app.log" })
  registry.add({ text = "mine", kind = "literal" }, { origin = false })
  persist.save_now()
  t.eq("written by an older instance meanwhile: nothing is lost", texts(disk[KEY].spotlights), "late,mine,one")

  -- The decision that departs from the default is the one that says something.
  config.setup({ persist = { enable = true, default = false } })
  old_state({ ["Logs/App.log"] = false, ["logs/app.log"] = true }, { one = "logs/app.log" })
  registry, persist = start()
  t.eq("default off: the stored spotlight comes back", texts(registry.all()), "one")
  t.eq("default off: with its origin", registry.all()[1].origin, "logs/app.log")
  t.eq("default off: the file stays opted in", entries(persist.exceptions()), "Logs/App.log=true")
  config.setup({ persist = { enable = true, default = true } })

  -- What today's rules wrote is filtered by them: `persist off` empties the file.
  windows, disk = true, {}
  registry, persist = start()
  registry.add({ text = "secret", kind = "literal" }, { origin = "logs/app.log" })
  persist.save_now()
  local other_persist = select(2, start())
  other_persist.set_exception("Logs/App.log", false)
  other_persist.save_now()
  t.eq("off in another case: the token leaves the file", texts(disk[KEY].spotlights), "")
  t.eq("off in another case: and does not come back", start().count(), 0)

  windows = false
  old_state({ ["Logs/App.log"] = false, ["logs/app.log"] = true }, { one = "logs/app.log", two = "Logs/App.log" })
  registry, persist = start()
  t.eq("posix: an old snapshot is read as before", texts(registry.all()), "one")
  t.eq("posix: with its origin", registry.all()[1].origin, "logs/app.log")
  t.eq("posix: and both entries", entries(persist.exceptions()), "Logs/App.log=false,logs/app.log=true")
end

function M.run()
  local config = require("spotlight.config")
  config.setup({ persist = { enable = true, default = true } })
  require("spotlight.core.palette").apply()
  t.with_modules({
    ["lib.nvim.store.project"] = store,
    ["lib.nvim.cross.platform.is_windows"] = function()
      return windows
    end,
    -- Never fires: every write here is an explicit one.
    ["lib.nvim.debounce"] = {
      new = function()
        return { call = function() end, cancel = function() end }
      end,
    },
  }, function()
    lookups()
    old_snapshots()
  end)
  vim.fn.clearmatches()
  config.setup()
end

return M
