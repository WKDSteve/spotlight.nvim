-- Feature sheet: <leader>sW switches the spotlight under the cursor to whole-line rendering and back; on a word
-- without a spotlight it says so and changes nothing.
return {
  id = "spotlight.line",
  title = "<leader>sW toggles whole-line rendering",
  task = "spotlight.nvim/abnahme-spotlight-list-im-echten-chooser-und-farben",
  feature = "spotlight.line",
  sizes = { { rows = 24, cols = 80 } },
  steps = {
    { lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()]] },
    { keys = "gg0\\sK" },
    { keys = "\\sW" },
    { expect = [[_G.item("foo").line == true]], note = "foo is rendered across its lines" },
    { hl = { row = 1, col = 5, cols = 3, group = "Spotlight1" }, note = "bar, no spotlight, is colored: the line is" },
    { hl = { row = 1, col = 1, cols = 3, group = "Spotlight1" }, note = "the word itself keeps the color" },
    {
      expect = [[vim.fn.screenattr(3, 1) == vim.fn.screenattr(3, 12)]],
      note = "the line without foo is not colored",
    },
    { keys = "\\sW" },
    { expect = [[not _G.item("foo").line]], note = "and back to the word only" },
    {
      expect = [[vim.fn.screenattr(1, 5) == vim.fn.screenattr(1, 4)]],
      note = "bar is drawn like plain text again, only foo is colored",
    },
    { lua = [[_G.forget()]] },
    { keys = "w\\sW", note = "on bar, which is no spotlight" },
    { expect = [[#_G.notes > 0 and _G.texts() == "foo"]], note = "a message, and nothing changes" },
  },
  judge = { "the line color sits a little under the word's own color, and both stay readable" },
}
