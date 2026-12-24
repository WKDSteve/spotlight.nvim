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

  -- ---------- what may no longer be persisted leaves the file ----------
  --
  -- Persistence is switched off so that those tokens are not on disk. Leaving the
  -- editor is enough for that, no other change is needed.
  local config = require("spotlight.config")
  project_with("token")
  config.setup({ persist = { enable = true, default = false } })
  local off1, off2 = start(), start()
  t.eq("default off: nothing is restored", off1.registry.count(), 0)
  off1.quit()
  t.eq("default off: the old token is gone after quitting", stored(), "<none>")
  off2.quit()
  t.eq("default off: a second instance does not bring it back", stored(), "<none>")
  config.setup({ persist = { enable = true, default = true } })

  for _, order in ipairs({ "a first", "b first" }) do
    disk[KEY] = {
      version = 1,
      spotlights = {
        { text = "secret", slot = 1, kind = "literal", origin = "logs/secret.log" },
        { text = "old", slot = 2, kind = "literal", origin = "logs/ok.log" },
      },
      persist_exceptions = { ["logs/secret.log"] = false },
    }
    local a, b = start(), start()
    b.add("from-b")
    if order == "a first" then
      a.quit()
      t.eq("excepted file: only its token is removed", stored(), "old")
      b.quit()
    else
      b.quit()
      a.quit()
    end
    t.eq(("excepted file, %s: the other instance's change is kept"):format(order), stored(), "from-b,old")
    t.eq("excepted file: the exception stays", disk[KEY].persist_exceptions["logs/secret.log"], false)
    writes = 0
    start().quit()
    t.eq("excepted file: a clean file is not written again", writes, 0)
  end

  -- ---------- both changed: nobody's change is lost, in either order ----------
  for _, order in ipairs({ "a first", "b first" }) do
    ---@param a table
    ---@param b table
    local function quit_both(a, b)
      local first, last = a, b
      if order == "b first" then
        first, last = b, a
      end
      first.quit()
      last.quit()
    end

    project_with("old")
    local a, b = start(), start()
    a.add("from-a")
    b.add("from-b")
    quit_both(a, b)
    t.eq(order .. ": both added", stored(), "from-a,from-b,old")

    project_with()
    a, b = start(), start()
    a.add("from-a")
    b.add("from-b")
    quit_both(a, b)
    t.eq(order .. ": both added to an empty project", stored(), "from-a,from-b")

    project_with("old", "gone")
    a, b = start(), start()
    a.remove("gone")
    b.add("from-b")
    quit_both(a, b)
    t.eq(order .. ": a removal is not undone by the other one", stored(), "from-b,old")

    project_with("one", "two", "three")
    a, b = start(), start()
    a.clear()
    a.add("fresh")
    b.remove("two")
    quit_both(a, b)
    t.eq(order .. ": cleared in one, removed in the other", stored(), "fresh")

    project_with("old", "two")
    a, b = start(), start()
    a.registry.set_locked(a.registry.find_by_text("old").id, true)
    b.registry.set_line(b.registry.find_by_text("two").id, true)
    quit_both(a, b)
    t.eq(order .. ": the lock set in one is kept", disk[KEY].spotlights[1].locked, true)
    t.eq(order .. ": and the line mode set in the other", disk[KEY].spotlights[2].line, true)

    -- `persist off` in one instance holds for what the other one writes, too:
    -- the point of it is that tokens from that file do not reach the disk.
    project_with("old")
    a, b = start(), start()
    a.persist.set_exception("logs/secret.log", false)
    b.persist.set_exception("logs/b.log", true)
    b.add("token", "logs/secret.log")
    quit_both(a, b)
    t.eq(order .. ": persist off holds across instances", stored(), "old")
    t.eq(order .. ": the exception is kept", disk[KEY].persist_exceptions["logs/secret.log"], false)
    t.eq(order .. ": and the other one's", disk[KEY].persist_exceptions["logs/b.log"], true)
  end

  -- What another instance saved stays through every later save of this one, and
  -- is not taken for a removal because it is not in the own list.
  project_with("old")
  local long, brief = start(), start()
  brief.add("brief")
  brief.quit()
  long.add("one")
  long.quit()
  long.add("two")
  long.quit()
  long.remove("one")
  long.quit()
  t.eq("repeated saves: the other instance's spotlight stays", stored(), "brief,old,two")
  t.eq("repeated saves: and the running list is left alone", long.registry.find_by_text("brief"), nil)

  -- A toggle on and off again is no change to the file's content.
  project_with("old")
  local undecided = start()
  undecided.add("x")
  undecided.remove("x")
  undecided.quit()
  t.eq("on and off again: the file is as it was", stored(), "old")

  -- After a `:cd` the own list is new to the other project, not a list of
  -- removals or of things already there.
  project_with("theirs")
  local moved = disk[KEY]
  disk[KEY] = nil
  local mover = start()
  mover.add("mine")
  mover.quit()
  disk[KEY] = moved
  local real_root = store.root
  store.root = function()
    return "/proj/other"
  end
  mover.add("later")
  mover.quit()
  store.root = real_root
  t.eq("another project: its own spotlights are kept", stored(), "later,mine,theirs")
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
