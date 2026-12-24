-- Feature sheet: <leader>sL opens the list of spotlights (the chooser is a recorder, see _helpers.lua) and
-- choosing one jumps to it. The real float, its swatches and its keys: spotlight-list-float.
return {
  id = "spotlight.list",
  title = "<leader>sL lists the spotlights, choosing one jumps to it",
  task = "spotlight.nvim/abnahme-spotlight-list-im-echten-chooser-und-farben",
  feature = "spotlight.list",
  sizes = { { rows = 24, cols = 80 } },
  steps = {
    { lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()]] },
    { keys = "gg0\\sKw\\sK" },
    { expect = [[_G.texts() == "bar,foo"]], note = "foo and bar are spotlighted" },
    { keys = "3G0\\sL", note = "on the last line, which has no foo" },
    {
      expect = [[_G.chooser and _G.chooser.title:find("select to jump", 1, true) ~= nil]],
      note = "the chooser opens in jump mode",
    },
    {
      expect = [[_G.rows():find("foo", 1, true) ~= nil and _G.rows():find("bar", 1, true) ~= nil]],
      note = "one row per spotlight",
    },
    {
      lua = [[for _, e in ipairs(_G.chooser.items) do if e.value.text == "foo" then _G.chooser.on_select(e) end end]],
      note = "choosing foo",
    },
    {
      expect = [[vim.api.nvim_get_current_line():sub(vim.fn.col("."), vim.fn.col(".") + 2) == "foo"]],
      note = "the cursor is on an occurrence of foo",
    },
    {
      expect = [[(function()
        local seen = {}
        local function bg(group)
          return vim.api.nvim_get_hl(0, { name = group, link = false }).bg
        end
        for _, e in ipairs(_G.chooser.items) do
          local h = e.highlights[1]
          if bg(h.hl_group) ~= bg(e.value.hl) or h.col_start ~= 0 or seen[h.hl_group] then
            return false
          end
          seen[h.hl_group] = true
        end
        return #_G.chooser.items == 2
      end)()]],
      note = "each row's swatch has the color of its spotlight, one group per row",
    },
    { lua = [[_G.forget()]] },
    { keys = ":Spotlight list remove<CR>" },
    {
      expect = [[_G.chooser and _G.chooser.title:find("select to remove", 1, true) ~= nil]],
      note = "the list opens in remove mode",
    },
    {
      lua = [[for _, e in ipairs(_G.chooser.items) do if e.value.text == "bar" then _G.chooser.on_select(e) end end]],
      note = "choosing bar",
    },
    { expect = [[_G.texts() == "foo"]], note = "removes that spotlight" },
  },
}
