-- Feature sheet: :Spotlight map puts a sign on every line that holds a spotlight, :Spotlight map clear takes
-- them away.
return {
  id = "spotlight.map",
  title = ":Spotlight map and map clear",
  task = "spotlight.nvim/abnahme-spotlight-list-im-echten-chooser-und-farben",
  feature = "spotlight.map",
  sizes = { { rows = 24, cols = 80 } },
  steps = {
    { lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()]] },
    {
      lua = [[_G.marks = function()
        return #vim.api.nvim_buf_get_extmarks(0, require("spotlight.map").namespace(), 0, -1, {})
      end]],
    },
    { keys = "gg0\\sK" },
    { keys = ":Spotlight map<CR>" },
    { expect = [[_G.marks() == 2]], note = "a sign on line 1 and line 2" },
    { hl = { row = 1, col = 1, cols = 2, group = "Spotlight1" }, note = "line 1: the sign is drawn in the group of foo" },
    { hl = { row = 2, col = 1, cols = 2, group = "Spotlight1" }, note = "line 2 holds foo too, so the same group" },
    {
      hl = { row = 3, col = 1, cols = 2, group = "SignColumn" },
      note = "line 3 holds no spotlight: its sign column stays plain",
    },
    { keys = ":Spotlight map clear<CR>" },
    { expect = [[_G.marks() == 0]], note = "map clear removes them" },
  },
  judge = { "the signs sit where one expects them and are told apart from the text" },
}
