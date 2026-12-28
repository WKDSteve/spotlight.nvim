-- Live check: `:Spotlight list` in the real chooser, as it is drawn: the float with its title and rows, a swatch per
-- row in the color its word has in the text, and the keys inside the float (j, k, <CR>, <Esc>, q) with their effect
-- in every mode. `ui.kit.select` is lib.nvim's `lib.nvim.ui.kit.select`, the module ui.nvim hands on under that name.
-- The other list sheets use a recorder in its place and check what the chooser is handed.
return {
  id = "spotlight.list-float",
  title = ":Spotlight list in the real chooser: the float, the swatches, the keys",
  task = "spotlight.nvim/abnahme-spotlight-list-im-echten-chooser-und-farben",
  feature = "spotlight.list",
  sizes = { { rows = 24, cols = 80 } },
  limits = { wait = 15000 },
  steps = {
    { lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot(nil, true)]] },
    { keys = "gg0\\sKw\\sK", note = "foo in the first color, bar in the second" },

    { keys = "3G0", note = "to line 3, which has bar and no foo" },
    -- without a redraw Neovim before 0.13 places the float at the cursor of the last one
    { lua = "vim.cmd.redraw()" },
    { keys = "\\sL" },
    { wait = [[_G.float_title() == "Spotlights — select to jump"]], note = "the float is open and has the cursor" },
    { expect = [[_G.shown() == "foo 3|bar 3"]], note = "a row per spotlight with its count in this buffer" },
    -- the float lies on lines 4 to 7 of the screen, below the cursor, its text starts in column 2; the swatch is two cells wide
    { hl = { text = "select to jump", group = "FloatTitle" }, note = "the title is drawn" },
    {
      hl = { row = 5, col = 2, cols = 2, bg = "#ffd75f" },
      note = "the swatch of foo, on the row the cursor is on (that row is drawn reversed)",
    },
    { hl = { row = 6, col = 2, cols = 2, bg = "#87d7ff" }, note = "the swatch of bar" },
    { hl = { row = 1, col = 1, cols = 3, bg = "#ffd75f" }, note = "foo in the text has the color of its swatch" },
    { hl = { row = 1, col = 5, cols = 3, bg = "#87d7ff" }, note = "bar has the color of its swatch" },
    {
      expect = [[vim.fn.screenattr(6, 5) == vim.fn.screenattr(6, 16)]],
      note = "the word in the row is plain, only the swatch is colored",
    },

    { keys = "j" },
    { expect = [[vim.api.nvim_win_get_cursor(0)[1] == 2]], note = "j: the row of bar" },
    { keys = "j" },
    { expect = [[vim.api.nvim_win_get_cursor(0)[1] == 1]], note = "j on the last row: back to the first" },
    { keys = "k" },
    { expect = [[vim.api.nvim_win_get_cursor(0)[1] == 2]], note = "k on the first row: the last" },
    { keys = "k" },
    { keys = "<CR>" },
    { wait = [[_G.float_title() == nil and _G.at() == "1:0"]], note = "<CR> on foo: the float is gone, the cursor on foo" },
    { expect = [[_G.texts() == "bar,foo"]], note = "a jump changes no spotlight" },

    { keys = "3G0\\sL" },
    { wait = [[_G.float_title() ~= nil]] },
    { keys = "j<Esc>" },
    { wait = [[_G.float_title() == nil and _G.at() == "3:0"]], note = "<Esc> closes it, the cursor stays" },
    { keys = "\\sL" },
    { wait = [[_G.float_title() ~= nil]] },
    { keys = "jq" },
    { wait = [[_G.float_title() == nil and _G.at() == "3:0"]], note = "q too" },
    { expect = [[_G.texts() == "bar,foo"]], note = "and nothing was chosen" },

    { keys = ":Spotlight list lock<CR>" },
    { wait = [[_G.float_title() == "Spotlights — select to toggle lock"]] },
    { keys = "j<CR>" },
    { wait = [[_G.float_title() == nil and _G.item("bar").locked == true]], note = "<CR> locks bar" },
    { keys = ":Spotlight list line<CR>" },
    { wait = [[_G.float_title() == "Spotlights — select to toggle whole-line rendering"]] },
    { expect = [[_G.shown() == "foo 3|bar (locked) 3"]], note = "the lock is in the row" },
    { keys = "<CR>" },
    { wait = [[_G.float_title() == nil and _G.item("foo").line == true]], note = "<CR> on foo: its whole lines" },
    { hl = { row = 2, col = 1, cols = 3, bg = "#ffd75f" }, note = "baz, in a line with foo, has the color of foo" },
    { keys = ":Spotlight list<CR>" },
    { wait = [[_G.float_title() ~= nil]] },
    { expect = [[_G.shown() == "foo (whole line) 3|bar (locked) 3"]], note = "both are in the rows" },
    { keys = "q" },
    { wait = [[_G.float_title() == nil]] },

    { keys = ":Spotlight list remove foo<CR>" },
    { wait = [[_G.float_title() == "Spotlights — select to remove"]] },
    { expect = [[_G.shown() == "foo (whole line) 3"]], note = "the filter leaves the row of foo" },
    { keys = "<CR>" },
    { wait = [[_G.float_title() == nil and _G.texts() == "bar"]], note = "<CR> removes foo" },
    {
      expect = [[vim.fn.screenattr(2, 1) == vim.fn.screenattr(2, 4)]],
      note = "its color is gone from the text",
    },
    { hl = { row = 2, col = 9, cols = 3, bg = "#87d7ff" }, note = "bar keeps its own" },
  },
  judge = { "the swatches are wide enough to tell the colors apart, also on the row the cursor is on" },
}
