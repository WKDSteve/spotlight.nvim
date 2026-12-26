# Installation

## Requirements

Neovim **0.11+**, [lib.nvim](https://github.com/WKDSteve/lib.nvim), and
[ui.nvim](https://github.com/WKDSteve/ui.nvim). No Treesitter, no LSP, no
external binary.

Both are **required** dependencies, not a nicety: the `:Spotlight` verb is
built on `lib.nvim.bindings.usercmd.composer`, the list itself on ui.nvim's
`ui.kit.select` — soft-guarded in code but with no usable fallback, since a
themed multi-line-item float is the whole feature — the quickfix filter on
`lib.nvim.ui.list`, and the keymap preset on `lib.nvim.bindings.keymap`. The
notify, autocmd and debounce helpers degrade to native equivalents when absent;
without the dot-repeat helper `.` does not repeat the toggle, and without
`lib.nvim.store.project` nothing is persisted. `:checkhealth spotlight` reports each module
separately, with what it is used for — see [health.md](health.md).

**Every install spec below lists both.** Leaving out `ui.nvim` still loads
spotlight, but `:Spotlight list` / `<leader>sL` — the single most-used
surface — refuses with "ui.kit.select unavailable" the moment it is opened.

Optional, each detected at runtime and degrading to nothing when absent:

| | |
| --- | --- |
| a `.git` in the project | Persistence keyed by git root (found by looking for `.git`, no `git` binary is run). Without one, state is keyed by the working directory |
| [hover.nvim](https://github.com/WKDSteve/hover.nvim) | The occurrence count over a spotlighted token |

## Which loading strategy

| Variant              | Startup impact          | When to use |
| -------------------- | ----------------------- | ----------- |
| `event = "VeryLazy"` | Minimal, after UI init  | **Recommended.** Persisted spotlights are restored and the keys are ready before you open a log. |
| `cmd = "Spotlight"`  | None until first use    | You always start from the command, and do not want the preset keys until then. |
| `lazy = false`       | Loads immediately       | Small config, want it available instantly. |

`ft` is not a useful gate here: logs arrive with every filetype and often with
none at all.

## lazy.nvim

*Recommended — no configuration needed:*

```lua
{
  "WKDSteve/spotlight.nvim",
  dependencies = { "WKDSteve/lib.nvim", "WKDSteve/ui.nvim" },
  event = "VeryLazy",
  opts = {},
}
```

*Or with `opts`, tweaking a value or two — every key is documented in
[configuration.md](configuration.md):*

```lua
{
  "WKDSteve/spotlight.nvim",
  dependencies = { "WKDSteve/lib.nvim", "WKDSteve/ui.nvim" },
  event = "VeryLazy",
  opts = {
    persist = { default = false },   -- opt-in instead of opt-out
    match = { ignore_case = true },
  },
}
```

## packer.nvim

```lua
use({
  "WKDSteve/spotlight.nvim",
  requires = { "WKDSteve/lib.nvim", "WKDSteve/ui.nvim" },
  config = function()
    require("spotlight").setup()
  end,
})
```

## mini.deps

```lua
local add = MiniDeps.add
add({ source = "WKDSteve/spotlight.nvim", depends = { "WKDSteve/lib.nvim", "WKDSteve/ui.nvim" } })
require("spotlight").setup()
```

## vim-plug

```vim
Plug 'WKDSteve/lib.nvim'
Plug 'WKDSteve/ui.nvim'
Plug 'WKDSteve/spotlight.nvim'
" after plug#end():
lua require("spotlight").setup()
```

## paq-nvim

```lua
require("paq")({
  "savq/paq-nvim",
  "WKDSteve/lib.nvim",
  "WKDSteve/ui.nvim",
  "WKDSteve/spotlight.nvim",
})
require("spotlight").setup()
```

## Built-in `vim.pack` (Neovim 0.12+)

```lua
vim.pack.add({
  { src = "https://github.com/WKDSteve/lib.nvim" },
  { src = "https://github.com/WKDSteve/ui.nvim" },
  { src = "https://github.com/WKDSteve/spotlight.nvim" },
})
require("spotlight").setup()
```

## Verifying the install

```vim
:checkhealth spotlight
```

`vim.g.loaded_spotlight` only guards `plugin/spotlight.lua`, which defines
nothing else: setting it does not switch the plugin off once `setup()` is
called. To disable the plugin, do not call `setup()` (with lazy.nvim,
`enabled = false`).
