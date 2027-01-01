---@module 'spotlight.columns'
---@brief Spotlights in aligned text fill their whole column.
---@description
--- In a log or a table the words of one column differ in length, so their
--- colored blocks end at different places:
---
---   INFO  worker-7 start          [INFO ] [worker-7] start
---   ERROR cache    flush    ->    [ERROR] [ cache  ] flush
---
--- This module paints the padding of such a cell in the spotlight's color and,
--- with `columns.align = "center"`, shows the word centered in it. It only
--- draws: the buffer, the pattern, the counts and the navigation stay as they
--- are.
---
--- A word is a column cell when it is followed by two or more spaces and a
--- neighboring line starts a word at both edges of the cell. Without that second
--- condition two stray spaces in a sentence would count as a column.
---
--- Drawing happens in a decoration provider, so the cost is per *visible* line
--- and nothing has to be invalidated when the text changes -- the same bargain
--- `spotlight.core.match` makes. The line of the cursor is the exception to the
--- centering: there the word stands where it really is, otherwise the cursor
--- would sit next to the character it is on.

local config = require("spotlight.config")
local lib = require("spotlight.util.lib")
local match = require("spotlight.core.match")
local registry = require("spotlight.core.registry")

local M = {}

local NS = vim.api.nvim_create_namespace("spotlight_columns")

--- State of the window being drawn, set by `on_win` for the `on_line` calls after it.
---@class Spotlight.ColumnsFrame
---@field items Spotlight.Item[]
---@field center boolean
---@field ignore_case boolean
---@field max_len integer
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
--- Whether a word starts at display column `cell` of `line`.
---@param line string
---@param cell integer
---@return boolean
local function starts_at(line, cell)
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
      return false
    end
  end
  if line:sub(1, byte):find("\t", 1, true) then
    return false
  end
  return line:find("^%S", byte + 1) ~= nil and (byte == 0 or line:sub(byte, byte) == " ")
end

--- The end of a column cell.
---@class Spotlight.ColumnGap
---@field stop integer # Byte length of the line up to the end of the word.
---@field pad integer  # Spaces behind the word that belong to its cell.
---@field next integer # 0-based byte where the next column starts.

--- The column cells of `line` that could hold a marked word: every run of two
--- or more spaces between two words ends one.
---@param line string
---@return Spotlight.ColumnGap[]
function M.gaps(line)
  local out, init = {}, 1
  while true do
    local first, last = line:find("   *%f[^ ]", init)
    if not first or last >= #line then
      return out
    end
    if first > 1 and line:sub(last + 1, last + 1) ~= "\t" then
      out[#out + 1] = { stop = first - 1, pad = last - first, next = last }
    end
    init = last + 1
  end
end

--- Whether the word from byte `start` (0-based) up to the column at byte `next`
--- stands in a column that a neighboring line has as well.
---@param line string
---@param start integer
---@param next_start integer
---@param neighbors string[]
---@return boolean
function M.is_column(line, start, next_start, neighbors)
  local left, right = cell_of(line, start), cell_of(line, next_start)
  if not left or not right then
    return false
  end
  for _, other in ipairs(neighbors) do
    if starts_at(other, left) and starts_at(other, right) then
      return true
    end
  end
  return false
end

---@internal
--- The spotlight whose word ends at `gap`, and where that word starts.
---@param line string
---@param gap { stop: integer }
---@param buf integer
---@param row integer
---@return Spotlight.Item|nil
---@return integer start
local function item_at(line, gap, buf, row)
  -- Backwards: of two spotlights on one word the later one is on top.
  for i = #frame.items, 1, -1 do
    local item = frame.items[i]
    local start = gap.stop - #item.text
    if not item.line and start >= 0 and (start == 0 or line:sub(start, start) == " ") then
      local word = line:sub(start + 1, gap.stop)
      local same = word == item.text or (frame.ignore_case and vim.fn.tolower(word) == vim.fn.tolower(item.text))
      if same and item.scope == "buffer" then
        same = item.buf == buf and item.row1 == row + 1 and item.col1 == start + 1
      end
      if same then
        return item, start
      end
    end
  end
  return nil, 0
end

---@internal
---@param buf integer
---@param row integer
---@return nil
local function draw_line(buf, row)
  if row >= frame.visual_first and row <= frame.visual_last then
    return -- the selection has to stay visible
  end
  local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
  if not line or #line > frame.max_len then
    return
  end
  local neighbors
  for _, gap in ipairs(M.gaps(line)) do
    local item, start = item_at(line, gap, buf, row)
    if item then
      if not neighbors then
        neighbors = {}
        for _, r in ipairs({ row - 1, row + 1 }) do
          local other = r >= 0 and vim.api.nvim_buf_get_lines(buf, r, r + 1, false)[1]
          if other and #other <= frame.max_len then
            neighbors[#neighbors + 1] = other
          end
        end
      end
      if (cell_of(line, start) or 0) >= frame.leftcol and M.is_column(line, start, gap.next, neighbors) then
        local before = (frame.center and row ~= frame.cursor) and math.floor(gap.pad / 2) or 0
        local text, col = (" "):rep(gap.pad), gap.stop
        if before > 0 then
          col = start
          text = (" "):rep(before) .. line:sub(start + 1, gap.stop) .. (" "):rep(gap.pad - before)
        end
        vim.api.nvim_buf_set_extmark(buf, NS, row, col, {
          ephemeral = true,
          virt_text = { { text, item.hl } },
          virt_text_pos = "overlay",
          priority = config.get("match.priority") + 100,
        })
      end
    end
  end
end

---@internal
---@param win integer
---@return boolean
local function on_win(win)
  local items = registry.all()
  if #items == 0 or config.get("columns.enable") ~= true or not match.eligible(win) then
    return false
  end
  local first, last = 1, 0
  if win == vim.api.nvim_get_current_win() and vim.api.nvim_get_mode().mode:find("^[vV\22sS\19]") then
    first, last = vim.fn.line("v") - 1, vim.fn.line(".") - 1
    if first > last then
      first, last = last, first
    end
  end
  local info = vim.fn.getwininfo(win)[1]
  frame = {
    items = items,
    center = config.get("columns.align") == "center",
    ignore_case = config.get("match.ignore_case") == true,
    max_len = config.get("cursor.max_line_len"),
    cursor = vim.api.nvim_win_get_cursor(win)[1] - 1,
    leftcol = info and info.leftcol or 0,
    visual_first = first,
    visual_last = last,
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
local function sync_cursor()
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
    on_win = function(_, win)
      return on_win(win)
    end,
    on_line = function(_, _, buf, row)
      draw_line(buf, row)
    end,
  } or {})
  if not listening then
    listening = true
    registry.on_change(sync_cursor)
  end
  sync_cursor()
end

return M
