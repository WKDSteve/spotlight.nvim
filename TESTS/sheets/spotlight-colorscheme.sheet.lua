-- Live check: the spotlights keep their colors through a change of the colorscheme and of 'background', as drawn on
-- the screen. A colorscheme clears the groups it does not know, so without the plugin's ColorScheme and OptionSet
-- handlers the words would be plain.
return {
  id = "spotlight.colorscheme",
  title = "The spotlights are drawn in their colors after :colorscheme and :set background",
  task = "spotlight.nvim/abnahme-spotlight-list-im-echten-chooser-und-farben",
  feature = "spotlight.toggle",
  sizes = { { rows = 24, cols = 80 } },
  steps = {
    { lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); vim.o.background = "dark"; _G.boot()]] },
    { keys = "gg0\\sKw\\sK" },
    { hl = { row = 1, col = 1, cols = 3, fg = "#1c1c1c", bg = "#ffd75f", bold = true }, note = "foo: the first dark color" },
    { hl = { row = 1, col = 5, cols = 3, fg = "#1c1c1c", bg = "#87d7ff", bold = true }, note = "bar: the second" },
    { keys = ":set background=light<CR>" },
    { hl = { row = 1, col = 1, cols = 3, fg = "#ffffff", bg = "#b58900", bold = true }, note = "foo: the first light color" },
    { hl = { row = 1, col = 5, cols = 3, fg = "#ffffff", bg = "#268bd2", bold = true }, note = "bar: the second" },
    {
      expect = [[vim.g.colors_name == nil]],
      note = "without a :colorscheme so far, 'background' raises no ColorScheme: OptionSet has to do it",
    },
    { keys = ":set background=dark<CR>" },
    { hl = { row = 1, col = 1, cols = 3, bg = "#ffd75f" }, note = "and back" },
    { hl = { row = 1, col = 5, cols = 3, bg = "#87d7ff" } },
    { keys = ":colorscheme habamax<CR>" },
    { expect = [[vim.g.colors_name == "habamax" and vim.o.background == "dark"]] },
    {
      hl = { row = 1, col = 1, cols = 3, fg = "#1c1c1c", bg = "#ffd75f", bold = true },
      note = "a colorscheme drops the groups it does not know: foo as before",
    },
    { hl = { row = 1, col = 5, cols = 3, fg = "#1c1c1c", bg = "#87d7ff", bold = true }, note = "bar as before" },
  },
}
