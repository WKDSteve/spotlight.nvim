-- Feature sheet: <leader>sK on a word, `.` on the next one, <leader>sK again to take one off, a visual selection,
-- then <leader>sC. The leader is the default backslash.
return {
  id = "spotlight.toggle",
  title = "<leader>sK toggles every occurrence, . repeats it, <leader>sC clears",
  task = "spotlight.nvim/abnahme-spotlight-list-im-echten-chooser-und-farben",
  feature = "spotlight.toggle",
  sizes = { { rows = 24, cols = 80 } },
  steps = {
    { lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()]] },
    { keys = "gg0" },
    { keys = "\\sK", note = "the cursor is on foo" },
    {
      expect = [[_G.texts() == "foo" and _G.matches() >= 1]],
      note = "foo is spotlighted and drawn in this window",
    },
    { keys = "w." },
    { expect = [[_G.texts() == "bar,foo"]], note = ". repeats the toggle on the word now under the cursor" },
    {
      expect = [[_G.item("foo").hl ~= _G.item("bar").hl]],
      note = "each spotlight has a color of its own",
    },
    { hl = { text = "foo", group = "Spotlight1" }, note = "foo is drawn in its own group on the screen" },
    { hl = { row = 1, col = 5, cols = 3, group = "Spotlight2" }, note = "bar is drawn in the next group" },
    {
      expect = [[vim.fn.screenattr(1, 4) == vim.fn.screenattr(3, 12)]],
      note = "the space between the words is drawn like text that is no spotlight",
    },
    { keys = "\\sK" },
    { expect = [[_G.texts() == "foo"]], note = "the same key on bar takes it off again" },
    { keys = "3G0v2e\\sK" },
    {
      expect = [[_G.texts() == "bar only,foo" and vim.fn.mode() == "n"]],
      note = "a visual selection is spotlighted as it is, and visual mode is left",
    },
    { keys = "\\sC" },
    { expect = [[_G.texts() == "" and _G.matches() == 0]], note = "<leader>sC clears every spotlight" },
  },
  judge = { "the colors are told apart easily and the text stays readable in them" },
}
