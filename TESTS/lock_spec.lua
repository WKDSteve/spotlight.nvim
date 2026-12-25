-- Test code: when something here comes back nil -- a `pcall(require, ...)`,
-- a fixture read, a uv handle -- this file must crash and name it. The nil
-- guards LuaLS asks for below would hide the very failure it exists to report.
---@diagnostic disable: need-check-nil
-- TESTS/lock_spec.lua
-- Per-slot lock: `registry.set_locked`, `palette.next_slot`'s locked-aware
-- fallback (the one real algorithmic risk in this feature — an exhausted or
-- fully locked palette must never hang), snapshot/restore round-trip, and
-- the facade/`:Spotlight lock` surface.

local t = require("harness")

local M = {}

--- Eight locked spotlights and a ninth: an import and a set switch.
local function does_not_fit()
  local registry = require("spotlight.core.registry")
  local sets = require("spotlight.sets")
  local api = require("spotlight")
  local n = require("spotlight.core.palette").size()

  local function active()
    local out = {}
    for _, item in ipairs(registry.all()) do
      out[#out + 1] = ("%s@%d"):format(item.text, item.slot)
    end
    return table.concat(out, ",")
  end
  -- The one that has to go comes first: its place in the list gives it no slot.
  local nine = { { text = "ninth", slot = 1, kind = "word", origin = "logs/a.log" } }
  local eight = {}
  for i = 1, n do
    nine[#nine + 1] = { text = ("l%d"):format(i), slot = i, kind = "literal", locked = true }
    eight[i] = ("l%d@%d"):format(i, i)
  end
  local fits = table.concat(eight, ",")
  local given = vim.deepcopy(nine)

  registry.clear()
  registry.add({ text = "old", kind = "literal" })
  local restored, err, rejected
  local said = t.notifications(function()
    restored, err, rejected = api.import(nine)
  end)
  t.eq("import/9 of 8: what fits is counted", restored, n)
  t.eq("import/9 of 8: and active, each with its slot", active(), fits)
  t.contains("import/9 of 8: err says why", err, "every palette slot is locked: ninth")
  t.eq("import/9 of 8: one is rejected", rejected and #rejected, 1)
  local first = rejected and rejected[1] or {}
  t.ok("import/9 of 8: it is returned as given", vim.deep_equal(first.item, given[1]))
  t.eq("import/9 of 8: with the reason", first.reason, "every palette slot is locked")
  t.eq("import/9 of 8: one message", #said, 1)
  t.eq("import/9 of 8: which is err", said[1] and (said[1].msg:find(err or "?", 1, true) ~= nil), true)
  if first.item then
    first.item.text = "changed"
  end
  t.ok("import/9 of 8: the list handed in is not touched", vim.deep_equal(nine, given))

  -- The rejected ones make up the rest of the list, whatever the reason.
  local config = require("spotlight.config")
  config.setup({ match = { max = 2, max_text_len = 50 } })
  local long = ("ä"):rep(30)
  t.notifications(function()
    restored, err, rejected = api.import({
      { text = long, slot = 1 },
      { text = "a", slot = 1 },
      { text = 42 },
      { text = "b", slot = 2 },
      { text = "a", slot = 3 },
      { text = "c", slot = 3 },
    })
  end)
  t.eq("import/limits: what fits", restored, 2)
  t.eq("import/limits: the others, garbage and repeats aside", rejected and #rejected, 2)
  t.contains("import/limits: the length is named", rejected and rejected[1].reason, "match.max_text_len")
  t.contains("import/limits: the count is named", rejected and rejected[2].reason, "match.max (2)")
  t.contains("import/limits: both are in the message", err, "match.max (2) is reached: c")
  config.setup()

  -- Everything fits: nothing to detect.
  local whole = { api.import({ { text = "a", slot = 1, locked = true }, { text = "b", slot = 1 } }) }
  t.eq("import/fits: all come back", whole[1], 2)
  t.eq("import/fits: no err", whole[2], nil)
  t.eq("import/fits: no rejected", whole[3], nil)

  -- ---------- the same list as a set ----------
  local file = { version = 1, sets = { nine = nine } }
  local writes = 0
  local store = {
    root = function()
      return "/proj/fake"
    end,
    load = function(key)
      return key == "spotlight/sets" and vim.deepcopy(file) or nil
    end,
    save = function(key)
      writes = writes + (key == "spotlight/sets" and 1 or 0)
      return true
    end,
    clear = function() end,
  }
  package.loaded["spotlight.sets"] = nil
  local fresh = require("spotlight.sets")
  package.loaded["spotlight.sets"] = sets
  t.with_modules({ ["lib.nvim.store.project"] = store }, function()
    local before = active()
    restored, err, rejected = fresh.switch("nine")
    t.eq("switch/9 of 8: nothing is loaded over active ones", restored, 0)
    t.eq("switch/9 of 8: they stay", active(), before)
    t.contains("switch/9 of 8: err says why", err, "every palette slot is locked: ninth")
    t.eq("switch/9 of 8: what does not fit is returned", rejected and #rejected, 1)

    registry.clear()
    restored, err, rejected = fresh.switch("nine")
    t.eq("switch/9 of 8: onto an empty list what fits comes back", restored, n)
    t.eq("switch/9 of 8: with its slots", active(), fits)
    t.contains("switch/9 of 8: err says why again", err, "every palette slot is locked: ninth")
    t.eq("switch/9 of 8: and what was left out", rejected and rejected[1].item.text, "ninth")
    t.eq("switch/9 of 8: the saved set has all of it", fresh.count("nine"), n + 1)
    t.eq("switch/9 of 8: and was not written", writes, 0)
  end)

  -- The facade says which of the two it was.
  local switch = sets.switch
  for _, case in ipairs({
    { 0, false, "clear the active spotlights first" },
    { n, true, "the saved set still has them" },
    { 0, false, "nothing of it fits", empty = true },
  }) do
    if case.empty then
      registry.clear()
    end
    sets.switch = function()
      return case[1], "why", { { item = nine[1], reason = "why" } }
    end
    local result
    said = t.notifications(function()
      result = api.sets_switch("nine")
    end)
    t.eq(("sets_switch/%d loaded: the result"):format(case[1]), result, case[2])
    t.contains(("sets_switch/%d loaded: the message"):format(case[1]), said[1] and said[1].msg, case[3])
  end
  sets.switch = switch
  registry.clear()
end

function M.run()
  local config = require("spotlight.config")
  local registry = require("spotlight.core.registry")
  local palette = require("spotlight.core.palette")
  local api = require("spotlight")

  config.setup()
  -- :Spotlight is registered by setup(); this spec drives it, so it must not rely on another spec or the init.
  api.setup()
  registry.clear()
  t.fixture({ "aaa bbb ccc" })

  -- ---------- set_locked ----------
  local item = registry.add({ text = "aaa", kind = "literal" })
  t.eq("set_locked: not locked by default", item.locked, nil)
  t.ok("set_locked: succeeds for an existing id", registry.set_locked(item.id, true))
  t.eq("set_locked: item.locked is now true", registry.get(item.id).locked, true)
  t.eq("set_locked: the item's slot is unchanged by locking", registry.get(item.id).slot, item.slot)
  t.ok("set_locked: unlocking again succeeds", registry.set_locked(item.id, false))
  t.eq("set_locked: false is stored as nil, not false", registry.get(item.id).locked, nil)
  t.eq("set_locked: an unknown id is refused", registry.set_locked(99999, true), false)

  -- ---------- palette.next_slot: locked slot survives churn ----------
  registry.clear()
  local n = palette.size()
  local locked_item = registry.add({ text = "locked-one", kind = "literal" })
  registry.set_locked(locked_item.id, true)
  local locked_slot = locked_item.slot

  -- Fill and free every other slot several times over; the locked one must
  -- never be handed to a different spotlight.
  for round = 1, n * 2 do
    local it = registry.add({ text = ("churn-%d"):format(round), kind = "literal" })
    if it then
      t.ok(("next_slot: round %d never reuses the locked slot"):format(round), it.slot ~= locked_slot)
      registry.remove(it.id)
    end
  end
  t.eq("next_slot: the locked item itself still holds its slot", registry.get(locked_item.id).slot, locked_slot)

  -- ---------- regression: every slot locked must not hang ----------
  registry.clear()
  local locked_ids = {}
  for i = 1, n do
    local it = registry.add({ text = ("lockall-%d"):format(i), kind = "literal" })
    t.ok(("lockall: slot %d filled"):format(i), it ~= nil)
    registry.set_locked(it.id, true)
    locked_ids[#locked_ids + 1] = it.id
  end
  t.eq("lockall: every palette slot is now locked", #locked_ids, n)

  -- One more, on every way in: refused with a message, and nothing changes.
  local before = vim.deepcopy(registry.all())
  local pos = { buf = vim.api.nvim_get_current_buf(), row1 = 1, col1 = 1 }
  t.ok("lockall: cursor on ccc", t.cursor_on(1, "ccc"))
  for name, way in pairs({
    ["add"] = function()
      return api.add("overflow")
    end,
    ["toggle"] = api.toggle,
    ["toggle_here"] = api.toggle_here,
    ["toggle_here_at"] = function()
      return api.toggle_here_at("aaa", pos)
    end,
  }) do
    local result
    local said = t.notifications(function()
      result = way()
    end)
    t.eq(("lockall/%s: refused"):format(name), result, false)
    t.eq(("lockall/%s: with one message"):format(name), #said, 1)
    t.contains(("lockall/%s: that names the reason"):format(name), said[1] and said[1].msg, "every palette slot is locked")
    t.ok(("lockall/%s: nothing changed"):format(name), vim.deep_equal(registry.all(), before))
  end
  t.eq("lockall: an explicit slot is refused as well", registry.add({ text = "x", kind = "literal" }, { slot = 2 }), nil)
  t.eq(
    "lockall: removing an active one still works by toggle",
    registry.toggle({ text = "lockall-3", kind = "literal" }),
    "removed"
  )
  t.eq("lockall: which frees its slot", registry.add({ text = "overflow", kind = "literal" }).slot, 3)

  -- ---------- a locked slot asked for by name, by a stored item, by a refresh ----------
  registry.clear()
  local holder = registry.add({ text = "holder", kind = "literal" })
  registry.set_locked(holder.id, true)
  t.neq("add: an explicit slot that is locked is not handed out", registry.add({ text = "x" }, { slot = 1 }).slot, 1)

  local function slot_of(text)
    local found = registry.find_by_text(text)
    return found and found.slot
  end
  registry.clear()
  local list = {
    { text = "sharer", slot = 1, kind = "literal" },
    { text = "holder", slot = 1, kind = "literal", locked = true },
    { text = "other", slot = 2, kind = "literal" },
    -- From a larger palette: folds onto slot 1 and 2.
    { text = "folded", slot = n + 1, kind = "literal", locked = true },
    { text = "folded-2", slot = n + 2, kind = "literal" },
  }
  t.eq("restore: all come back", registry.restore(list), 5)
  t.eq("restore: the locked one has its slot", slot_of("holder"), 1)
  t.neq("restore: one with the same slot gets another", slot_of("sharer"), 1)
  t.neq("restore: one folded onto it as well", slot_of("folded"), 1)
  t.neq("restore: and not the one just locked", slot_of("sharer"), slot_of("folded"))

  -- The load at startup: the current ones stay, the stored ones join.
  registry.clear()
  registry.set_locked(registry.add({ text = "early", kind = "literal" }).id, true)
  registry.restore({ { text = "stored", slot = 1, kind = "literal" } }, { keep = true })
  t.eq("restore/keep: the current locked one has its slot", slot_of("early"), 1)
  t.neq("restore/keep: the stored one gets another", slot_of("stored"), 1)

  registry.clear()
  registry.add({ text = "early", kind = "literal" })
  registry.set_locked(registry.add({ text = "early-locked", kind = "literal" }).id, true)
  registry.restore({ { text = "stored", slot = 1, kind = "literal" } }, { keep = true })
  t.eq("restore/keep: a current one that gives way does not take a locked slot", slot_of("early"), 3)
  t.eq("restore/keep: which its owner still has", slot_of("early-locked"), 2)

  local all_locked = {}
  for i = 1, n do
    all_locked[i] = { text = ("s%d"):format(i), slot = i, kind = "literal", locked = true }
  end
  registry.clear()
  registry.add({ text = "early", kind = "literal" })
  local _, without = registry.restore(all_locked, { keep = true })
  t.eq("restore/keep: without an unlocked slot the current one is reported", table.concat(without, ","), "early")
  t.eq("restore/keep: and stays as it is", slot_of("early"), 1)

  -- A smaller palette after setup() ran again.
  registry.clear()
  registry.restore({
    { text = "holder", slot = 1, kind = "literal", locked = true },
    { text = "free", slot = 2, kind = "literal" },
    { text = "moved", slot = 4, kind = "literal" },
  })
  local three = { { fg = "#000000", bg = "#ff0000" }, { fg = "#000000", bg = "#00ff00" }, { fg = "#000000", bg = "#0000ff" } }
  config.setup({ palette = { colors = three, colors_light = three } })
  t.eq("refresh: the palette is smaller", palette.size(), 3)
  registry.rebuild()
  t.eq("refresh: the locked one has its slot", slot_of("holder"), 1)
  t.eq("refresh: one whose slot is gone takes a free one", slot_of("moved"), 3)
  config.setup()

  -- ---------- the load at startup, from the file ----------
  local persist = require("spotlight.persist")
  local stored = vim.deepcopy(all_locked)
  stored[#stored + 1] = { text = "overflow", slot = 1, kind = "literal" }
  local file = { version = 1, spotlights = stored, persist_exceptions = {} }
  registry.clear()
  t.with_modules({
    ["lib.nvim.store.project"] = {
      root = function()
        return "/proj/fake"
      end,
      load = function()
        return vim.deepcopy(file)
      end,
      save = function(_, data)
        file = vim.deepcopy(data)
        return true
      end,
    },
  }, function()
    local said = t.notifications(function()
      t.eq("load: the locked ones come back", persist.load(), n)
    end)
    t.eq("load: one message for the one without a slot", #said, 1)
    t.contains("load: that names it", said[1] and said[1].msg, "overflow")
    persist.save_now()
    t.eq("load: the file keeps it", #file.spotlights, n + 1)
    persist.flush()
  end)

  does_not_fit()

  -- ---------- snapshot / restore round-trip ----------
  local kept = registry.add({ text = "persisted-lock", kind = "literal" })
  registry.set_locked(kept.id, true)
  local snap = registry.snapshot()
  local found_locked = false
  for _, s in ipairs(snap) do
    if s.text == "persisted-lock" then
      t.eq("snapshot: locked is true", s.locked, true)
      found_locked = true
    end
  end
  t.ok("snapshot: the locked item was found", found_locked)

  registry.clear()
  registry.restore(snap)
  t.eq("restore: locked survives the round trip", registry.all()[1].locked, true)

  -- A malformed stored value must not restore as truthy.
  registry.clear()
  ---@diagnostic disable-next-line: assign-type-mismatch
  registry.restore({ { text = "bad-lock", slot = 1, kind = "literal", locked = "yes" } })
  t.eq("restore: a non-boolean locked field restores as unlocked, not truthy", registry.all()[1].locked, nil)

  registry.clear()

  -- ---------- facade / :Spotlight lock ----------
  local api_item = registry.add({ text = "aaa", kind = "literal" })
  t.eq("api/lock_set: locks by exact text", api.lock_set("aaa", true), true)
  t.eq("api/lock_set: registry reflects it", registry.get(api_item.id).locked, true)
  t.eq("api/lock_set: unknown text is refused", api.lock_set("does-not-exist", true), false)

  t.eq("api/lock_toggle: toggles by exact text", api.lock_toggle("aaa"), true)
  t.eq("api/lock_toggle: now unlocked", registry.get(api_item.id).locked, nil)

  t.ok("cursor on aaa", t.cursor_on(1, "aaa"))
  t.eq("api/lock_toggle: with no text, resolves the cursor token", api.lock_toggle(nil), true)
  t.eq("api/lock_toggle: cursor-resolved toggle locked it", registry.get(api_item.id).locked, true)

  -- A refusal names the token the cursor is on, not the argument left out.
  t.ok("cursor on bbb", t.cursor_on(1, "bbb"))
  for name, toggle in pairs({ lock_toggle = api.lock_toggle, line_toggle = api.line_toggle }) do
    for _, arg in ipairs({ false, "" }) do
      local said = t.notifications(function()
        t.eq(("api/%s: an unmarked cursor token is refused"):format(name), toggle(arg or nil), false)
      end)
      t.eq(("api/%s: with one message"):format(name), #said, 1)
      t.eq(("api/%s: that names the token"):format(name), said[1] and said[1].msg, "no spotlight for: bbb")
    end
  end

  vim.cmd("Spotlight lock aaa")
  t.eq("cmd/lock: toggles via :Spotlight lock {text}", registry.get(api_item.id).locked, nil)

  registry.clear()
end

return M
