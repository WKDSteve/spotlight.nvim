-- TESTS/sets_spec.lua
-- Spotlight sets: exclusive save/switch/delete/list. Switching clears and
-- replaces the active registry (never merges), an unknown name is a no-op
-- rather than data loss, and re-saving overwrites rather than accumulating.

local t = require("harness")

local M = {}

function M.run()
  local config = require("spotlight.config")
  local registry = require("spotlight.core.registry")
  local sets = require("spotlight.sets")
  local api = require("spotlight")

  config.setup()
  -- The `:Spotlight` verb, for the command-route assertions below. Registered
  -- here when it is not already, so this spec does not depend on another one
  -- having called `setup()` first.
  if vim.fn.exists(":Spotlight") ~= 2 then
    require("spotlight.bindings.usrcmds").setup()
  end
  registry.clear()
  t.fixture({ "aaa bbb ccc" })

  -- Start from a clean slate for this session's sets too, in case an earlier
  -- spec (or a stale on-disk file from a prior run) left any behind.
  for _, name in ipairs(sets.names()) do
    sets.delete(name)
  end

  -- ---------- save ----------
  registry.add({ text = "aaa", kind = "literal" })
  registry.add({ text = "bbb", kind = "literal" })
  local ok_save, err_save = sets.save("investigation")
  t.ok("save: succeeds", ok_save)
  t.eq("save: no error", err_save, nil)
  t.eq("save: captured both active spotlights", sets.count("investigation"), 2)

  t.eq("save: rejects an empty name", (sets.save("")), false)
  t.eq("save: rejects a nil name", (sets.save(nil)), false)

  -- ---------- switch: replaces, not merges ----------
  registry.clear()
  registry.add({ text = "ccc", kind = "literal" })
  t.eq("switch: registry has one unrelated spotlight before switching", registry.count(), 1)

  local restored, err_switch = sets.switch("investigation")
  t.eq("switch: restored count matches what was saved", restored, 2)
  t.eq("switch: no error", err_switch, nil)
  t.eq("switch: registry now holds exactly the saved set", registry.count(), 2)

  local texts = {}
  for _, item in ipairs(registry.all()) do
    texts[item.text] = true
  end
  t.ok("switch: aaa is present", texts["aaa"])
  t.ok("switch: bbb is present", texts["bbb"])
  t.ok("switch: the pre-switch ccc is gone (replaced, not merged)", not texts["ccc"])

  -- ---------- switch: unknown name is a no-op, not data loss ----------
  local before_count = registry.count()
  local restored2, err_unknown = sets.switch("does-not-exist")
  t.eq("switch: unknown name restores nothing", restored2, 0)
  t.contains("switch: names the reason", err_unknown or "", "no such set")
  t.eq("switch: the active registry is untouched", registry.count(), before_count)

  -- ---------- delete ----------
  t.ok("delete: succeeds for an existing set", sets.delete("investigation"))
  t.eq(
    "delete: no longer in names()",
    (function()
      for _, n in ipairs(sets.names()) do
        if n == "investigation" then
          return true
        end
      end
      return false
    end)(),
    false
  )
  t.eq("delete: an unknown name is refused", sets.delete("investigation"), false)

  -- Switching to a deleted set behaves exactly like an unknown one.
  local restored3, err_deleted = sets.switch("investigation")
  t.eq("switch: a deleted set can no longer be switched to", restored3, 0)
  t.contains("switch: same 'no such set' reason", err_deleted or "", "no such set")

  -- ---------- re-save overwrites, does not accumulate ----------
  registry.clear()
  registry.add({ text = "one", kind = "literal" })
  sets.save("overwrite-me")
  t.eq("save: first save has one entry", sets.count("overwrite-me"), 1)

  registry.clear()
  registry.add({ text = "two", kind = "literal" })
  registry.add({ text = "three", kind = "literal" })
  sets.save("overwrite-me")
  t.eq("save: re-saving replaces rather than accumulates", sets.count("overwrite-me"), 2)

  sets.delete("overwrite-me")

  -- ---------- facade / :Spotlight sets ----------
  registry.clear()
  registry.add({ text = "facade-item", kind = "literal" })
  t.eq("api/sets_save: reports success", api.sets_save("facade-set"), true)
  t.eq("api/sets_switch: unknown name reports failure", api.sets_switch("nope-nope"), false)
  registry.clear()
  t.eq("api/sets_switch: known name reports success", api.sets_switch("facade-set"), true)
  t.eq("api/sets_switch: restored the item", registry.count(), 1)
  t.eq("api/sets_delete: succeeds", api.sets_delete("facade-set"), true)
  t.eq("api/sets_delete: unknown name reports failure", api.sets_delete("facade-set"), false)

  vim.cmd("Spotlight sets save cmdset")
  t.ok("cmd/sets save: created a set", sets.count("cmdset") ~= nil)
  vim.cmd("Spotlight sets list")
  sets.delete("cmdset")

  -- ---------- a file with `persist off`: its tokens are not written into a set ----------
  local persist = require("spotlight.persist")
  registry.clear()
  registry.add({ text = "kept-token", kind = "literal" }, { origin = "logs/a.log" })
  registry.add({ text = "secret-token", kind = "literal" }, { origin = "logs/secret.log" })
  local said_plain = t.notifications(function()
    api.sets_save("off-set")
  end)
  t.eq("persist off: without it both are saved", sets.count("off-set"), 2)
  t.ok("persist off: and nothing is said to be left out", not said_plain[1].msg:find("left out", 1, true))

  persist.set_exception("logs/secret.log", false)
  local said_off = t.notifications(function()
    api.sets_save("off-set")
  end)
  t.eq("persist off: the token of that file is not in the set", sets.count("off-set"), 1)
  t.contains("persist off: the message says so", said_off[1] and said_off[1].msg, "1 left out")
  if pcall(require, "lib.nvim.store.project") then
    local raw = vim.json.encode((require("lib.nvim.store.project").load("spotlight/sets")))
    t.ok("persist off: nor in the file on disk", not raw:find("secret-token", 1, true))
    t.contains("persist off: the other one is", raw, "kept-token")
  end
  t.eq("persist off: both stay active", registry.count(), 2)

  -- `persist.default = false` is about the automatic snapshot; saving a set is an explicit request.
  persist.set_exception("logs/secret.log", nil)
  config.setup({ persist = { default = false } })
  api.sets_save("off-set")
  t.eq("persist.default=false: everything is saved", sets.count("off-set"), 2)
  config.setup()
  sets.delete("off-set")

  -- ---------- PERF-42: a write must not clobber a concurrent instance's set ----------
  --
  -- `sets.lua` caches the on-disk sets table for the session and never
  -- invalidates it on its own; `save`/`delete` then write that cache back as
  -- the WHOLE file. Populate the cache first (`sets.names()`), then write a
  -- set straight to the store -- bypassing this module entirely, the way a
  -- second running Neovim instance would -- before this session's own save.
  -- Without an invalidate-before-write, that whole-file write silently drops
  -- the other instance's set.
  local ok_store, project_store = pcall(require, "lib.nvim.store.project")
  if ok_store then
    sets.names() -- force the cache to populate from what is on disk now
    local raw = project_store.load("spotlight/sets")
    local on_disk = (type(raw) == "table" and type(raw.sets) == "table") and raw.sets or {}
    on_disk["external-instance"] =
      { { id = 1, text = "ext", kind = "literal", pattern = "\\C\\V\\<ext\\>", scope = "global", slot = 1, hl = "Spotlight1" } }
    project_store.save("spotlight/sets", { version = 1, sets = on_disk })

    registry.clear()
    registry.add({ text = "mine", kind = "literal" })
    sets.save("mine-instance")

    local names_after = {}
    for _, n in ipairs(sets.names()) do
      names_after[n] = true
    end
    t.ok("perf-42: this session's own save still succeeds", names_after["mine-instance"])
    t.ok("perf-42: a concurrent instance's set survives this session's write", names_after["external-instance"])

    sets.delete("mine-instance")
    sets.delete("external-instance")
  end

  -- ---------- ERR-11: a corrupt/unreadable sets file must not look like "no
  -- sets saved yet" ----------
  --
  -- `loaded()` feeds straight into `save()`/`delete()`'s load-modify-save
  -- cycle: a save right after a silently-empty corrupt load would replace a
  -- file that held other sets with one holding only the set just saved.
  -- `lib.nvim.cache.disk` already backs the original bytes up (to
  -- `<file>.corrupt`) before reporting the decode failure, so nothing is
  -- destroyed on disk by that -- but the user still needs a warning before
  -- it happens. `spotlight.sets` caches its on-disk table for the whole
  -- session, so the module is reloaded fresh here to reach `loaded()`'s
  -- very first call under a store double, then restored to the original
  -- instance afterwards.
  local STORE_MOD = "lib.nvim.store.project"
  do
    local saved_sets_module = package.loaded["spotlight.sets"]
    package.loaded["spotlight.sets"] = nil
    t.with_modules({
      [STORE_MOD] = {
        save = function() end,
        load = function()
          return nil, "invalid json: original kept at /fake/sets.json.corrupt"
        end,
      },
    }, function()
      local fresh_sets = require("spotlight.sets")
      local notifications = t.notifications(function()
        t.eq("sets/names: a corrupt sets file yields no names, same as none saved", #fresh_sets.names(), 0)
      end)
      t.eq("sets/names: but warns the user about the corrupt file (ERR-11)", #notifications, 1)
      t.eq("sets/names: at WARN level", notifications[1].level, vim.log.levels.WARN)
      t.contains("sets/names: naming the underlying decode failure", notifications[1].msg, "invalid json")
    end)
    package.loaded["spotlight.sets"] = saved_sets_module
  end
  -- ---------- a write the store refuses is no success ----------
  --
  -- The real store answers `false, err` (a full disk, no permission), it does not
  -- raise. "saved set" would then be about a set that is gone with the session.
  for how, refuse in pairs({
    refused = function()
      return false, "write failed: disk full"
    end,
    raised = function()
      error("write failed: disk full")
    end,
  }) do
    local writable = { save = refuse }
    writable.load = function()
      return { version = 1, sets = { kept = { { text = "one", slot = 1, kind = "literal" } } } }
    end
    t.with_modules({ [STORE_MOD] = writable }, function()
      -- The facade holds the module itself, so its cache is refreshed through it.
      local said = t.notifications(function()
        t.eq(("sets/save, %s: reported as a failure"):format(how), api.sets_save("fresh"), false)
      end)
      t.eq(("sets/save, %s: one message"):format(how), #said, 1)
      t.contains(("sets/save, %s: with the reason"):format(how), said[1] and said[1].msg, "disk full")
      t.eq(("sets/save, %s: as a warning"):format(how), said[1] and said[1].level, vim.log.levels.WARN)
      t.eq(("sets/save, %s: the set is not listed"):format(how), table.concat(sets.names(), ","), "kept")

      said = t.notifications(function()
        t.eq(("sets/delete, %s: reported as a failure"):format(how), api.sets_delete("kept"), false)
      end)
      t.eq(("sets/delete, %s: one message"):format(how), #said, 1)
      t.contains(("sets/delete, %s: with the reason"):format(how), said[1] and said[1].msg, "disk full")
      t.eq(("sets/delete, %s: the set is still listed"):format(how), table.concat(sets.names(), ","), "kept")

      said = t.notifications(function()
        api.sets_delete("nobody")
      end)
      t.eq(("sets/delete, %s: an unknown name is still named"):format(how), said[1] and said[1].msg, "no such set: nobody")
    end)
  end
  -- Back to the real store: drop what was read from the double.
  sets.delete("no-such-set")

  -- The quiet case stays quiet: no sets file at all is not an error.
  do
    local saved_sets_module = package.loaded["spotlight.sets"]
    package.loaded["spotlight.sets"] = nil
    t.with_modules({ [STORE_MOD] = { save = function() end, load = function() end } }, function()
      local fresh_sets = require("spotlight.sets")
      local notifications = t.notifications(function()
        t.eq("sets/names: no sets file at all is 0 names", #fresh_sets.names(), 0)
      end)
      t.eq("sets/names: and stays silent -- 'nothing yet' is not 'broken'", #notifications, 0)
    end)
    package.loaded["spotlight.sets"] = saved_sets_module
  end

  -- ---------- after a partial switch, saving under that name is not silent ----------
  registry.clear()
  for _, text in ipairs({ "p1", "p2", "p3" }) do
    registry.add({ text = text, kind = "literal" })
  end
  api.sets_save("big")
  api.sets_delete("copy")

  local function partial_switch()
    registry.clear()
    config.setup({ match = { max = 1 } })
    api.sets_switch("big")
  end
  t.notifications(partial_switch)
  t.eq("partial: one of three is loaded", registry.count(), 1)

  local ok_part, missing
  local said = t.notifications(function()
    ok_part, missing = api.sets_save("big")
  end)
  t.eq("partial/api: refused", ok_part, false)
  t.eq("partial/api: says how many are missing", missing, 2)
  t.contains("partial/api: and how to overwrite", said[1] and said[1].msg, "force = true")
  t.eq("partial/api: the set is untouched", sets.count("big"), 3)

  -- Without a UI the command asks nobody and saves nothing.
  t.notifications(function()
    vim.cmd("Spotlight sets save big")
  end)
  t.eq("partial/headless command: the set is untouched", sets.count("big"), 3)

  -- With a UI it asks; the dialog is a double.
  local asked, answer = {}, false
  local real_uis = vim.api.nvim_list_uis
  local function with_ui(fn)
    vim.api.nvim_list_uis = function()
      return { {} }
    end
    local ok, err = pcall(t.with_modules, {
      ["lib.nvim.ui.dialog"] = {
        yesno = function(question, _, cb)
          asked[#asked + 1] = question
          cb(answer)
        end,
      },
    }, fn)
    vim.api.nvim_list_uis = real_uis
    assert(ok, err)
  end

  with_ui(function()
    t.notifications(function()
      vim.cmd("Spotlight sets save big")
    end)
  end)
  t.eq("partial/command: asks once", #asked, 1)
  t.contains("partial/command: names the number", asked[1], "2 of set 'big'")
  t.eq("partial/command: No keeps the set", sets.count("big"), 3)

  -- A save under another name neither asks nor ends the warning for this one.
  with_ui(function()
    t.notifications(function()
      vim.cmd("Spotlight sets save copy")
    end)
  end)
  t.eq("partial: another name is saved without asking", #asked, 1)
  t.eq("partial: with the active ones", sets.count("copy"), 1)
  t.eq("partial: the warning for the original name stays", sets.missing("big"), 2)

  -- A missing one that is active again is not dropped.
  config.setup()
  registry.add({ text = "p2", kind = "literal" })
  t.eq("partial: an entry added back does not count", sets.missing("big"), 1)

  answer = true
  with_ui(function()
    t.notifications(function()
      vim.cmd("Spotlight sets save big")
    end)
  end)
  t.eq("partial/command: Yes overwrites", sets.count("big"), 2)
  t.eq("partial: and it is over", sets.missing("big"), 0)

  -- `!` does not ask.
  registry.add({ text = "p3", kind = "literal" })
  api.sets_save("big")
  t.notifications(partial_switch)
  asked = {}
  with_ui(function()
    t.notifications(function()
      vim.cmd("Spotlight! sets save big")
    end)
  end)
  t.eq("partial/bang: asks nothing", #asked, 0)
  t.eq("partial/bang: overwrites", sets.count("big"), 1)

  -- What ends it: a clear (of an empty list too), a full switch, an import.
  config.setup()
  local function again()
    config.setup()
    registry.clear()
    registry.add({ text = "p1", kind = "literal" })
    registry.add({ text = "p2", kind = "literal" })
    api.sets_save("big")
    t.notifications(partial_switch)
    config.setup()
    t.eq("partial: set up again", sets.missing("big"), 1)
  end
  again()
  t.notifications(api.clear)
  t.eq("partial: a clear ends it", sets.missing("big"), 0)
  again()
  t.notifications(function()
    api.sets_switch("copy")
  end)
  t.eq("partial: another switch ends it", sets.missing("big"), 0)
  again()
  api.import({})
  t.eq("partial: an import ends it", sets.missing("big"), 0)

  -- The question does not block: a yes does not cover what changed meanwhile.
  local during
  vim.api.nvim_list_uis = function()
    return { {} }
  end
  local ok_race, err_race = pcall(t.with_modules, {
    ["lib.nvim.ui.dialog"] = {
      yesno = function(_, _, cb)
        during()
        cb(true)
      end,
    },
  }, function()
    for what, change in pairs({
      ["a clear"] = registry.clear,
      ["an import"] = function()
        api.import({ { text = "other", kind = "literal", slot = 1 } })
      end,
      ["a removal"] = function()
        registry.toggle({ text = "p1", kind = "literal" })
      end,
    }) do
      again()
      during = change
      local notes = t.notifications(function()
        vim.cmd("Spotlight sets save big")
      end)
      t.eq("partial/race: " .. what .. " during the question keeps the set", sets.count("big"), 2)
      t.contains("partial/race: " .. what .. " is reported", notes[#notes] and notes[#notes].msg, "not saved")
    end
  end)
  vim.api.nvim_list_uis = real_uis
  assert(ok_race, err_race)

  -- The sets belong to a project: one of the same name elsewhere is another set.
  again()
  local home = vim.fn.getcwd()
  local elsewhere = vim.fn.tempname()
  vim.fn.mkdir(elsewhere, "p")
  local ok_dir, err_dir = pcall(function()
    vim.cmd.cd(vim.fn.fnameescape(elsewhere))
    t.eq("partial/project: no set of that name here", sets.missing("big"), 0)
    t.eq("partial/project: saved without a question", (api.sets_save("big")), true)
    api.sets_delete("big")
  end)
  vim.cmd.cd(vim.fn.fnameescape(home))
  assert(ok_dir, err_dir)
  t.eq("partial/project: the first project still warns", sets.missing("big"), 1)

  -- What another instance added to the set is seen by a switch.
  api.clear()
  local store = require("lib.nvim.store.project")
  t.eq("other instance: the set is cached", sets.count("big"), 2)
  local on_disk = store.load("spotlight/sets")
  table.insert(on_disk.sets.big, { text = "p9", kind = "literal", slot = 3 })
  store.save("spotlight/sets", on_disk)
  api.sets_switch("big")
  t.eq("other instance: its entry is loaded", registry.count(), 3)
  again()

  -- Onto an empty list where nothing fits, the whole set is at stake.
  registry.clear()
  config.setup({ match = { max_text_len = 1 } })
  t.notifications(function()
    api.sets_switch("big")
  end)
  t.eq("partial: nothing loaded", registry.count(), 0)
  t.eq("partial: all of it is missing", sets.missing("big"), 2)
  config.setup()
  registry.clear()
  t.eq("partial: a clear of an empty list ends it", sets.missing("big"), 0)

  api.sets_delete("big")
  api.sets_delete("copy")
  registry.clear()
end

return M
