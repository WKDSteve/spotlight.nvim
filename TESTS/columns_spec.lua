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
  vim.wait(5) -- the edges are set after the redraw that misses them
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

  ---@param n integer
  local function dots(n)
    return ("."):rep(n)
  end
  ---@param n integer
  local function full(n)
    return ("#"):rep(n)
  end
  local function edges()
    local ns = vim.api.nvim_get_namespaces().spotlight_columns_edge
    return vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
  end

  -- ---------- centered, with an edge (the default) ----------
  open(LOG, nil, { "cache", "INFO", "ERROR" })
  local text, marks = drawn(2, "Spotlight1")
  t.eq("the short word stands in the middle of its column", text:sub(1, 34), "09:02  ERROR    cache    flush now")
  t.eq("the whole cell and its edges are colored", marks, dots(14) .. full(10))
  marks = select(2, drawn(1, "Spotlight2"))
  t.eq("INFO is as wide as ERROR", marks, dots(6) .. full(7))
  marks = select(2, drawn(2, "Spotlight3"))
  t.eq("ERROR has an edge as well", marks, dots(6) .. full(7))
  text, marks = drawn(1, "Spotlight1")
  t.eq("an unmarked word of the column moves along", text:sub(1, 34), "09:01  INFO    worker-7  start job")
  t.eq("but is not colored", marks, "")
  t.eq("the buffer is untouched", vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), LOG), true)

  -- ---------- the cursor line ----------
  vim.api.nvim_win_set_cursor(0, { 2, 12 })
  text, marks = drawn(2, "Spotlight1")
  t.eq("the cursor line shows the word where it is", text:sub(1, 34), "09:02  ERROR   cache     flush now")
  t.eq("its cell is colored all the same", marks, dots(14) .. full(10))

  -- a cursor that leaves the line: redrawn without a full redraw
  vim.wo.cursorline = false
  vim.cmd("redraw")
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.api.nvim_exec_autocmds("CursorMoved", {})
  vim.cmd("redraw")
  local pos = vim.fn.screenpos(0, 2, 1)
  t.eq("the line the cursor left is centered again", vim.fn.screenstring(pos.row, pos.col + 15), " ")

  -- ---------- a selection ----------
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd("normal! V2j")
  text = drawn(2, "Spotlight1")
  t.eq("a selected line shows its words where they are", text:sub(1, 34), "09:02  ERROR   cache     flush now")
  vim.cmd("normal! \27")

  -- ---------- the edges follow the text and the spotlights ----------
  drawn(1, "Spotlight1")
  t.eq("two columns in three lines have two edges each", #edges(), 12)
  local before = vim.inspect(edges())
  drawn(1, "Spotlight1")
  t.eq("drawing again leaves them alone", vim.inspect(edges()), before)
  vim.api.nvim_buf_set_lines(0, 0, 0, false, { "a title" })
  drawn(1, "Spotlight1")
  t.eq("a line above moves them", edges()[1][2], 1)
  vim.api.nvim_buf_set_lines(0, 1, -1, false, { "gone" })
  drawn(1, "Spotlight1")
  t.eq("no table, no edges", #edges(), 0)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, LOG)
  drawn(1, "Spotlight1")
  t.eq("they come back with the table", #edges(), 12)
  registry.clear()
  drawn(1, "Spotlight1")
  t.eq("and go with the last spotlight", #edges(), 0)

  -- ---------- two windows on one buffer ----------
  local long = {}
  for i = 1, 400 do
    long[i] = LOG[i % 3 + 1]
  end
  open(long, nil, { "cache" })
  vim.cmd("split")
  vim.cmd("normal! gg")
  drawn(1, "Spotlight1")
  local both = #edges()
  drawn(1, "Spotlight1")
  t.eq("two places in one buffer do not take the edges from each other", #edges(), both)
  t.ok("only lines around the windows have edges", both > 0 and both < 800)
  vim.cmd("only!")

  -- A second window finds the edges in place already; its first drawing must not keep the wrong offset.
  open(LOG, nil, { "cache" })
  drawn(2, "Spotlight1")
  vim.cmd("split")
  vim.cmd("redraw")
  vim.wait(20) -- no further redraw from here: it has to ask for one itself
  local second = vim.fn.screenpos(0, 2, 1)
  t.eq("a new window on the buffer centers as well", vim.fn.screenstring(second.row, second.col + 14), "c")
  t.eq("and not one cell early", vim.fn.screenstring(second.row, second.col + 13), " ")
  vim.cmd("only!")
  open(long, nil, { "cache" })

  -- Scrolling and typing with the edges around. What is drawn in the end has to be right.
  vim.cmd("normal! gg")
  for i = 1, 120 do
    vim.cmd("normal! " .. (i % 40 == 0 and "gg" or "\5"))
    if i % 7 == 0 then
      vim.api.nvim_buf_set_text(0, vim.fn.line("w0"), 0, vim.fn.line("w0"), 0, { "x" })
    end
    vim.cmd("redraw")
    if i % 3 == 0 then
      vim.wait(1)
    end
  end
  vim.cmd("normal! gg")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, long)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  text = drawn(4, "Spotlight1")
  t.eq("after scrolling and typing the edges are right", text:sub(1, 32), "09:02 ERROR   cache    flush now")

  -- ---------- left ----------
  open(LOG, { columns = { align = "left" } }, { "cache" })
  text, marks = drawn(2, "Spotlight1")
  t.eq("left: the word stays at the left edge", text:sub(1, 32), "09:02 ERROR  cache     flush now")
  t.eq("left: the cell is colored", marks, dots(12) .. full(10))

  -- ---------- without an edge ----------
  open(LOG, { columns = { padding = 0 } }, { "cache" })
  text, marks = drawn(2, "Spotlight1")
  t.eq("no padding: centered in the cell", text:sub(1, 30), "09:02 ERROR  cache   flush now")
  t.eq("no padding: the cell is colored", marks, dots(12) .. full(8))
  t.eq("no padding: nothing moves", #edges(), 0)

  -- ---------- off ----------
  open(LOG, { columns = { enable = false } }, { "cache" })
  text, marks = drawn(2, "Spotlight1")
  t.eq("off: the word stays", text:sub(1, 30), LOG[2])
  t.eq("off: only the word is colored", marks, dots(12) .. full(5))

  -- switched off while the edges are there
  open(LOG, nil, { "cache" })
  drawn(2, "Spotlight1")
  t.eq("on: edges", #edges(), 6)
  spotlight.setup({ persist = { enable = false }, keymaps = false, columns = { enable = false } })
  t.eq("off: no edges left", #edges(), 0)

  -- ---------- no column ----------
  open({ "one  two spaces", "a sentence without any", "last" }, nil, { "one" })
  marks = select(2, drawn(1, "Spotlight1"))
  t.eq("two spaces in a sentence are no column", marks, full(3))

  open({ "x = 1    -- note", "", "last" }, nil, { "1" })
  marks = select(2, drawn(1, "Spotlight1"))
  t.eq("a single aligned line is no column", marks, dots(4) .. full(1))

  open({ "user anna in", "user otto in", "last" }, nil, { "user" })
  text = drawn(1, "Spotlight1")
  t.eq("words that happen to align are no column", text:sub(1, 12), "user anna in")

  -- ---------- only this occurrence ----------
  open({ "ab   x", "ab   x", "long x" }, { columns = { padding = 0 } }, {})
  registry.add_at({ text = "ab", kind = "word" }, { buf = vim.api.nvim_get_current_buf(), row1 = 1, col1 = 1 })
  marks = select(2, drawn(1, "Spotlight1"))
  t.eq("a pinned occurrence fills its cell", marks, full(4))
  marks = select(2, drawn(2, "Spotlight1"))
  t.eq("the other one is not colored", marks, "")

  -- ---------- multibyte neighbors ----------
  open({ "Jörg   Graz", "Özlem  Wien", "last" }, { columns = { align = "left" } }, { "Jörg" })
  text, marks = drawn(1, "Spotlight1")
  t.eq("columns are compared by display width, not by bytes", marks, full(8))
  t.eq("the edges sit between characters", vim.trim(text), "Jörg    Graz")

  -- ---------- a whole line ----------
  open({ "INFO  panic", "ERROR other", "last" }, nil, { "INFO", "panic" })
  registry.set_line(registry.find_by_text("panic").id, true)
  marks = select(2, drawn(1, "Spotlight1"))
  t.eq("a cell keeps its color in a line marked as a whole", marks, full(7))

  -- The edge of an unmarked word in such a line has the line's color, wherever the line counts as marked.
  ---@param row integer
  ---@return integer
  local function colored_edges(row)
    drawn(row, "Spotlight1")
    local ns, n = vim.api.nvim_get_namespaces().spotlight_columns_edge, 0
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, { row - 1, 0 }, { row - 1, -1 }, { details = true })) do
      n = n + (mark[4].virt_text[1][2] and 1 or 0)
    end
    return n
  end
  local cased = { "WARN  Panic", "ERROR other", "last" }
  open(cased, { match = { ignore_case = true } }, { "panic", "error" })
  registry.set_line(registry.find_by_text("panic").id, true)
  t.eq("the edges of a marked line follow ignore_case", colored_edges(1), 2)
  open({ "WARN  panics", "ERROR other", "last" }, nil, { "panic", "ERROR" })
  registry.set_line(registry.find_by_text("panic").id, true)
  t.eq("a part of a word marks no line, so its edges stay plain", colored_edges(1), 0)
  open({ "WARN  panic", "ERROR other", "WARN  panic", "last" }, nil, { "ERROR" })
  local pinned = registry.add_at({ text = "panic", kind = "word" }, { buf = vim.api.nvim_get_current_buf(), row1 = 3, col1 = 7 })
  registry.set_line(pinned.id or registry.find_by_text("panic").id, true)
  t.eq("a pinned line colors the edges of its own line", colored_edges(3), 2)
  t.eq("and of no other line", colored_edges(1), 0)

  -- ---------- case ----------
  open({ "Info  x", "ERROR x", "last" }, { match = { ignore_case = true } }, { "info" })
  marks = select(2, drawn(1, "Spotlight1"))
  t.eq("ignore_case holds for the cell as well", marks, full(7))

  -- ---------- options ----------
  spotlight.setup({
    persist = { enable = false },
    keymaps = false,
    notify = false,
    columns = { align = "middle", enable = 1, padding = 1.5 },
  })
  local config = require("spotlight.config")
  t.eq("an unknown align falls back", config.get("columns.align"), "center")
  t.eq("a wrong enable falls back", config.get("columns.enable"), true)
  t.eq("a wrong padding falls back", config.get("columns.padding"), 1)
  t.eq("all three are reported", #config.issues, 3)

  registry.clear()
  vim.cmd("enew!")
end

return M
