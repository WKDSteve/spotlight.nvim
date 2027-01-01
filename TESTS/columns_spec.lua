-- TESTS/columns_spec.lua
-- Marked words in aligned text fill their column cell. Asserted on the drawn
-- screen: what `spotlight.columns` does is drawing and nothing else.

local t = require("harness")

local M = {}

local LOG = {
  "09:01 INFO  worker-7 start job",
  "09:02 ERROR cache    flush now",
  "09:03 WARN  worker-9 retry job",
}

--- The drawn text of line `row` and, per cell, whether it has the background of `group`.
---@param row integer
---@param group string
---@return string text
---@return string marks # "#" for a cell in the group's background, "." for any other.
local function drawn(row, group)
  -- Twice, with a cell read in between: until then a Neovim without a UI reports stale colors, for
  -- plain matches as well.
  vim.cmd("redraw!")
  pcall(vim.api.nvim__inspect_cell, 1, 0, 0)
  vim.cmd("redraw!")
  local want = vim.api.nvim_get_hl(0, { name = group, link = false }).bg
  assert(want, "no background in " .. group)
  local text, marks = {}, {}
  local pos = vim.fn.screenpos(0, row, 1)
  for c = pos.col, math.min(pos.col + 39, vim.o.columns) do
    local cell = vim.api.nvim__inspect_cell(1, pos.row - 1, c - 1)
    text[#text + 1] = cell[1] == "" and "" or (cell[1] or " ")
    marks[#marks + 1] = (cell[2] and cell[2].background == want) and "#" or "."
  end
  return table.concat(text), (table.concat(marks):gsub("%.+$", ""))
end

function M.run()
  local spotlight = require("spotlight")
  local registry = require("spotlight.core.registry")
  local columns = require("spotlight.columns")

  local function open(lines, opts, tokens)
    registry.clear()
    spotlight.setup(vim.tbl_deep_extend("force", {
      persist = { enable = false },
      keymaps = false,
      notify = false,
      hover = false,
    }, opts or {}))
    vim.cmd("enew!")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.api.nvim_win_set_cursor(0, { #lines, 0 })
    for _, text in ipairs(tokens) do
      registry.add({ text = text, kind = "word" })
    end
  end

  vim.o.termguicolors = true

  -- ---------- centered (the default) ----------
  open(LOG, nil, { "cache", "INFO", "ERROR" })
  local text, marks = drawn(2, "Spotlight1")
  t.eq("the short word stands in the middle of its column", text:sub(1, 30), "09:02 ERROR  cache   flush now")
  t.eq("the whole cell is colored, the separator is not", marks, ("."):rep(12) .. ("#"):rep(8))
  marks = select(2, drawn(1, "Spotlight2"))
  t.eq("INFO is as wide as ERROR", marks, ("."):rep(6) .. ("#"):rep(5))
  marks = select(2, drawn(2, "Spotlight3"))
  t.eq("ERROR fills its column by itself", marks, ("."):rep(6) .. ("#"):rep(5))
  t.eq("the buffer is untouched", vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), LOG), true)

  -- ---------- the cursor line ----------
  vim.api.nvim_win_set_cursor(0, { 2, 12 })
  text, marks = drawn(2, "Spotlight1")
  t.eq("the cursor line shows the word where it is", text:sub(1, 30), LOG[2])
  t.eq("its cell is colored all the same", marks, ("."):rep(12) .. ("#"):rep(8))

  -- a cursor that leaves the line: redrawn without a full redraw
  vim.wo.cursorline = false
  vim.cmd("redraw")
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.api.nvim_exec_autocmds("CursorMoved", {})
  vim.cmd("redraw")
  local pos = vim.fn.screenpos(0, 2, 1)
  t.eq("the line the cursor left is centered again", vim.fn.screenstring(pos.row, pos.col + 12), " ")

  -- ---------- a selection ----------
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd("normal! Vj")
  marks = select(2, drawn(2, "Spotlight1"))
  t.ok("the padding inside a selection keeps the color of the selection", #marks <= 17)
  vim.cmd("normal! \27")

  -- ---------- left ----------
  open(LOG, { columns = { align = "left" } }, { "cache" })
  text, marks = drawn(2, "Spotlight1")
  t.eq("left: the word stays", text:sub(1, 30), LOG[2])
  t.eq("left: the cell is colored", marks, ("."):rep(12) .. ("#"):rep(8))

  -- ---------- off ----------
  open(LOG, { columns = { enable = false } }, { "cache" })
  text, marks = drawn(2, "Spotlight1")
  t.eq("off: the word stays", text:sub(1, 30), LOG[2])
  t.eq("off: only the word is colored", marks, ("."):rep(12) .. ("#"):rep(5))

  -- ---------- no column ----------
  open({ "one  two spaces", "a sentence without any", "last" }, nil, { "one" })
  marks = select(2, drawn(1, "Spotlight1"))
  t.eq("two spaces in a sentence are no column", marks, "###")

  open({ "x = 1    -- note", "", "last" }, nil, { "1" })
  marks = select(2, drawn(1, "Spotlight1"))
  t.eq("a single aligned line is no column", marks, "....#")

  -- ---------- only this occurrence ----------
  open({ "ab   x", "ab   x", "long x" }, nil, {})
  registry.add_at({ text = "ab", kind = "word" }, { buf = vim.api.nvim_get_current_buf(), row1 = 1, col1 = 1 })
  marks = select(2, drawn(1, "Spotlight1"))
  t.eq("a pinned occurrence fills its cell", marks, "####")
  marks = select(2, drawn(2, "Spotlight1"))
  t.eq("the other one is not colored", marks, "")

  -- ---------- multibyte neighbors ----------
  open({ "Jörg   Graz", "Özlem  Wien", "last" }, { columns = { align = "left" } }, { "Jörg" })
  marks = select(2, drawn(1, "Spotlight1"))
  t.eq("columns are compared by display width, not by bytes", marks, "######")

  -- ---------- the pure parts ----------
  t.eq("single spaces end no cell", #columns.gaps("a b c"), 0)
  t.eq("trailing spaces end no cell", #columns.gaps("a b   "), 0)
  t.eq("an indent ends no cell", #columns.gaps("   a b"), 0)
  t.eq("three spaces: two pad, one separates", vim.deep_equal(columns.gaps("ab   c"), { { stop = 2, pad = 2, next = 5 } }), true)

  -- ---------- options ----------
  spotlight.setup({ persist = { enable = false }, keymaps = false, columns = { align = "middle", enable = 1 } })
  local config = require("spotlight.config")
  t.eq("an unknown align falls back", config.get("columns.align"), "center")
  t.eq("a wrong enable falls back", config.get("columns.enable"), true)
  t.eq("both are reported", #config.issues, 2)

  registry.clear()
  vim.cmd("enew!")
end

return M
