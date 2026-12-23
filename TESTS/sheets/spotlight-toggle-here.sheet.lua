-- Feature sheet: <leader>sk marks only the occurrence under the cursor; the second foo of the line is its own
-- spotlight, the same key takes it off again, and a visual selection is marked only where it is.
return {
  id = "spotlight.toggle-here",
  title = "<leader>sk toggles only this occurrence",
  task = "spotlight.nvim/abnahme-spotlight-list-im-echten-chooser-und-farben",
  feature = "spotlight.toggle-here",
  sizes = { { rows = 24, cols = 80 } },
  steps = {
    { lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()]] },
    { keys = "gg0\\sk", note = "on the first foo" },
    {
      expect = [[_G.count() == 1 and _G.item("foo").scope == "buffer" and _G.matches() >= 1]],
      note = "one spotlight, scoped to this occurrence",
    },
    { hl = { row = 1, col = 1, cols = 3, group = "Spotlight1" }, note = "the first foo is colored" },
    {
      expect = [[vim.fn.screenattr(1, 9) == vim.fn.screenattr(1, 4)]],
      note = "the second foo of the line is not",
    },
    { keys = "2w\\sk", note = "on the second foo of the line" },
    { expect = [[_G.count() == 2]], note = "the second occurrence is a spotlight of its own" },
    { hl = { row = 1, col = 9, cols = 3, group = "Spotlight2" }, note = "and now drawn in a color of its own" },
    { keys = "\\sk" },
    { expect = [[_G.count() == 1]], note = "the same key on it takes only that one off" },
    {
      expect = [[vim.fn.screenattr(1, 9) == vim.fn.screenattr(1, 4)]],
      note = "the second foo is plain again",
    },
    { keys = "2G0viw\\sk", note = "select baz" },
    {
      expect = [[_G.count() == 2 and _G.item("baz").scope == "buffer" and vim.fn.mode() == "n"]],
      note = "the selection is marked only where it is",
    },
  },
  judge = { "the marked occurrence stands out from the text around it" },
}
