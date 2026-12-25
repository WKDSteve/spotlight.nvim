---@module 'spotlight.sets'
---@brief Named, saved snapshots of the registry, switched one at a time.
---@description
--- "Spotlight sets" arrived with three open questions: a naming and switching
--- UX, a persistence shape, and whether sets are additive or exclusive. This
--- module resolves all three the same way: a set is a named
--- snapshot of the registry, taken with `M.save`; `M.switch` clears the
--- active spotlights and restores that snapshot. Exclusive, not additive —
--- switching is meant to feel like opening a saved workspace, not layering
--- one investigation's tokens on top of another's. Nothing stops adding more
--- spotlights *after* switching; only the switch itself replaces.
---
--- Persisted under a second, independent `lib.nvim.store.project` key
--- ("spotlight/sets") alongside the main "spotlight/state". Of the per-file
--- persistence it follows an explicit `persist off` (see `M.export`), and it has
--- none of that module's debounce: `sets save`/`switch`/`delete` are rare, deliberate
--- commands, not a hot toggle path, so every mutation writes synchronously.

require("spotlight.@types")

local lib = require("spotlight.util.lib")
local path = require("spotlight.util.path")
local persist = require("spotlight.persist")
local registry = require("spotlight.core.registry")

local M = {}

local STORE_KEY = "spotlight/sets"
local VERSION = 1

--- Lazily loaded, session-cached: `name -> Spotlight.StoredItem[]`. Reads
--- share this cache freely; a write forces a fresh read first (`invalidate`)
--- since it writes the whole file back.
---@type table<string, Spotlight.StoredItem[]>|nil
local cache = nil

--- The set the active spotlights are only a part of: what a switch could not
--- load of it. Session-only, and void once the list is cleared (which a later
--- switch or an import does, too), so there is nothing to unset. `root` is the
--- project it belongs to: another one can have a set of the same name.
---@type { name: string, root: string, texts: string[], clears: integer }|nil
local partial = nil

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
--- Load the on-disk sets table into `cache`, once per session. Every field is
--- re-validated, the same treatment as the main persistence snapshot: this
--- file is exactly as untrusted (hand-editable JSON in the cache directory).
---
--- An unreadable/corrupt file and "no sets saved yet" both leave `cache`
--- empty — there is no third return value here for callers to check, and
--- `M.save`/`M.delete` write the WHOLE file back from `cache` (see
--- `save_cache`). Left unreported, a save right after a corrupt load would
--- silently replace a file that actually held other saved sets with one
--- holding only the set just saved. `lib.nvim.cache.disk` already backs up
--- the original bytes before returning the decode failure, so nothing is
--- destroyed on disk, but the user still needs to know their saved sets did
--- not come back before they save or delete anything (ERR-11).
---@return table<string, Spotlight.StoredItem[]>
local function loaded()
  if cache then
    return cache
  end
  cache = {}
  local s = store()
  if not s then
    return cache
  end
  local ok, data, err = pcall(s.load, STORE_KEY)
  if not ok then
    lib.notify(("could not read saved spotlight sets: %s"):format(tostring(data)), vim.log.levels.WARN)
    return cache
  end
  if err then
    lib.notify(("could not read saved spotlight sets: %s"):format(err), vim.log.levels.WARN)
    return cache
  end
  if type(data) ~= "table" or type(data.sets) ~= "table" then
    return cache
  end
  for name, items in pairs(data.sets) do
    if type(name) == "string" and type(items) == "table" then
      cache[name] = items
    end
  end
  return cache
end

---@internal
--- Force `cache` to be re-read from disk on the next `loaded()` call.
---
--- `cache` has no TTL and nothing else invalidates it, so without this a
--- write from *this* session is based on whatever was on disk when `loaded()`
--- first ran -- possibly long before -- rather than the current file.
--- `save_cache` then writes that stale snapshot back as the WHOLE file, so
--- any set a different running instance saved or deleted in the meantime is
--- silently overwritten by it. Called right before `M.save`/`M.delete`
--- mutate and write: it narrows the race to the gap between this re-read and
--- that write, rather than leaving the cache stale for the rest of the
--- session.
---@return nil
local function invalidate()
  cache = nil
end

---@internal
--- Write `cache` to disk synchronously. After a failed write the cache is
--- dropped: it holds a change that is not in the file, and `names`/`switch` must
--- not offer a set that is gone with the session.
---@return boolean ok, string|nil err
local function save_cache()
  local s = store()
  if not s then
    return false, "lib.nvim.store.project unavailable"
  end
  -- The store answers `false, err` for a write that failed; it does not raise.
  local ok, saved, err = pcall(s.save, STORE_KEY, { version = VERSION, sets = loaded() })
  if not ok or saved == false then
    invalidate()
    return false, ("could not write the sets: %s"):format(tostring(ok and err or saved))
  end
  return true, nil
end

--- Every saved set's name, sorted — for `:Spotlight sets list` and tab
--- completion.
---@return string[]
function M.names()
  local names = {}
  for name in pairs(loaded()) do
    names[#names + 1] = name
  end
  table.sort(names)
  return names
end

--- How many spotlights `name` holds, or nil if no set by that name exists.
--- (A saved set can legitimately hold zero — `M.save` does not refuse an
--- empty registry — so this distinguishes "empty" from "absent" the same way
--- `core.count.M.count` distinguishes "zero matches" from "not counted".)
---@param name string
---@return integer|nil
function M.count(name)
  local items = loaded()[name]
  return items and #items or nil
end

---@internal
--- Whether `partial` is about the set `name` of the current project.
---@param name string
---@return boolean
local function is_partial(name)
  return partial ~= nil and partial.name == name and partial.root == path.root()
end

---@internal
--- How many entries saving `items` under `name` would drop from that set because
--- a switch could not load them. An entry that is no longer in the stored set, or
--- that is among `items` again, does not count.
---@param name string
---@param items Spotlight.StoredItem[]
---@return integer
local function dropped(name, items)
  if not partial or not is_partial(name) or partial.clears ~= registry.clear_count() then
    return 0
  end
  local stored, kept = {}, {}
  for _, s in ipairs(loaded()[name] or {}) do
    if type(s) == "table" and type(s.text) == "string" then
      stored[s.text] = true
    end
  end
  for _, item in ipairs(items) do
    kept[item.text] = true
  end
  local n = 0
  for _, text in ipairs(partial.texts) do
    if stored[text] and not kept[text] then
      n = n + 1
    end
  end
  return n
end

--- How many entries `M.save(name)` would drop because a switch to `name` could
--- not load them; 0 when it would save without asking.
---@param name string
---@return integer
function M.missing(name)
  invalidate()
  return dropped(name, M.export())
end

--- Snapshot the current registry under `name`, overwriting it if a set by
--- that name already exists. Buffer-scoped ("this occurrence only")
--- spotlights are excluded, the same as the main persistence snapshot and
--- for the same reason — a line/column pin can't meaningfully belong to a
--- saved set any more than it can survive a restart. Spotlights created in a
--- file with `persist off` are left out as well, as in `M.export`.
---
--- Refused, unless `opts.force` is set, when `name` was switched to only in part
--- and the save would drop the rest of it. Never asks: asking is the caller's job.
---@param name string|nil An invalid name is refused, not raised on.
---@param opts? { force?: boolean }
---@return boolean ok
---@return string|nil err
---@return integer|nil left_out How many were left out because of `persist off`.
---@return integer|nil missing Set only for that refusal: how many entries the save would drop.
function M.save(name, opts)
  if type(name) ~= "string" or name == "" then
    return false, "a set needs a name"
  end
  invalidate()
  local items = M.export()
  local missing = dropped(name, items)
  if missing > 0 and not (opts and opts.force) then
    local how = "overwrite with ':Spotlight! sets save %s' or { force = true }"
    local err = ("%d of set '%s' did not fit at the switch and would be dropped — " .. how):format(missing, name, name)
    return false, err, nil, missing
  end
  loaded()[name] = items
  local ok, err = save_cache()
  if ok and is_partial(name) then
    partial = nil
  end
  return ok, err, #registry.snapshot() - #items
end

--- The active spotlights as plain, serializable data: the shape the sets and the
--- persisted snapshot store (`Spotlight.StoredItem[]`), for a host that keeps
--- them somewhere of its own (casedesk.nvim writes them into the case folder).
---
--- Same exclusions as `M.save`: buffer-scoped ("this occurrence only")
--- spotlights are left out, and so are the ones created in a file with an
--- explicit `persist off` override -- that decision is "do not write tokens
--- from this file to disk", and handing them to a host that writes them to
--- disk would defeat it. The global `persist.default` is deliberately NOT
--- consulted: it governs the automatic snapshot, while an export is an
--- explicit request, so a user with `persist.default = false` still gets
--- their spotlights out.
---@return Spotlight.StoredItem[]
function M.export()
  local out = {}
  for _, item in ipairs(registry.snapshot()) do
    if not (persist.has_override(item.origin) and not persist.persists(item.origin)) then
      out[#out + 1] = item
    end
  end
  return out
end

--- Clear the active registry and restore `items` (as `M.export` produced
--- them): exclusive, never a merge. Every field is re-validated by
--- `registry.restore` -- the data may come from a hand-editable file -- so a
--- crafted list cannot inject a pattern or exceed the caps. A non-list value
--- clears and restores nothing.
---
--- What does not fit (every palette slot locked, `match.max`, `match.max_text_len`)
--- is left out and returned; the rest is loaded. No locked slot is given away for it.
--- The active spotlights are then NOT the whole list: a caller that keeps saving
--- them where `items` came from would delete the rejected ones there.
---
--- Writes the main persisted snapshot afterwards: `registry.restore`
--- deliberately does not fire the change listeners ("a load is not a user
--- edit"), so without this save the imported state would only reach it on some
--- later, unrelated registry change -- a reopen right after could resurrect the
--- pre-import state instead.
---@param items Spotlight.StoredItem[]|nil
---@return integer restored
---@return string|nil err # Set exactly when something was left out.
---@return Spotlight.Rejected[]|nil rejected # What was left out; nil without `err`, never empty.
function M.import(items)
  local list = type(items) == "table" and items or {}
  registry.clear()
  local restored, _, rejected = registry.restore(list)
  persist.save_now()
  if #rejected > 0 then
    return restored, registry.rejected_message(rejected), rejected
  end
  return restored, nil, nil
end

--- Clear the active registry and restore the named set.
---
--- Refuses — without touching the active registry — if `name` does not
--- exist: an unknown or mistyped name has to be a no-op, never data loss,
--- since this is an otherwise-destructive operation by design.
---
--- A set that does not fit as a whole does not replace active spotlights either:
--- they would be given up for a part of it. Onto an empty list it loads what fits,
--- as `M.import` does. The saved set is not changed by a switch.
---@param name string
---@return integer restored
---@return string|nil err # Unknown name, or something of the set was left out.
---@return Spotlight.Rejected[]|nil rejected # What does not fit; nil when all of it does.
function M.switch(name)
  -- Read afresh: what another instance added to the set since would neither be
  -- loaded nor reported, and the next save would drop it. The working directory
  -- may be in another project by now, too.
  invalidate()
  local items = loaded()[name]
  if not items then
    return 0, ("no such set: %s"):format(tostring(name))
  end
  if registry.count() > 0 then
    local rejected = registry.rejected(items)
    if #rejected > 0 then
      local why = registry.rejected_message(rejected)
      return 0, ("not switched, set '%s' does not fit as a whole: %s"):format(name, why), rejected
    end
  end
  -- Re-validated as untrusted input by registry.restore (inside `import`),
  -- exactly like persist.load's own snapshot — this file is the same class of
  -- hand-editable on-disk JSON.
  local restored, err, rejected = M.import(items)
  if rejected then
    local texts = {}
    for i, r in ipairs(rejected) do
      texts[i] = r.item.text
    end
    partial = { name = name, root = path.root(), texts = texts, clears = registry.clear_count() }
  end
  return restored, err, rejected
end

--- Delete the named set. Never touches the active registry.
---@param name string
---@return boolean ok, string|nil err
function M.delete(name)
  invalidate()
  local c = loaded()
  if not c[name] then
    return false, ("no such set: %s"):format(tostring(name))
  end
  c[name] = nil
  return save_cache()
end

return M
