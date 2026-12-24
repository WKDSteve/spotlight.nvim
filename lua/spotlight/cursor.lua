---@module 'spotlight.cursor'
---@brief Resolves what the user actually pointed at.
---@description
--- `<cword>` is the obvious answer and the wrong one for logs. It splits on
--- 'iskeyword', so `550e8400-e29b-41d4-a716-446655440000` is five separate
--- words, `192.168.1.1` is four, `0x1f4a` is two, and
--- `2026-07-27T14:03:11.482Z` is a fistful — the tokens worth tracking are
--- precisely the ones it cannot see.
---
--- So instead: a configurable list of Lua patterns in priority order, searched
--- across the whole cursor line, and the first pattern with a match that *spans
--- the cursor column* wins. Ordering matters and is the user's to control —
--- IPv4 before number, timestamp before clock time — because a broad pattern
--- placed early would otherwise shadow every specific one after it. `<cword>` is
--- kept as the last resort for plain identifiers.
---
--- A visual selection bypasses all of this: the user has already said exactly
--- what they mean, so the selected bytes are taken literally.

require("spotlight.@types")

local config = require("spotlight.config")
local lib = require("spotlight.util.lib")

local M = {}

---@internal
--- Find the first match of Lua pattern `pat` in `line` that contains byte
--- column `col0` (0-based). Iterates every match rather than stopping at the
--- first, since the cursor can sit on the third IP in a line. Returns the
--- match's own 1-based start column alongside the text, so a caller building a
--- position-pinned spotlight (`spotlight.core.pattern.build_at`) does not have
--- to re-scan the line to find where the match actually started.
---@param line string
---@param col0 integer
---@param pat string
---@return string|nil text, integer|nil start_col1
local function match_spanning(line, col0, pat)
  local init = 1
  while init <= #line + 1 do
    local ok, s, e = pcall(string.find, line, pat, init)
    if not ok or not s then
      return nil
    end
    -- `s`/`e` are 1-based inclusive; `col0` is 0-based. The cursor is inside
    -- the match when s <= col0 + 1 <= e.
    if s <= col0 + 1 and col0 + 1 <= e then
      return line:sub(s, e), s
    end
    -- Advance past this match; +1 guards against a zero-width match looping.
    init = (e >= s) and (e + 1) or (s + 1)
  end
  return nil
end

---@internal
--- Find the 1-based start column of the first plain (non-pattern) occurrence
--- of `needle` in `line` that contains byte column `col0` (0-based). Used for
--- `<cword>`, which comes back as text only — its own position still has to be
--- located to pin a "this occurrence only" spotlight. Plain substring search,
--- not a Lua pattern: no escaping to get right, no backtracking to worry
--- about, unlike `match_spanning`.
---@param line string
---@param col0 integer
---@param needle string
---@return integer|nil start_col1
local function plain_spanning(line, col0, needle)
  if needle == "" then
    return nil
  end
  local init = 1
  while true do
    local s, e = line:find(needle, init, true)
    if not s then
      return nil
    end
    if s <= col0 + 1 and col0 + 1 <= e then
      return s
    end
    init = e + 1
  end
end

---@internal
--- Classify `text` by its own shape, not by which resolver branch produced it.
---
--- Doing it this way is what keeps `match.word_boundaries` meaningful. Deriving
--- the kind from the branch would tie it to pattern *ordering*: the broad
--- `[%w_%-]+` entry near the end of the default list matches almost every plain
--- identifier, so `<cword>` would practically never be reached and the `word`
--- kind — the only thing boundaries apply to — would be unreachable config.
---
--- Shape answers it exactly instead. A token made only of word characters can
--- carry `\<`/`\>` and wants them (`error` must not light up inside `errors`).
--- Anything else cannot: `\<192.168.1.1\>` matches nothing, because `\<` asserts
--- a word start and `1` after `.` is not one.
---@param text string
---@return Spotlight.TokenKind
local function kind_of(text)
  return text:match("^[%w_]+$") and "word" or "literal"
end

---@internal
--- `line` with every non-ASCII *letter* replaced by as many `z` as it has bytes,
--- so the byte columns stay the same.
---
--- Lua's `%w` is ASCII-only: over the raw line the generic patterns see `Gr` and
--- `e` in `Größe`, and `\<e\>` matches nothing there, because for Vim the word
--- goes on. In the masked line such a letter is an ordinary one. `z`, because it
--- is no hex digit: an umlaut must not extend a UUID or a hex blob.
---
--- "Letter" is what `\<`/`\>` go by, too (`charclass()` 2, the class of `a`).
--- Punctuation, emoji and CJK have classes of their own and stay as they are:
--- Vim does see a word boundary between `error` and `日本語`.
---@param line string
---@return string
local function mask_letters(line)
  if not line:find("[\128-\255]") then
    return line
  end
  return (
    line:gsub("[\194-\244][\128-\191]+", function(char)
      return vim.fn.charclass(char) == 2 and ("z"):rep(#char) or nil
    end)
  )
end

---@internal
--- Whether `text` at byte `col1` of `line` is only a piece of a longer word, as
--- `%-?%d+` finds in `abc10`, `10ms` or `5µs`. Such a piece gets word boundaries
--- that cannot match, and one that ends inside a non-ASCII letter (`%w%w%w` counts
--- bytes) cannot match at all, so a later, broader pattern or `<cword>` has to
--- answer.
---
--- Asked for word-shaped texts and signed numbers only. An IP or a timestamp
--- glued to something else (`10.0.0.1_eth0`) is found as it is, and is what the
--- specific patterns are there to pick out.
---@param masked string # The line from `mask_letters`.
---@param line string
---@param text string
---@param col1 integer
---@return boolean
local function is_fragment(masked, line, text, col1)
  local after = col1 + #text
  local function inside_letter(col)
    return masked:sub(col, col) == "z" and line:sub(col, col):find("[\128-\191]") ~= nil
  end
  if inside_letter(col1) or inside_letter(after) then
    return true
  end
  local function word_char(col)
    return masked:sub(col, col):find("[%w_]") ~= nil
  end
  if kind_of(text) == "word" then
    return word_char(col1 - 1) or word_char(after)
  end
  return text:find("^%-%d+$") ~= nil and word_char(after)
end

--- Resolve the token under the cursor in normal mode.
---
--- The second return value is the token's own position (1-based line/column,
--- as `\%l`/`\%c` in `core.pattern.build_at` want them) — nil whenever the
--- first return value is, and always present alongside a non-nil token. Every
--- existing caller took one return value before this was added and keeps
--- working unchanged; only `spotlight.M.toggle_here` reads the second.
---@param bufnr integer|nil # Defaults to the current buffer.
---@return Spotlight.Token|nil token, Spotlight.Pos|nil pos
function M.token(bufnr)
  bufnr = bufnr or 0
  local win = vim.api.nvim_get_current_win()
  local ok, pos = pcall(vim.api.nvim_win_get_cursor, win)
  if not ok then
    return nil
  end
  local row0, col0 = pos[1] - 1, pos[2]
  local line = vim.api.nvim_buf_get_lines(bufnr, row0, row0 + 1, false)[1]
  if not line or line == "" then
    return nil
  end

  local opts = config.get("cursor")

  -- Bail out of the pattern scan on a pathological line before doing any of it.
  -- The scan is O(line) per pattern and a user-supplied Lua pattern may
  -- backtrack; a minified single-line JSON log makes that product large enough
  -- to hang the editor on a keypress. `<cword>` is bounded by the token rather
  -- than the line, so it still answers usefully here.
  if #line > opts.max_line_len then
    lib.debug("cursor: line over cursor.max_line_len, skipping the pattern scan", {
      len = #line,
      limit = opts.max_line_len,
    })
    -- pcall, because `expand("<cword>")` does not return "" when there is no
    -- word under the cursor -- it raises E348. The guard below reads as if it
    -- did, and on a line past `max_line_len` with the cursor on whitespace
    -- that error escaped the keymap callback as a bare "E348: No string under
    -- cursor", with nothing pointing at this plugin.
    local got, cword = pcall(vim.fn.expand, "<cword>")
    if not got then
      cword = ""
    end
    if opts.fallback_cword and type(cword) == "string" and cword ~= "" then
      local col1 = plain_spanning(line, col0, cword)
      if not col1 then
        return nil
      end
      return { text = cword, kind = kind_of(cword) }, { row1 = row0 + 1, col1 = col1 }
    end
    return nil
  end

  local masked = mask_letters(line)
  for i, pat in ipairs(opts.patterns) do
    -- A pattern that spells out non-ASCII bytes itself is meant for the raw line.
    local text, col1 = match_spanning(pat:find("[\128-\255]") and line or masked, col0, pat)
    if text and text ~= "" then
      text = line:sub(col1, col1 + #text - 1)
    end
    if text and text ~= "" and not is_fragment(masked, line, text, col1) then
      -- Which pattern won is the single most useful debug fact here: a
      -- surprising token almost always means a broader pattern sits ahead of
      -- the specific one the user expected.
      lib.debug("cursor: resolved by pattern", { index = i, pattern = pat, text = text, kind = kind_of(text) })
      return { text = text, kind = kind_of(text) }, { row1 = row0 + 1, col1 = col1 }
    end
  end

  if opts.fallback_cword then
    -- Same pcall as the long-line path above, and this is the one that gets
    -- hit in ordinary use: no pattern matched, the cursor sits on whitespace
    -- or an empty line, and `expand("<cword>")` raises E348 instead of
    -- returning "". Nothing here caught it, so the error surfaced from
    -- whichever keymap called `cursor.token()` -- naming Vim, not spotlight.
    local got, cword = pcall(vim.fn.expand, "<cword>")
    if not got then
      cword = ""
    end
    if type(cword) == "string" and cword ~= "" then
      lib.debug("cursor: no pattern matched, fell back to <cword>", { text = cword, kind = kind_of(cword) })
      local col1 = plain_spanning(line, col0, cword)
      if not col1 then
        return nil
      end
      return { text = cword, kind = kind_of(cword) }, { row1 = row0 + 1, col1 = col1 }
    end
  end
  lib.debug("cursor: nothing resolved", { col = col0, patterns_tried = #opts.patterns })
  return nil
end

--- The text a charwise selection between two byte columns covers, both 1-based
--- and in either order, as `col("v")`/`col(".")` or the `'<`/`'>` marks give
--- them. Such a column is the *first* byte of its character, so the end is
--- extended over that whole character, composing marks included: half a
--- codepoint is a pattern that can never match.
---
--- With 'selection' set to "exclusive" the character at the end column is not
--- part of the selection -- unless both ends are the same: Vim then still
--- operates on that one character.
---
--- A column past the line's last byte (`v$`, or `MAXCOL`) ends at the line's end.
---@param line string
---@param c1 integer
---@param c2 integer
---@return string text, integer start_col1
function M.span(line, c1, c2)
  local scol, ecol = math.min(c1, c2), math.max(c1, c2)
  local last
  if vim.o.selection == "exclusive" and scol ~= ecol then
    last = ecol - 1
  else
    last = ecol + #vim.fn.strpart(line, ecol - 1, 1, true) - 1
  end
  return line:sub(scol, last), scol
end

--- Resolve the current visual selection as a literal token.
---
--- Must run while Visual mode is still active — `'<`/`'>` are only written when
--- the mode ends, so the live `v`/`.` positions are the reliable source
--- mid-selection. Multi-line selections are refused rather than joined: a
--- pattern containing a newline cannot match anything `matchadd()` sees, so
--- silently accepting one would produce a spotlight that highlights nothing.
---
--- The third return value is the selection's own position, on the same terms
--- as `M.token`'s second — present alongside a non-nil token, nil otherwise.
---@return Spotlight.Token|nil token, string|nil err, Spotlight.Pos|nil pos
function M.selection()
  local mode = vim.fn.mode()
  if mode ~= "v" and mode ~= "V" and mode ~= "\22" then
    return nil, "not in visual mode"
  end

  local row_v, col_v = vim.fn.line("v"), vim.fn.col("v")
  local row_c, col_c = vim.fn.line("."), vim.fn.col(".")
  if row_v ~= row_c then
    return nil, "select within a single line to spotlight it"
  end
  if mode == "V" then
    return nil, "select characters, not whole lines, to spotlight them"
  end

  local line = vim.api.nvim_buf_get_lines(0, row_c - 1, row_c, false)[1] or ""
  local text, scol = M.span(line, col_v, col_c)
  if text == "" then
    return nil, "empty selection"
  end
  -- Checked here as well as in the registry, so the message names the actual
  -- cause: a `v$` on a minified single-line file selects the whole file, and
  -- "selection is 4.2 MB" is a more useful answer than a generic refusal.
  local max_len = config.get("match.max_text_len")
  if #text > max_len then
    return nil, ("selection is %d bytes, over the %d-byte limit (match.max_text_len)"):format(#text, max_len)
  end
  -- Always literal, never shape-classified like `M.token`: selecting `err` out
  -- of `error` is an explicit request to match that substring, and adding word
  -- boundaries would turn it into a spotlight that highlights nothing.
  return { text = text, kind = "literal" }, nil, { row1 = row_c, col1 = scol }
end

return M
