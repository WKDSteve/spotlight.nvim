---@module 'spotlight.persist'
---@brief Per-project persistence, with a per-file exception list.
---@description
--- State lives in `lib.nvim.store.project` under the key `spotlight/state`, so
--- reopening the same checkout finds the same spotlights — the store is keyed by
--- git root, not by cwd, so it also survives being opened from a subdirectory.
--- Writes are debounced (`lib.nvim.debounce`) because a burst of toggles is one
--- logical change, and flushed on `VimLeavePre` so the last one is never the one
--- that gets lost. Loading happens once, on `VimEnter`.
---
--- ## What a per-file exception actually suppresses
---
--- This is the question the concept left open, and it has to be answered
--- precisely, because spotlights are session-global while an exception names a
--- *file*. Two readings were possible:
---
---   1. "Do not persist spotlights that *appear* in this file." Not
---      implementable, and not even well-defined: knowing where a pattern
---      appears would mean scanning every file in the project on every save —
---      the exact O(everything) cost this plugin is built to avoid — and the
---      answer would change every time a log rotates.
---   2. "Do not persist spotlights that were *created* while looking at this
---      file." Exact, stable, and cheap: each spotlight records its `origin`
---      (the project-relative path of the buffer it was made in) once, at
---      creation.
---
--- Reading 2 is what is implemented, and it is what the use case actually wants:
--- "I am poking at a customer log full of tokens I do not want written to my
--- cache directory" is a statement about where the tokens came from. A spotlight
--- created in `worker.log` stays persisted even if the same string also appears
--- in an excluded `secrets.log` — its origin is `worker.log`, and nothing about
--- the excluded file changes that.
---
--- The exception list itself is always persisted, even for excluded files.
--- Otherwise `:Spotlight persist off` would not survive a restart, which would
--- make the setting pointless.
---
--- ## The same file in another case (Windows)
---
--- An exception applies to its file however the path is spelled there:
--- `exceptions` holds one entry per file, in the case it was first written in, and
--- is only read and written through `find_key`. A snapshot from before that was so
--- can hold more than this allows; `upgraded` brings it into this form.
---
--- ## Several instances on one project
---
--- They share the file, and none of them sees the others' spotlights while it
--- runs. A save therefore does not write the own list over the file: it reads the
--- file again and applies only what changed *here* since the last load or save
--- (`merged_items`). Whatever another instance added or removed in between stays, in
--- whichever order they quit. For a spotlight changed in both, the last save wins.

require("spotlight.@types")

local config = require("spotlight.config")
local lib = require("spotlight.util.lib")
local path = require("spotlight.util.path")
local registry = require("spotlight.core.registry")

local M = {}

local STORE_KEY = "spotlight/state"
local VERSION = 1

--- `project-relative path -> explicit persist decision for spotlights created
--- in that file`. Absent means "no override, use `persist.default`".
---@type table<string, boolean>
local exceptions = {}

---@type { call: fun(), cancel: fun() }|nil
local saver = nil

--- This instance's own part of the file as of its last load or save, the base
--- against which `merged_items` tells its changes from those of other instances. Kept
--- per project root: after a `:cd` into another project all of it is new there.
---@type { root: string|nil, items: table<string, Spotlight.StoredItem>, exceptions: table<string, boolean> }
local synced = { root = nil, items = {}, exceptions = {} }

--- Whether something changed in this session that is not on disk yet. Only then
--- does the exit write: another instance may have saved since this one started,
--- and an unchanged one has nothing to say about that file.
local dirty = false

--- Whether `M.load` has run in this session.
local loaded = false

--- Whether `M.setup` has subscribed to the registry.
local subscribed = false

---@internal
--- The `lib.nvim.store.project` module, or nil when lib.nvim is unavailable.
---@return table|nil
local function store()
  local mod = lib.try_require("lib.nvim.store.project")
  if type(mod) == "table" and type(mod.save) == "function" and type(mod.load) == "function" then
    return mod
  end
  return nil
end

---@internal
--- The key under which `tbl` holds the file `key` names, or `key` itself when it
--- holds none. The same file can be there in another case on Windows.
---@param tbl table<string, boolean>
---@param key string
---@return string
local function find_key(tbl, key)
  if tbl[key] ~= nil then
    return key
  end
  local folded = path.fold(key)
  for other in pairs(tbl) do
    if path.fold(other) == folded then
      return other
    end
  end
  return key
end

---@internal
--- The explicit decision `tbl` holds for the file `key` names.
---@param tbl table<string, boolean>
---@param key string|nil
---@return boolean|nil # nil: no override.
local function lookup(tbl, key)
  if type(key) ~= "string" then
    return nil
  end
  return tbl[find_key(tbl, key)]
end

--- Effective persist decision for a spotlight whose origin is `key`.
--- An explicit override wins; otherwise `persist.default` applies. A spotlight
--- with no origin (created in a scratch buffer, or restored from an older
--- snapshot) follows the default — there is no file to hang an exception on.
---@param key string|nil
---@return boolean
function M.persists(key)
  local override = lookup(exceptions, key)
  if override ~= nil then
    return override
  end
  return config.get("persist.default") == true
end

--- Whether an explicit override exists for `key`.
---@param key string|nil
---@return boolean
function M.has_override(key)
  return lookup(exceptions, key) ~= nil
end

--- The current exception table (read-only by contract). Diagnostics and health.
---@return table<string, boolean>
function M.exceptions()
  return exceptions
end

---@internal
--- The well-formed entries of a stored exception table, one per file. Where two
--- cases of one path contradict each other, the decision that departs from
--- `persist.default` stays: the other one only repeats what applies anyway.
---@param stored any
---@return table<string, boolean>
local function valid_exceptions(stored)
  local keys = {}
  for key, value in pairs(type(stored) == "table" and stored or {}) do
    if type(key) == "string" and type(value) == "boolean" then
      keys[#keys + 1] = key
    end
  end
  table.sort(keys)
  local default = config.get("persist.default") == true
  local out = {}
  for _, key in ipairs(keys) do
    local known = find_key(out, key)
    if out[known] == nil or out[known] == default then
      out[known] = stored[key]
    end
  end
  return out
end

---@internal
--- The stored spotlights of a snapshot, fit for the comparison of today.
---
--- Older versions applied an exception to the exact case of its path only, so the
--- file may hold spotlights of the same file in another case, which the exception would
--- now drop. They were written with the rules of their time and are not to be
--- lost: they stay, without the origin that ties them to the exception. A snapshot
--- that says `keys_ignore_case` was written by today's rules and has none.
---@param data table # The stored snapshot; not changed.
---@return any[]
local function upgraded(data)
  local list = data.spotlights
  if data.keys_ignore_case == true or type(data.persist_exceptions) ~= "table" then
    return list
  end
  local merged = valid_exceptions(data.persist_exceptions)
  local out = {}
  for i, item in ipairs(list) do
    out[i] = item
    local origin = type(item) == "table" and item.origin
    if type(origin) == "string" and data.persist_exceptions[origin] ~= false and lookup(merged, origin) == false then
      out[i] = vim.tbl_extend("force", {}, item)
      out[i].origin = nil
    end
  end
  return out
end

---@internal
--- The active spotlights that may be persisted, in order and by text.
---@return Spotlight.StoredItem[] list, table<string, Spotlight.StoredItem> by_text, string[] dropped
local function own_items()
  local list, by_text, dropped = {}, {}, {}
  for _, item in ipairs(registry.snapshot()) do
    if M.persists(item.origin) then
      list[#list + 1] = item
      by_text[item.text] = item
    else
      dropped[#dropped + 1] = item.text
    end
  end
  return list, by_text, dropped
end

---@internal
--- The stored exceptions with this instance's changes applied.
---@param stored table<string, boolean>
---@return table<string, boolean>
local function merged_exceptions(stored)
  local out = vim.deepcopy(stored)
  for key, value in pairs(exceptions) do
    if lookup(synced.exceptions, key) ~= value then
      out[find_key(out, key)] = value
    end
  end
  for key in pairs(synced.exceptions) do
    if lookup(exceptions, key) == nil then
      out[find_key(out, key)] = nil
    end
  end
  return out
end

---@internal
--- The stored spotlights with this instance's changes applied: what it added or
--- changed since `synced` is written, what it removed goes, the rest stays as it
--- is in the file.
---@param stored any[]
---@param list Spotlight.StoredItem[]
---@param by_text table<string, Spotlight.StoredItem>
---@return Spotlight.StoredItem[]
local function merged_items(stored, list, by_text)
  -- Before the load nobody has seen the file: a text that is already in it was
  -- not changed here, only set once more.
  local in_file = {}
  for _, item in ipairs(loaded and {} or stored) do
    if type(item) == "table" and type(item.text) == "string" then
      in_file[item.text] = true
    end
  end
  local function changed(text)
    if in_file[text] and by_text[text] and synced.items[text] == nil then
      return false
    end
    return not vim.deep_equal(by_text[text], synced.items[text])
  end
  local out, seen = {}, {}
  for _, item in ipairs(stored) do
    local text = type(item) == "table" and item.text
    if type(text) == "string" and not seen[text] and M.persists(item.origin) then
      seen[text] = true
      if changed(text) then
        out[#out + 1] = by_text[text]
      else
        out[#out + 1] = item
      end
    end
  end
  for _, item in ipairs(list) do
    if not seen[item.text] and changed(item.text) then
      out[#out + 1] = item
    end
  end
  return out
end

--- Write the snapshot now, bypassing the debounce.
---@return boolean ok, string|nil err
function M.save_now()
  if config.get("persist.enable") ~= true then
    return false, "persistence disabled"
  end
  local s = store()
  if not s then
    return false, "lib.nvim.store.project unavailable"
  end

  local root = path.root()
  if synced.root ~= root then
    synced = { root = root, items = {}, exceptions = {} }
  end
  local read, stored = pcall(s.load, STORE_KEY)
  stored = read and type(stored) == "table" and stored or nil

  -- The exceptions first: they decide which spotlights may be written, and one
  -- set in another instance ("do not write tokens from this file") counts here.
  if stored then
    exceptions = merged_exceptions(valid_exceptions(stored.persist_exceptions))
  end
  local kept, by_text, dropped = own_items()
  -- Without a file (none yet, cleared, unreadable) the own list is all there is.
  if stored and type(stored.spotlights) == "table" then
    kept = merged_items(upgraded(stored), kept, by_text)
  end
  -- What the exception model actually did, which is the part users report as
  -- "my spotlights did not come back".
  lib.debug("persist: snapshot filtered", { kept = #kept, dropped = dropped, default = config.get("persist.default") })

  -- Nothing worth keeping: drop the file rather than leaving an empty snapshot
  -- behind, so a cleared session does not restore an empty list over whatever
  -- the user set up in the meantime.
  if #kept == 0 and next(exceptions) == nil then
    if type(s.clear) == "function" then
      pcall(s.clear, STORE_KEY)
    end
    dirty = false
    synced = { root = root, items = {}, exceptions = {} }
    return true, nil
  end

  ---@type Spotlight.Snapshot
  local snapshot = {
    version = VERSION,
    spotlights = kept,
    persist_exceptions = exceptions,
    keys_ignore_case = path.fold("A") == "a" or nil,
  }
  -- The store answers `false, err` for a write that failed; it does not raise.
  local ok, saved, err = pcall(s.save, STORE_KEY, snapshot)
  if not ok or saved == false then
    -- Still unsaved, so the exit tries once more.
    dirty = true
    local why = tostring(ok and err or saved)
    -- Said here: the debounced save, the flush and an import have nobody to hand it to.
    lib.notify(("could not save the spotlights: %s"):format(why), vim.log.levels.WARN)
    return false, why
  end
  dirty = false
  synced = { root = root, items = by_text, exceptions = vim.deepcopy(exceptions) }
  return true, nil
end

--- Queue a debounced save. Called on every registry change.
---@return nil
function M.save()
  dirty = true
  if config.get("persist.enable") ~= true then
    return
  end
  if not saver then
    saver = lib.debounce(function()
      M.save_now()
    end, config.get("persist.debounce_ms"))
  end
  saver.call()
end

--- Load the snapshot and restore spotlights plus the exception list. What was
--- set before the load (`add()` in the init file) stays, and the stored ones
--- join it. Such a spotlight wins over a stored one of the same text in this
--- session, but having set it again is no change to the entry in the file: that
--- may carry what another instance gave it.
---
--- A restored count of `0` covers two situations that must stay
--- distinguishable to the *user*, even though both return `0` here: a
--- project with no snapshot yet (quiet — nothing went wrong) and a snapshot
--- file that exists but could not be read or decoded (reported via
--- `lib.notify`, ERR-11 — "no spotlights came back" must not look like "there
--- were none to restore"). `lib.nvim.cache.disk` already backs up the
--- original bytes next to a corrupt file before this ever sees it, so
--- nothing is destroyed by the fact that the very next save writes a fresh
--- snapshot over it — but the user still needs to know their persisted
--- spotlights did not come back and why.
---@return integer restored
---@return string|nil err # Set only when a snapshot existed but could not be read/decoded.
function M.load()
  if config.get("persist.enable") ~= true then
    return 0
  end
  loaded = true
  synced = { root = path.root(), items = {}, exceptions = {} }
  local s = store()
  if not s then
    return 0
  end
  local ok, data, err = pcall(s.load, STORE_KEY)
  if not ok then
    lib.notify(("could not restore persisted spotlights: %s"):format(tostring(data)), vim.log.levels.WARN)
    lib.debug("persist: nothing to load", { key = STORE_KEY, root = path.root(), ok = ok })
    return 0, tostring(data)
  end
  if err then
    lib.notify(("could not restore persisted spotlights: %s"):format(err), vim.log.levels.WARN)
  end
  if type(data) ~= "table" then
    lib.debug("persist: nothing to load", { key = STORE_KEY, root = path.root(), ok = ok, err = err })
    return 0, err
  end

  if type(data.persist_exceptions) == "table" then
    exceptions = valid_exceptions(data.persist_exceptions)
    synced.exceptions = vim.deepcopy(exceptions)
  end

  if type(data.spotlights) ~= "table" then
    return 0
  end
  -- Filtered again on load, not only on save: `persist.default` may have been
  -- flipped in the user's config since the snapshot was written, and the
  -- current setting is the one that should decide.
  local allowed, in_file = {}, {}
  for _, item in ipairs(upgraded(data)) do
    if type(item) == "table" then
      if M.persists(item.origin) then
        allowed[#allowed + 1] = item
        in_file[tostring(item.text)] = true
      else
        -- Persistence was switched off for it, so that its text is not on disk:
        -- the file still has to be written without it, on exit at the latest.
        dirty = true
      end
    end
  end
  local restored, without_slot, rejected = registry.restore(allowed, { keep = true })
  if #rejected > 0 then
    -- A stored one stays in the file: this session never had it, so it does not remove it.
    lib.notify(registry.rejected_message(rejected), vim.log.levels.WARN)
  end
  -- `without_slot` also names current spotlights that found no other slot: those are not in `rejected`.
  local named = {}
  for _, entry in ipairs(rejected) do
    named[entry.item.text] = true
  end
  local current = vim.tbl_filter(function(text)
    return not named[text]
  end, without_slot)
  if #current > 0 then
    lib.notify(registry.no_slot_message(current), vim.log.levels.WARN)
  end
  for text, item in pairs(select(2, own_items())) do
    if in_file[text] then
      synced.items[text] = item
    end
  end
  lib.debug("persist: loaded", {
    root = path.root(),
    stored = #data.spotlights,
    allowed = #allowed,
    restored = restored,
    exceptions = vim.tbl_count(exceptions),
  })
  return restored
end

--- Whether the snapshot was already loaded in this session. A load replaces the
--- active spotlights, so a later `setup()` must not repeat it over the ones made
--- since.
---@return boolean
function M.is_loaded()
  return loaded
end

--- Set the persistence decision for one file.
---@param key string # Project-relative path, from `spotlight.util.path.buffer_key`.
---@param value boolean|nil # nil clears the override, falling back to `persist.default`.
---@return nil
function M.set_exception(key, value)
  exceptions[find_key(exceptions, key)] = value
  M.save()
end

--- Subscribe to registry changes, once however often `setup()` runs.
---@return nil
function M.setup()
  if subscribed then
    return
  end
  subscribed = true
  registry.on_change(function()
    M.save()
  end)
end

--- Flush a pending save. For `VimLeavePre`, where the debounce timer will never
--- get to fire. Writes nothing when nothing is pending (see `dirty`).
---@return nil
function M.flush()
  if saver then
    saver.cancel()
    saver = nil
  end
  if dirty and config.get("persist.enable") == true then
    M.save_now()
  end
end

--- Human-readable persistence status for `bufnr`'s file.
---@param bufnr integer|nil
---@return string
function M.status(bufnr)
  if config.get("persist.enable") ~= true then
    return "persistence is disabled globally (persist.enable = false)"
  end
  local key = path.buffer_key(bufnr)
  local default = config.get("persist.default") == true
  if not key then
    return ("this buffer has no file on disk — no per-file override possible; global default: %s"):format(
      default and "on" or "off"
    )
  end
  local effective = M.persists(key)
  if M.has_override(key) then
    return ("%s: %s (explicit override; global default is %s)"):format(
      key,
      effective and "persisted" or "not persisted",
      default and "on" or "off"
    )
  end
  return ("%s: %s (following the global default)"):format(key, effective and "persisted" or "not persisted")
end

return M
