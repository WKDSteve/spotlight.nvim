---@module 'spotlight.columns'
---@brief Spotlights in aligned text fill their whole column.
---@description
--- In a log or a table the words of one column differ in length, so their
--- colored blocks end at different places:
---
---   INFO  worker-7 start          [ INFO  ] [ worker-7 ] start
---   ERROR cache    flush    ->    [ ERROR ] [  cache   ] flush
---
--- This module paints the whole cell in the spotlight's color, puts
--- `columns.padding` spaces at both of its edges and, with `columns.align =
--- "center"`, shows a shorter word in the middle. It only draws: the buffer, the
--- pattern, the counts and the navigation stay as they are.
---
--- A column needs neighbors: a run of lines that all start a word at both edges
--- of the cell, at least one of them with two or more spaces in front of the
--- right edge. Without that, two stray spaces in a sentence would be a column.
---
--- Two kinds of drawing, both started from a decoration provider, so no
--- autocommand has to watch the text:
---
---   - the edges are inline virtual text, which Neovim does not take per redraw.
---     They are set in *every* line of the run, marked or not: the edge moves
---     what is behind it, and the columns have to stay aligned. A redraw has
---     already worked out which lines fit when it gets here, so it only notices
---     that the edges are out of date, and they are set right after it.
---   - the cell itself is drawn per visible line.
---
--- The lines are read in blocks around the window (`BLOCK`), never the whole
--- buffer, and only again when the text or the spotlights changed.
---
--- The line of the cursor is the exception to the centering: there the word
--- stands where it really is, otherwise the cursor would sit next to the
--- character it is on.

local config = require("spotlight.config")
local lib = require("spotlight.util.lib")
local match = require("spotlight.core.match")
local pattern = require("spotlight.core.pattern")
local registry = require("spotlight.core.registry")

local M = {}

local NS = vim.api.nvim_create_namespace("spotlight_columns")
local NS_EDGE = vim.api.nvim_create_namespace("spotlight_columns_edge")

--- Lines are analysed in blocks of this size, with at least one block of margin
--- around the window: scrolling stays within an analysed range most of the time.
local BLOCK = 50

--- The cell of one column in one line; byte offsets are 0-based.
---@class Spotlight.ColumnCell
---@field start integer # Where the word starts.
---@field stop integer  # Byte behind the word.
---@field pad integer   # Spaces behind the word that belong to the cell.
---@field item Spotlight.Item|nil # The spotlight on the word, if it has one.

--- State of the window being drawn, set by `on_win` for the `on_line` calls after it.
---@class Spotlight.ColumnsFrame
---@field rows table<integer, Spotlight.ColumnCell[]>
---@field center boolean
---@field padding integer
---@field priority integer
---@field cursor integer # 0-based line of the cursor in this window.
---@field leftcol integer
---@field visual_first integer # 0-based; first > last without a selection.
---@field visual_last integer
local frame

---@internal
--- Display column of byte offset `byte` in `line`, or nil behind a tab (its
--- width depends on 'tabstop', and a tab is no space-aligned column anyway).
---@param line string
---@param byte integer
---@return integer|nil
local function cell_of(line, byte)
  local head = line:sub(1, byte)
  if head:find("\t", 1, true) then
    return nil
  end
  return head:find("[\128-\255]") and vim.fn.strdisplaywidth(head) or byte
end

---@internal
--- The byte at which a word starts at display column `cell` of `line`, or nil.
---@param line string
---@param cell integer
---@return integer|nil
local function start_at(line, cell)
  local byte = cell
  if line:find("[\128-\255]") then
    byte = 0
    local width = 0
    for _, start in ipairs(vim.str_utf_pos(line)) do
      if width >= cell then
        break
      end
      local stop = start + vim.str_utf_end(line, start)
      width = width + vim.fn.strdisplaywidth(line:sub(start, stop))
      byte = stop
    end
    if width ~= cell then
      return nil
    end
  end
  if line:sub(1, byte):find("\t", 1, true) then
    return nil
  end
  if line:find("^%S", byte + 1) and (byte == 0 or line:sub(byte, byte) == " ") then
    return byte
  end
  return nil
end

---@internal
--- Every place in `line` where a spotlight covers a whole blank-separated word
--- that another word follows, as 0-based byte offsets.
---@param line string
---@param row integer # 0-based.
---@param buf integer
---@param items Spotlight.Item[]
---@param ignore_case boolean
---@return { start: integer, stop: integer, next: integer, item: Spotlight.Item }[]
local function marked_words(line, row, buf, items, ignore_case)
  local out = {}
  local hay = ignore_case and vim.fn.tolower(line) or line
  if #hay ~= #line then
    return out -- a letter whose lower case has another length: the offsets would be wrong
  end
  -- Backwards: of two spotlights on one word the later one is on top.
  for i = #items, 1, -1 do
    local item = items[i]
    local pinned = item.scope == "buffer"
    if not item.line and not (pinned and (item.buf ~= buf or item.row1 ~= row + 1)) then
      local needle = ignore_case and vim.fn.tolower(item.text) or item.text
      local init = 1
      while true do
        local first, last = hay:find(needle, init, true)
        if not first then
          break
        end
        init = last + 1
        if (first == 1 or line:sub(first - 1, first - 1) == " ") and not (pinned and item.col1 ~= first) then
          local after = line:match("^ +()%S", last + 1)
          if after then
            out[#out + 1] = { start = first - 1, stop = last, next = after - 1, item = item }
          end
        end
      end
    end
  end
  return out
end

--- The column cells in `lines`: for each line of a run around a marked word, the
--- cell of that column, whether the word in it is marked or not.
---@param lines string[]
---@param first integer # 0-based line number of `lines[1]`.
---@param buf integer
---@param items Spotlight.Item[]
---@param opts { ignore_case: boolean, max_len: integer }
---@return table<integer, Spotlight.ColumnCell[]> # By 0-based line number, each list from left to right.
function M.analyse(lines, first, buf, items, opts)
  local words, seen, rows = {}, {}, {}

  ---@param i integer
  ---@param left integer
  ---@param right integer
  ---@return integer|nil start
  ---@return integer|nil next_start
  local function edges(i, left, right)
    local line = lines[i]
    if not line or #line > opts.max_len then
      return nil
    end
    local start = start_at(line, left)
    return start, start and start_at(line, right)
  end

  ---@param i integer
  ---@param left integer
  ---@param right integer
  local function add_run(i, left, right)
    local from, to = i, i
    while select(2, edges(from - 1, left, right)) do
      from = from - 1
    end
    while select(2, edges(to + 1, left, right)) do
      to = to + 1
    end
    local key = left .. ":" .. right
    local run, wide = {}, false
    for j = from, to do
      seen[j .. ":" .. key] = true
      local start, next_start = edges(j, left, right)
      local text = lines[j]:sub(start + 1, next_start):gsub(" +$", "")
      local pad = next_start - start - #text - 1
      wide = wide or pad > 0
      run[j] = { start = start, stop = start + #text, pad = pad }
    end
    if from == to or not wide then
      return
    end
    for j = from, to do
      local cell = run[j]
      local row = first + j - 1
      rows[row] = rows[row] or {}
      local free = true
      for _, other in ipairs(rows[row]) do
        free = free and (cell.start > other.stop + other.pad or other.start > cell.stop + cell.pad)
      end
      if free then
        for _, word in ipairs(words[j]) do
          if word.start == cell.start and word.stop == cell.stop then
            cell.item = word.item
            break
          end
        end
        table.insert(rows[row], cell)
      end
    end
  end

  for i, line in ipairs(lines) do
    words[i] = #line <= opts.max_len and marked_words(line, first + i - 1, buf, items, opts.ignore_case) or {}
  end
  for i, line in ipairs(lines) do
    for _, word in ipairs(words[i]) do
      local left, right = cell_of(line, word.start), cell_of(line, word.next)
      if left and right and not seen[i .. ":" .. left .. ":" .. right] then
        add_run(i, left, right)
      end
    end
  end
  for _, cells in pairs(rows) do
    table.sort(cells, function(a, b)
      return a.start < b.start
    end)
  end
  return rows
end

--- Changes with every change to the spotlights or the options.
local version = 0

--- Per window: the last analysis and what it was made from.
--- `padding` is the width of the edges that are in the buffer by now.
---@type table<integer, { key: string, rows: table<integer, Spotlight.ColumnCell[]>, padding: integer, buf: integer }>
local analysed = {}

---@internal
--- Whether `item` marks `line` as a whole. Asked with the item's own pattern, so case and word boundaries count as they
--- do for the match; a pinned spotlight belongs to one line of one buffer.
---@param item Spotlight.Item
---@param line string
---@param row integer # 0-based.
---@param buf integer
---@return boolean
local function marks_line(item, line, row, buf)
  if not item.line then
    return false
  end
  if item.scope == "buffer" then
    return item.buf == buf and item.row1 == row + 1
  end
  local re = pattern.compile(item.pattern)
  return re ~= nil and re:match_str(line) ~= nil
end

---@internal
--- Bring the edges of lines `first` to `last` up to date. Only what differs is
--- touched, since a changed extmark redraws its line.
---@param buf integer
---@param first integer
---@param last integer # Exclusive.
---@param lines string[]
---@param rows table<integer, Spotlight.ColumnCell[]>
---@param items Spotlight.Item[]
---@return nil
local function place_edges(buf, first, last, lines, rows, items)
  local width = config.get("columns.padding")
  local want = {}
  if width > 0 then
    for row, cells in pairs(rows) do
      -- In a line that is marked as a whole the edges of an unmarked word have its color.
      local line_hl
      for _, item in ipairs(items) do
        if marks_line(item, lines[row - first + 1], row, buf) then
          line_hl = item.hl
        end
      end
      for _, cell in ipairs(cells) do
        local hl = cell.item and cell.item.hl or line_hl or ""
        want[row .. ":" .. cell.start .. ":l:" .. hl] = { row, cell.start, hl }
        want[row .. ":" .. (cell.stop + cell.pad) .. ":r:" .. hl] = { row, cell.stop + cell.pad, hl }
      end
    end
  end
  -- At the end of the buffer, whatever is left of deleted lines goes as well.
  local at_end = last >= vim.api.nvim_buf_line_count(buf)
  local stop = at_end and -1 or { last, 0 }
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, NS_EDGE, { first, 0 }, stop, { details = true })) do
    local id, row, col, d = mark[1], mark[2], mark[3], mark[4]
    if at_end or row < last then
      local chunk = d.virt_text[1]
      local key = row .. ":" .. col .. (d.right_gravity and ":r:" or ":l:") .. (chunk[2] or "")
      if want[key] and #chunk[1] == width then
        want[key] = nil
      else
        vim.api.nvim_buf_del_extmark(buf, NS_EDGE, id)
      end
    end
  end
  for key, edge in pairs(want) do
    vim.api.nvim_buf_set_extmark(buf, NS_EDGE, edge[1], edge[2], {
      virt_text = { { (" "):rep(width), edge[3] ~= "" and edge[3] or nil } },
      virt_text_pos = "inline",
      right_gravity = key:find(":r:", 1, true) ~= nil,
    })
  end
end

---@internal
---@param buf integer
---@param row integer
---@return nil
local function draw_line(buf, row)
  local cells = frame.rows[row]
  if not cells or (row >= frame.visual_first and row <= frame.visual_last) then
    return -- a selection has to stay visible
  end
  local line
  for _, cell in ipairs(cells) do
    if cell.item and cell.pad > 0 then
      line = line or vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
      if (cell_of(line, cell.start) or 0) >= frame.leftcol then
        local before = (frame.center and row ~= frame.cursor) and math.floor(cell.pad / 2) or 0
        local text, col = (" "):rep(cell.pad), cell.stop
        if before > 0 then
          col = cell.start
          -- An overlay starts in front of inline text at the same place, so the edge is part of it.
          text = (" "):rep(frame.padding + before) .. line:sub(cell.start + 1, cell.stop) .. (" "):rep(cell.pad - before)
        end
        vim.api.nvim_buf_set_extmark(buf, NS, row, col, {
          ephemeral = true,
          virt_text = { { text, cell.item.hl } },
          virt_text_pos = "overlay",
          priority = frame.priority,
        })
      end
    end
  end
end

---@internal
---@param win integer
---@param buf integer
---@param top integer
---@param bot integer
---@return boolean
local function on_win(win, buf, top, bot)
  local items = registry.all()
  if #items == 0 or not match.eligible(win) then
    return false
  end

  local first = math.max(0, (math.floor(top / BLOCK) - 1) * BLOCK)
  local last = math.min(vim.api.nvim_buf_line_count(buf), (math.floor(bot / BLOCK) + 2) * BLOCK)
  local key = table.concat({ buf, vim.api.nvim_buf_get_changedtick(buf), version, first, last }, ":")
  if not analysed[win] or analysed[win].key ~= key then
    local lines = vim.api.nvim_buf_get_lines(buf, first, last, false)
    local rows = M.analyse(lines, first, buf, items, {
      ignore_case = config.get("match.ignore_case") == true,
      max_len = config.get("cursor.max_line_len"),
    })
    local result = { key = key, rows = rows, padding = 0 }
    -- The edges from before are still there, in most lines at the right place.
    if analysed[win] and analysed[win].buf == buf then
      result.padding = analysed[win].padding
    end
    result.buf = buf
    analysed[win] = result
    vim.schedule(function()
      -- Overtaken by a newer analysis or an edit: the redraw after that one sets them.
      if
        analysed[win] == result
        and vim.api.nvim_buf_is_loaded(buf)
        and key:find("^" .. buf .. ":" .. vim.api.nvim_buf_get_changedtick(buf) .. ":" .. version .. ":")
      then
        place_edges(buf, first, last, lines, rows, items)
        local padding = config.get("columns.padding")
        if result.padding ~= padding then
          -- Another window may have set the edges already, and then nothing above asked for a redraw.
          result.padding = padding
          pcall(vim.api.nvim__redraw, { win = win, valid = false })
        end
      end
    end)
  end

  local visual_first, visual_last = 1, 0
  if win == vim.api.nvim_get_current_win() and vim.api.nvim_get_mode().mode:find("^[vV\22sS\19]") then
    visual_first, visual_last = vim.fn.line("v") - 1, vim.fn.line(".") - 1
    if visual_first > visual_last then
      visual_first, visual_last = visual_last, visual_first
    end
  end
  local info = vim.fn.getwininfo(win)[1]
  frame = {
    rows = analysed[win].rows,
    center = config.get("columns.align") == "center",
    padding = analysed[win].padding,
    priority = config.get("match.priority") + 100,
    cursor = vim.api.nvim_win_get_cursor(win)[1] - 1,
    leftcol = info and info.leftcol or 0,
    visual_first = visual_first,
    visual_last = visual_last,
  }
  return true
end

--- The last cursor line per window, to redraw it when the cursor leaves it.
---@type table<integer, integer>
local cursor_line = {}

---@internal
--- Redraw the line the cursor left and the one it reached: their centering
--- changes, and Neovim does not redraw them by itself without 'cursorline'.
---@return nil
local function on_cursor()
  local win = vim.api.nvim_get_current_win()
  local now, before = vim.fn.line("."), cursor_line[win]
  if now == before then
    return
  end
  cursor_line[win] = now
  local total = vim.api.nvim_buf_line_count(0)
  for _, l in ipairs({ before or now, now }) do
    if l <= total then
      pcall(vim.api.nvim__redraw, { win = win, range = { l - 1, l }, valid = false })
    end
  end
end

---@internal
--- Listen to the cursor only while something is marked and centering is on: with
--- nothing marked this plugin has no handler that runs per cursor movement.
---@return nil
local function sync()
  version = version + 1
  if config.get("columns.enable") ~= true or registry.count() == 0 then
    analysed = {}
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      vim.api.nvim_buf_clear_namespace(buf, NS_EDGE, 0, -1)
    end
  end
  local group = lib.augroup("spotlight_columns")
  cursor_line = {}
  if config.get("columns.enable") ~= true or config.get("columns.align") ~= "center" or registry.count() == 0 then
    return
  end
  lib.autocmd({ "CursorMoved", "CursorMovedI" }, on_cursor, {
    group = group,
    pattern = "*",
    desc = "spotlight: the cursor line shows its words uncentered",
  })
end

local listening = false

--- Start drawing, or stop it when `columns.enable` is false. Idempotent.
---@return nil
function M.setup()
  local on = config.get("columns.enable") == true
  vim.api.nvim_set_decoration_provider(NS, on and {
    on_win = function(_, win, buf, top, bot)
      return on_win(win, buf, top, bot)
    end,
    on_line = function(_, _, buf, row)
      draw_line(buf, row)
    end,
  } or {})
  analysed = {}
  if not listening then
    listening = true
    registry.on_change(sync)
    lib.autocmd("WinClosed", function(args)
      analysed[tonumber(args.match) or 0] = nil
    end, {
      group = lib.augroup("spotlight_columns_windows"),
      pattern = "*",
      desc = "spotlight: forget the columns of a closed window",
    })
  end
  sync()
end

return M
