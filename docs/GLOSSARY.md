# Glossary

The words this repository uses, explained as far as they matter here. It is not
a manual: each entry says what the term means in spotlight.nvim and where to
read more. How to use the commands is in [commands.md](commands.md).

- [Terms of this plugin](#terms-of-this-plugin)
- [Concepts and architecture](#concepts-and-architecture)
- [Neovim](#neovim)
- [Tools and libraries](#tools-and-libraries)

## Terms of this plugin

| Term | Meaning here | More |
| --- | --- | --- |
| **Spotlight** | One marked text with its own color. It marks every occurrence, in every window. | [MARKING.md](FEATURES/MARKING.md#toggle-a-spotlight-on-every-occurrence-of-the-token-under-the-cursor) |
| **This occurrence only** | A spotlight pinned to one line and column (`<leader>sk`). It lasts for the session only. | [MARKING.md](FEATURES/MARKING.md#toggle-a-spotlight-on-only-this-occurrence) |
| **Token** | What a toggle takes from under the cursor: a whole UUID, IP address, timestamp and the like, found by the patterns in `cursor.patterns`; `<cword>` is the last resort. | [MARKING.md](FEATURES/MARKING.md#log-aware-cursor-resolver) |
| **Palette slot** | One of the eight colors, groups `Spotlight1` to `Spotlight8`. A free slot is preferred over one already in use. | [RENDERING.md](FEATURES/RENDERING.md#auto-color-palette) |
| **Lock** | A spotlight keeps its slot; no other spotlight gets that color. | [RENDERING.md](FEATURES/RENDERING.md#locking-a-palette-slot) |
| **Whole line** | A per-spotlight switch that colors the line the token sits on instead of the token only. | [RENDERING.md](FEATURES/RENDERING.md#whole-line-highlighting) |
| **Occurrence map** | `:Spotlight map`: a sign next to every matching line. It is drawn once and does not follow later edits. | [FINDING.md](FEATURES/FINDING.md#occurrence-density-sign-column) |
| **Navigation scope** | With `nav.scope = "auto"`, a jump from inside a match follows that spotlight, from anywhere else all of them; `!` searches all. | [commands.md](commands.md#navigation) |
| **Set** | A named snapshot of the active spotlights. Switching to it replaces them. | [PERSISTENCE.md](FEATURES/PERSISTENCE.md#spotlight-sets) |
| **Origin** | The file a spotlight was created in. It decides whether the spotlight is saved, not where it shows. | [PERSISTENCE.md](FEATURES/PERSISTENCE.md#why-origin-not-appearance) |
| **Window opt-out** | `:Spotlight winopt off`: this window shows no spotlights. | [RENDERING.md](FEATURES/RENDERING.md#per-window-opt-out) |

## Concepts and architecture

| Term | Meaning here | More |
| --- | --- | --- |
| **Literal match** | A spotlight's text is searched as it is, not as a regex, and case-sensitive unless `match.ignore_case` is set. | [MARKING.md](FEATURES/MARKING.md#case-pinned-matching) |
| **Word boundary by shape** | A token taken from under the cursor must stand alone as a word only if it consists entirely of letters, digits and `_`. | [configuration.md](configuration.md#word-boundaries-follow-the-tokens-shape) |
| **`matchadd()` rather than extmarks** | Neovim keeps the pattern and evaluates it for the visible lines, so no positions are stored and a large file costs no more. | [architecture.md](architecture.md#why-matchadd-and-not-extmarks) |

## Neovim

| Term | Meaning here | More |
| --- | --- | --- |
| **`<cword>`** | The word under the cursor as `'iskeyword'` splits it; a UUID is five of them. | [`:help <cword>`](https://neovim.io/doc/user/cmdline/#%3Ccword%3E) |
| **`'termguicolors'`** | Should be on, else the palette colors are only approximated. | [`:help 'termguicolors'`](https://neovim.io/doc/user/options/#'termguicolors') |
| **Quickfix list** | Neovim's list of positions in files; `:Spotlight qf` puts the matching lines there. | [`:help quickfix`](https://neovim.io/doc/user/quickfix/) |
| **`User SpotlightChanged`** | The event other plugins listen to, to mirror the spotlights. | [api.md](api.md) |
| **Health check** | `:checkhealth spotlight`: dependencies, configuration and the current state. | [health.md](health.md) |

## Tools and libraries

| Term | Meaning here | More |
| --- | --- | --- |
| **lib.nvim** | Shared base of the plugins of this family: command layer, notifications, file writes, progress. | [lib.nvim](https://github.com/WKDSteve/lib.nvim) |
| **ui.nvim** | Its `ui.kit` draws the spotlight list, and its context menu shows this plugin's entries. | [ui.nvim](https://github.com/WKDSteve/ui.nvim) |
| **testing.nvim** | Test runner of this family; runs the specs headless. | [testing.nvim](https://github.com/WKDSteve/testing.nvim) |
