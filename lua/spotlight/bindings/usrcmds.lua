---@module 'spotlight.bindings.usrcmds'
---@brief The `:Spotlight <subcommand>` verb, built via lib.nvim's composer.
---@description
--- One verb for the whole plugin (`:Spotlight toggle`, `:Spotlight persist off`,
--- …) rather than a family of `:SpotlightToggle` / `:SpotlightClear` commands:
--- the composer derives `<Tab>` completion, argument typing and validation, and
--- the Markdown docs from the same route tree, so the command surface cannot
--- drift out of sync with its own documentation.
---
--- `toggle` is range-aware so `:'<,'>Spotlight toggle` works from a visual
--- selection. It reads the selection from the `'<`/`'>` marks rather than from
--- the live cursor: by the time a `:` command runs, Visual mode has already
--- ended — which is precisely when those marks become valid, and precisely when
--- `spotlight.cursor.selection`'s live-position approach stops working.
---
--- `here` is `toggle`'s "this occurrence only" counterpart (see
--- `spotlight.M.toggle_here`), range-aware on the same terms.

local composer = require("lib.nvim.bindings.usercmd.composer")
local cursor = require("spotlight.cursor")

local M = {}

-- Help-float lines (`composer.help`) for the optional TEXT argument that several routes share.
local TEXT_OF_ONE = "Text of one spotlight (default: all spotlights)"
local TEXT_OF_CURSOR = "Text of a spotlight (default: the cursor token's)"

---@internal
--- The literal text of a single-line range, from composer's `ctx.range`.
---
--- The columns come from `ctx.range.col1`/`col2`, which composer reads off the
--- `'<`/`'>` marks — the same source this used to query via `vim.fn.col()`
--- directly, now shared rather than re-derived. The route's `visual` allowlist
--- takes care of rejecting blockwise/linewise selections, so only the
--- single-line constraint is left to check here.
--- The third return value is the selection's own start column (1-based),
--- needed by the `here` route to pin a buffer-scoped spotlight — `toggle`'s
--- text-only routes ignore it, same as any Lua caller ignoring a trailing
--- return.
---@param r Lib.UserCmd.Composer.RangeInfo
---@return string|nil text, string|nil err, integer|nil start_col1
local function range_text(r)
  if not r.range or r.range == 0 then
    return nil, nil
  end
  if r.line1 ~= r.line2 then
    return nil, "spotlight a selection within a single line"
  end
  -- The columns are those of the '< '> marks whatever lines the command was given: a typed
  -- `:5Spotlight toggle` would cut line 5 at the columns of an older selection elsewhere.
  if vim.fn.line("'<") ~= r.line1 or vim.fn.line("'>") ~= r.line2 then
    return nil, "no character-wise selection to read"
  end
  local line = vim.api.nvim_buf_get_lines(0, r.line1 - 1, r.line1, false)[1]
  if not line then
    return nil, "empty line"
  end
  local c1, c2 = r.col1, r.col2
  if type(c1) ~= "number" or type(c2) ~= "number" or c1 <= 0 then
    return nil, "no character-wise selection to read"
  end
  local text, scol = cursor.span(line, c1, c2)
  if text == "" then
    return nil, "empty selection"
  end
  return text, nil, scol
end

---@internal
--- A free-text argument as typed. Neovim splits the command line at blanks and composer binds one word to an
--- argument, the others land in `ctx.rest`: `add connection refused` would add "connection", and
--- `sets delete my set` would delete the set "my". So the rest of the raw line is read back, with runs of
--- blanks kept and the two escapes `<f-args>` knows (`\\ ` and `\\\\`) resolved.
---@param ctx Lib.UserCmd.Composer.Ctx
---@param value string|nil # What composer bound to the argument.
---@param before integer|nil # Words between the subcommand and the argument.
---@return string|nil
local function free_text(ctx, value, before)
  if not value or #ctx.rest == 0 then
    return value
  end
  local line = ctx.raw.args:gsub("^%s+", "")
  for _ = 1, #ctx.path + (before or 0) do
    line = line:gsub("^%S+%s*", "", 1)
  end
  return (line:gsub("%s+$", ""):gsub("\\([\\%s])", "%1"))
end

---@internal
--- `:Spotlight sets save`: ask (default No) before a save that would drop what a
--- switch could not load; `!` saves without asking. Without a UI there is nobody
--- to ask, so the API refuses and says why.
---
--- The question does not block: a yes is for what was active when it was asked. If
--- the spotlights, the set or the project changed meanwhile, nothing is saved.
---@param name string
---@param bang boolean
---@return nil
local function save_set(name, bang)
  local api = require("spotlight")
  if bang then
    api.sets_save(name, { force = true })
    return
  end
  local sets = require("spotlight.sets")
  local missing = sets.missing(name)
  local dialog = require("spotlight.util.lib").try_require("lib.nvim.ui.dialog")
  if missing == 0 or #vim.api.nvim_list_uis() == 0 or not (dialog and dialog.yesno) then
    api.sets_save(name)
    return
  end
  local question = ("%d of set '%s' did not fit at the switch and would be dropped. Overwrite it?"):format(missing, name)
  local asked_about = sets.export()
  dialog.yesno(question, "overwrite", function(yes)
    if not yes then
      return
    end
    if sets.missing(name) ~= missing or not vim.deep_equal(sets.export(), asked_about) then
      local msg = "set '%s' not saved: something changed while the question was open, save again"
      require("spotlight.util.lib").notify(msg:format(name), vim.log.levels.WARN)
      return
    end
    api.sets_save(name, { force = true })
  end, { kind = "warn" })
end

--- Create the `:Spotlight` verb.
---@return nil
function M.setup()
  local api = require("spotlight")
  local lib = require("spotlight.util.lib")

  -- A custom arg type so `:Spotlight sets switch <Tab>` / `delete <Tab>`
  -- complete from whatever sets currently exist, read fresh on every press —
  -- `sets.names()` is cheap (session-cached) and this is the composer's own
  -- documented pattern for a dynamic completion source.
  composer.register_type("SPOTLIGHT_SET_NAME", {
    desc = "Name of a saved spotlight set",
    validate = function(raw)
      return true, raw, nil
    end,
    complete = function(arg_lead)
      return vim.tbl_filter(function(name)
        return name:sub(1, #arg_lead) == arg_lead
      end, require("spotlight.sets").names())
    end,
  })

  composer.verb("Spotlight", {
    desc = "Spotlight: persistent multi-token highlighting",
    -- Bare `:Spotlight` is the action reached most often, so it is the default
    -- rather than an error or a help dump. Routed through `dot_run` for the
    -- same reason as the `toggle` route's cursor-fallback branch below: `.`
    -- afterwards should re-toggle whatever the cursor is on then.
    default = function()
      lib.dot_run(api.toggle)
    end,
    routes = {
      {
        path = { "toggle" },
        range = true,
        -- A spotlight is a piece of text within one line, so only a charwise
        -- selection carries usable geometry: linewise has no columns to read
        -- and blockwise spans several lines by definition.
        visual = { "charwise" },
        args = {
          { name = "text", type = "STRING", optional = true, desc = "Text to toggle (default: selection or cursor token)" },
        },
        desc = "Toggle a spotlight (cursor token, range selection, or explicit TEXT)",
        run = function(ctx)
          local typed = free_text(ctx, ctx.args.text)
          if type(typed) == "string" and typed ~= "" then
            local existing = require("spotlight.core.registry").find_by_text(typed)
            if existing then
              api.remove(typed)
            else
              api.add(typed)
            end
            return
          end
          local text, err = range_text(ctx.range)
          if err then
            lib.notify(err, vim.log.levels.WARN)
            return
          end
          if text then
            local existing = require("spotlight.core.registry").find_by_text(text)
            if existing then
              api.remove(text)
            else
              api.add(text)
            end
            return
          end
          -- No explicit text and no range: this resolves the cursor token,
          -- same as the bare `:Spotlight` default — dot-repeatable for the
          -- same reason.
          lib.dot_run(api.toggle)
        end,
      },

      {
        path = { "here" },
        range = true,
        visual = { "charwise" },
        desc = "Toggle a spotlight for only this occurrence (cursor token or range selection)",
        run = function(ctx)
          local text, err, scol = range_text(ctx.range)
          if err then
            lib.notify(err, vim.log.levels.WARN)
            return
          end
          if text and scol then
            api.toggle_here_at(text, { buf = vim.api.nvim_get_current_buf(), row1 = ctx.range.line1, col1 = scol })
            return
          end
          api.toggle_here()
        end,
      },

      {
        path = { "add" },
        args = { { name = "text", type = "STRING", desc = "Literal text to highlight" } },
        desc = "Add a spotlight for the literal TEXT",
        run = function(ctx)
          api.add(free_text(ctx, ctx.args.text))
        end,
      },

      {
        path = { "remove" },
        args = { { name = "text", type = "STRING", desc = "Text of the spotlight to remove (exact match)" } },
        desc = "Remove the spotlight matching TEXT exactly",
        run = function(ctx)
          api.remove(free_text(ctx, ctx.args.text))
        end,
      },

      {
        path = { "clear" },
        desc = "Remove every spotlight",
        run = function()
          api.clear()
        end,
      },

      {
        path = { "list" },
        args = {
          {
            name = "action",
            type = "STRING",
            enum = { "jump", "remove", "lock", "line" },
            optional = true,
            desc = "What choosing an entry does (default: jump)",
            enum_desc = {
              jump = "Jump to its first occurrence",
              remove = "Remove the spotlight",
              lock = "Toggle whether it keeps its palette slot",
              line = "Toggle whole-line rendering",
            },
          },
          { name = "filter", type = "STRING", optional = true, desc = "Narrow by slot, highlight group, origin path or text" },
        },
        desc = "Open the spotlight list (swatch + pattern + match count)  [filter]",
        run = function(ctx)
          -- The filter matches slot / highlight group / origin / text, so one
          -- token answers both "which colour" and "from which file".
          local filter = free_text(ctx, ctx.args.filter, 1)
          if ctx.args.action == "remove" then
            api.list_remove(filter)
          elseif ctx.args.action == "lock" then
            api.list_lock(filter)
          elseif ctx.args.action == "line" then
            api.list_line(filter)
          else
            api.list(filter)
          end
        end,
      },

      {
        path = { "next" },
        bang = true,
        desc = "Jump to the next spotlight occurrence  (! ignores nav.scope)",
        run = function(ctx)
          api.next(ctx.bang)
        end,
      },

      {
        path = { "prev" },
        bang = true,
        desc = "Jump to the previous spotlight occurrence  (! ignores nav.scope)",
        run = function(ctx)
          api.prev(ctx.bang)
        end,
      },

      {
        path = { "qf" },
        args = { { name = "text", type = "STRING", optional = true, desc = TEXT_OF_ONE } },
        desc = "Matching lines to the quickfix list (all spotlights, or just TEXT's)",
        run = function(ctx)
          api.quickfix(free_text(ctx, ctx.args.text))
        end,
      },

      {
        path = { "qf", "all" },
        args = { { name = "text", type = "STRING", optional = true, desc = TEXT_OF_ONE } },
        desc = "Matching lines across every loaded buffer to the quickfix list",
        run = function(ctx)
          api.quickfix_all(free_text(ctx, ctx.args.text))
        end,
      },

      {
        path = { "persist" },
        args = {
          {
            name = "state",
            type = "STRING",
            enum = { "on", "off", "default", "status" },
            optional = true,
            desc = "Persistence of this file (default: status)",
            enum_desc = {
              default = "Drop the override, follow persist.default",
              status = "Show whether this file persists",
            },
          },
        },
        desc = "Per-file persistence: on / off / default (clear override) / status",
        run = function(ctx)
          local state = ctx.args.state or "status"
          if state == "on" then
            api.persist_set(true)
          elseif state == "off" then
            api.persist_set(false)
          elseif state == "default" then
            api.persist_set(nil)
          else
            api.persist_status()
          end
        end,
      },

      {
        path = { "winopt" },
        args = {
          {
            name = "state",
            type = "STRING",
            enum = { "on", "off", "toggle", "status" },
            optional = true,
            desc = "Spotlights in this window (default: toggle)",
            enum_desc = {
              on = "Show spotlights in this window",
              off = "Hide spotlights in this window",
              status = "Show whether they are shown here",
            },
          },
        },
        desc = "Per-window opt-out: on / off / toggle (default) / status",
        run = function(ctx)
          local state = ctx.args.state or "toggle"
          if state == "on" then
            api.winopt_set(false)
          elseif state == "off" then
            api.winopt_set(true)
          elseif state == "status" then
            api.winopt_status()
          else
            api.winopt_toggle()
          end
        end,
      },

      {
        path = { "yank" },
        args = { { name = "text", type = "STRING", optional = true, desc = TEXT_OF_ONE } },
        desc = "Yank matching lines to the unnamed register (all spotlights, or just TEXT's)",
        run = function(ctx)
          api.yank(free_text(ctx, ctx.args.text))
        end,
      },

      {
        path = { "lock" },
        args = { { name = "text", type = "STRING", optional = true, desc = TEXT_OF_CURSOR } },
        desc = "Toggle whether a spotlight keeps its palette slot permanently (TEXT, or the cursor token)",
        run = function(ctx)
          api.lock_toggle(free_text(ctx, ctx.args.text))
        end,
      },

      {
        path = { "line" },
        args = { { name = "text", type = "STRING", optional = true, desc = TEXT_OF_CURSOR } },
        desc = "Toggle whole-line rendering for a spotlight (TEXT, or the cursor token)",
        run = function(ctx)
          api.line_toggle(free_text(ctx, ctx.args.text))
        end,
      },

      {
        path = { "map" },
        args = { { name = "text", type = "STRING", optional = true, desc = TEXT_OF_ONE } },
        desc = "Mark every matching line in the sign column (all spotlights, or just TEXT's)",
        run = function(ctx)
          api.map(free_text(ctx, ctx.args.text))
        end,
      },

      {
        path = { "map", "clear" },
        desc = "Clear the sign-column occurrence map in the current buffer",
        run = function()
          api.map_clear()
        end,
      },

      {
        path = { "sets", "save" },
        args = { { name = "name", type = "STRING", desc = "Name for the set (an existing one is overwritten)" } },
        bang = true,
        desc = "Save the active spotlights as a named set (overwrites; asks after a partial switch, ! does not)",
        run = function(ctx)
          save_set(free_text(ctx, ctx.args.name), ctx.bang)
        end,
      },

      {
        path = { "sets", "switch" },
        args = { { name = "name", type = "SPOTLIGHT_SET_NAME" } },
        desc = "Clear the active spotlights and restore a saved set",
        run = function(ctx)
          api.sets_switch(free_text(ctx, ctx.args.name))
        end,
      },

      {
        path = { "sets", "delete" },
        args = { { name = "name", type = "SPOTLIGHT_SET_NAME" } },
        desc = "Delete a saved set (does not touch the active spotlights)",
        run = function(ctx)
          api.sets_delete(free_text(ctx, ctx.args.name))
        end,
      },

      {
        path = { "sets", "list" },
        desc = "List every saved set and how many spotlights it holds",
        run = function()
          api.sets_list()
        end,
      },

      {
        path = { "refresh" },
        desc = "Re-apply every spotlight to every window (and redefine the palette)",
        run = function()
          api.refresh()
        end,
      },
    },
  })
end

return M
