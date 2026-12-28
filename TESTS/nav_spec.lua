-- TESTS/nav_spec.lua
-- Navigation and the two whole-buffer operations (counting, quickfix), including
-- the `nav.scope = "auto"` narrowing that makes `]k` follow the token under the
-- cursor rather than hopping between unrelated spotlights.

local t = require("harness")

local M = {}

function M.run()
  local config = require("spotlight.config")
  local registry = require("spotlight.core.registry")
  local nav = require("spotlight.nav")
  local count = require("spotlight.core.count")

  config.setup({ nav = { center = false } })
  require("spotlight.core.palette").apply()
  registry.clear()

  local bufnr = t.fixture({
    "req=aaa ip=10.0.0.1",
    "req=bbb ip=10.0.0.2",
    "req=aaa ip=10.0.0.3",
    "req=ccc ip=10.0.0.4",
  })

  registry.add({ text = "aaa", kind = "literal" })
  registry.add({ text = "10.0.0.4", kind = "literal" })

  -- ---------- scope = "all" ----------
  config.setup({ nav = { scope = "all", center = false } })
  registry.rebuild()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  t.ok("nav/all: first jump moves", nav.next())
  t.eq("nav/all: lands on the aaa on line 1", vim.api.nvim_win_get_cursor(0)[1], 1)
  t.ok("nav/all: second jump moves", nav.next())
  t.eq("nav/all: crosses to the other spotlight's line", vim.api.nvim_win_get_cursor(0)[1], 3)
  t.ok("nav/all: third jump moves", nav.next())
  t.eq("nav/all: reaches the ip on line 4", vim.api.nvim_win_get_cursor(0)[1], 4)
  t.ok("nav/all: wraps around", nav.next())
  t.eq("nav/all: back to line 1", vim.api.nvim_win_get_cursor(0)[1], 1)

  t.ok("nav/all: backward jump moves", nav.prev())
  t.eq("nav/all: backward wraps to line 4", vim.api.nvim_win_get_cursor(0)[1], 4)

  -- ---------- scope = "auto" ----------
  config.setup({ nav = { scope = "auto", center = false } })
  registry.rebuild()
  t.ok("nav/auto: cursor placed inside the aaa match", t.cursor_on(1, "aaa"))
  local here = nav.under_cursor()
  t.eq("nav/auto: the spotlight under the cursor is identified", here and here.text, "aaa")
  t.ok("nav/auto: jump moves", nav.next())
  t.eq("nav/auto: follows aaa only, skipping line 2 and the ip on line 4", vim.api.nvim_win_get_cursor(0)[1], 3)

  -- ---------- under_cursor sees a "this occurrence only" spotlight ----------
  registry.clear()
  local pin = registry.add_at({ text = "bbb", kind = "literal" }, { buf = bufnr, row1 = 2, col1 = 5 })
  local pin3 = registry.add_at({ text = "aaa", kind = "literal" }, { buf = bufnr, row1 = 3, col1 = 5 })
  ---@param row1 integer
  ---@param col0 integer
  ---@return integer|nil
  local function id_at(row1, col0)
    vim.api.nvim_win_set_cursor(0, { row1, col0 })
    local item = nav.under_cursor()
    return item and item.id
  end
  t.eq("under_cursor/pin: on its first byte", id_at(2, 4), pin.id)
  t.eq("under_cursor/pin: on its last byte", id_at(2, 6), pin.id)
  t.eq("under_cursor/pin: not one byte before", id_at(2, 3), nil)
  t.eq("under_cursor/pin: not one byte after", id_at(2, 7), nil)
  t.eq("under_cursor/pin: not on the same text elsewhere", id_at(1, 5), nil)
  t.eq("under_cursor/pin: its own occurrence only", id_at(3, 5), pin3.id)
  -- `]k` must still get from one such mark to the next: narrowed to the one
  -- under the cursor it would stay there for good.
  vim.api.nvim_win_set_cursor(0, { 2, 4 })
  t.ok("nav/auto: a jump from one pin moves", nav.next())
  t.eq("nav/auto: ...to the next pin", vim.api.nvim_win_get_cursor(0)[1], 3)
  local whole = registry.add({ text = "aaa", kind = "literal" })
  t.eq("under_cursor/pin: a whole-file spotlight on the same text comes first", id_at(3, 5), whole.id)
  local shown = vim.api.nvim_get_current_buf()
  vim.api.nvim_set_current_buf(t.fixture({ "", "req=bbb" }))
  t.eq("under_cursor/pin: not in another buffer", id_at(2, 5), nil)

  -- ---------- a pin of another buffer is no target here ----------
  -- This buffer has the pinned text at the pinned position, but no mark on it.
  registry.remove(whole.id)
  registry.remove(pin3.id)
  for _, all_scopes in ipairs({ false, true }) do
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    local moved, why = nav.next(1, all_scopes)
    t.eq("nav/foreign pin: next does not move", moved, false)
    t.eq("nav/foreign pin: ...and says there is nothing further", why, "no further occurrence")
    t.eq("nav/foreign pin: prev does not move", (nav.prev(1, all_scopes)), false)
    t.eq("nav/foreign pin: the cursor stays", vim.api.nvim_win_get_cursor(0)[1], 1)
  end
  t.eq("goto_first/foreign pin: refused", nav.goto_first(pin), false)
  t.eq("goto_first/foreign pin: the cursor stays", vim.api.nvim_win_get_cursor(0)[1], 1)
  -- A whole-file spotlight crosses buffers, next to such a pin as well.
  local crossing = registry.add({ text = "req", kind = "literal" })
  t.ok("nav/foreign pin: a whole-file spotlight is still found", nav.next())
  t.eq("nav/foreign pin: ...on its line", vim.api.nvim_win_get_cursor(0)[1], 2)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  t.ok("goto_first: a whole-file spotlight made elsewhere is found", nav.goto_first(crossing))
  vim.api.nvim_set_current_buf(shown)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  t.ok("goto_first: a pin in its own buffer is found", nav.goto_first(pin))
  t.eq("goto_first: ...on its line", vim.api.nvim_win_get_cursor(0)[1], 2)
  registry.clear()
  registry.add({ text = "aaa", kind = "literal" })
  registry.add({ text = "10.0.0.4", kind = "literal" })

  -- Off any match, every spotlight is back in scope.
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  t.eq("nav/auto: nothing under the cursor on line 2", nav.under_cursor(), nil)

  -- ---------- backward jump from mid-line ----------
  --
  -- Backward search must see a match left of the cursor on the same line
  -- (the `z` flag would skip it and land on the previous line).
  config.setup({ nav = { scope = "all", center = false, wrap = false } })
  registry.clear()
  registry.add({ text = "aaa", kind = "literal" })
  vim.api.nvim_set_current_buf(t.fixture({ "aaa end", "aaa end" }))
  registry.rebuild()
  vim.api.nvim_win_set_cursor(0, { 2, 4 })
  t.ok("nav/back: mid-line backward jump moves", nav.prev())
  local back = vim.api.nvim_win_get_cursor(0)
  t.eq("nav/back: stays on the same line", back[1], 2)
  t.eq("nav/back: lands on the match left of the cursor", back[2], 0)
  vim.api.nvim_set_current_buf(bufnr)
  registry.clear()
  registry.add({ text = "aaa", kind = "literal" })
  registry.add({ text = "10.0.0.4", kind = "literal" })

  -- ---------- goto_first starts at the top of the buffer ----------
  registry.clear()
  local shown_before = vim.api.nvim_get_current_buf()
  local first_buf = t.fixture({ "foo a", "x", "foo ä foo", "y", "foo" })
  local foo = registry.add({ text = "foo", kind = "literal" })
  local single = registry.add_at({ text = "foo", kind = "literal" }, { buf = first_buf, row1 = 3, col1 = 8 })
  local absent = registry.add({ text = "absent", kind = "literal" })
  ---@return string
  local function at()
    return table.concat(vim.api.nvim_win_get_cursor(0), ":")
  end
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  t.ok("goto_first: already on it is found as well", nav.goto_first(foo))
  t.eq("goto_first: ...without moving on", at(), "1:0")
  for _, from in ipairs({ { 1, 4 }, { 2, 0 }, { 3, 7 }, { 5, 0 } }) do
    local label = ("goto_first from %d:%d"):format(from[1], from[2])
    vim.api.nvim_win_set_cursor(0, from)
    vim.cmd("clearjumps")
    t.ok(label .. ": found", nav.goto_first(foo))
    t.eq(label .. ": the first occurrence of all", at(), "1:0")
    local jumps = vim.fn.getjumplist()[1]
    -- The jumplist holds lines: a jump within one leaves no entry of its own.
    t.eq(label .. ": the start is in the jumplist", jumps[1] and jumps[1].lnum, from[1] ~= 1 and from[1] or nil)
    vim.cmd("normal! ``")
    t.eq(label .. ": which leads back", at(), table.concat(from, ":"))

    t.ok(label .. ": a toggle_here spotlight is found", nav.goto_first(single))
    t.eq(label .. ": at its own place, not the first with that text", at(), "3:7")
  end
  -- A miss changes nothing.
  vim.api.nvim_win_set_cursor(0, { 3, 7 })
  vim.cmd("clearjumps")
  t.eq("goto_first: no occurrence", nav.goto_first(absent), false)
  t.eq("goto_first: ...and the cursor stays", at(), "3:7")
  t.eq("goto_first: ...with nothing in the jumplist", #vim.fn.getjumplist()[1], 0)
  vim.api.nvim_set_current_buf(shown_before)
  registry.clear()
  registry.add({ text = "aaa", kind = "literal" })
  registry.add({ text = "10.0.0.4", kind = "literal" })

  -- ---------- all_scopes forces the session-wide search ----------
  --
  -- `auto` narrowing is right until the moment you want the opposite, and the
  -- only way out used to be editing `nav.scope` and reloading. `!` on
  -- `:Spotlight next`/`prev` passes this through.
  --
  -- The registry holds `aaa` (lines 1 and 3) and `10.0.0.4` (line 4), so the
  -- two modes only differ when standing on the LAST `aaa`: narrowed, the next
  -- hit wraps back to line 1; unnarrowed, it is the `10.0.0.4` on line 4.
  -- From line 1 both would land on line 3, which would have proved nothing.
  config.setup({ nav = { scope = "auto", center = false } })
  registry.rebuild()

  t.ok("nav/all_scopes: cursor on the last aaa", t.cursor_on(3, "aaa"))
  t.ok("nav/all_scopes: narrowed jump moves", nav.next())
  t.eq("nav/all_scopes: narrowed wraps back to the first aaa", vim.api.nvim_win_get_cursor(0)[1], 1)

  t.ok("nav/all_scopes: cursor on the last aaa again", t.cursor_on(3, "aaa"))
  t.ok("nav/all_scopes: unnarrowed jump moves", nav.next(1, true))
  t.eq("nav/all_scopes: unnarrowed reaches the other spotlight on line 4", vim.api.nvim_win_get_cursor(0)[1], 4)

  -- Per call, not a mode: the very next plain jump narrows again.
  t.ok("nav/all_scopes: cursor on the last aaa once more", t.cursor_on(3, "aaa"))
  t.ok("nav/all_scopes: plain jump again", nav.next())
  t.eq("nav/all_scopes: ...and it is narrowed once more", vim.api.nvim_win_get_cursor(0)[1], 1)

  -- ---------- no wrap ----------
  config.setup({ nav = { scope = "all", wrap = false, center = false } })
  registry.rebuild()
  vim.api.nvim_win_set_cursor(0, { 4, 20 })
  t.eq("nav: wrap = false stops at the end of the buffer", nav.next(), false)
  config.setup({ nav = { center = false } })
  registry.rebuild()

  -- ---------- counting ----------
  local aaa = assert(registry.find_by_text("aaa"), "aaa was registered above")
  t.eq("count: two occurrences of aaa", count.count(bufnr, aaa, 200000), 2)
  t.eq("count: above count_max_lines returns nil, not zero", count.count(bufnr, aaa, 2), nil)

  -- Two matches on one line are both counted (the inner loop, not just the
  -- first match per line).
  local twice = t.fixture({ "aaa and aaa again" })
  t.eq("count: both matches on a single line are counted", count.count(twice, aaa, 200000), 2)

  -- ---------- quickfix ----------
  vim.api.nvim_set_current_buf(bufnr)
  local qf = require("spotlight.qf")
  local found = qf.fill(aaa)
  t.eq("qf: one entry per matching line", found, 2)
  local list = vim.fn.getqflist()
  t.eq("qf: quickfix list filled", #list, 2)
  t.eq("qf: first entry is line 1", list[1].lnum, 1)
  t.eq("qf: second entry is line 3", list[2].lnum, 3)

  -- `quickfix.open` hands focus back to the source window, so a second call
  -- still filters the log rather than the quickfix list it just produced.
  t.eq("qf: focus returned to the source buffer after copen", vim.api.nvim_get_current_buf(), bufnr)
  found = qf.fill(nil)
  t.eq("qf: all spotlights together reach three lines", found, 3)

  -- Run from inside the quickfix window it is refused outright, rather than
  -- filtering the list into itself.
  vim.cmd("copen")
  local refused, refuse_err = qf.fill(nil)
  t.eq("qf: refused from inside the quickfix window", refused, 0)
  t.contains("qf: says why it refused", refuse_err, "not from the quickfix window")
  vim.cmd("cclose")
  vim.api.nvim_set_current_buf(bufnr)

  -- A line hit by two spotlights is still reported once: the question is
  -- "which lines", not "which highlights".
  registry.clear()
  registry.add({ text = "aaa", kind = "literal" })
  registry.add({ text = "10.0.0.1", kind = "literal" })
  vim.api.nvim_set_current_buf(bufnr)
  t.eq("qf: a doubly-matched line appears once", qf.fill(nil), 2)

  registry.clear()
  t.eq("qf: no spotlights reports nothing found", qf.fill(nil), 0)
  vim.fn.setqflist({}, "r")

  -- ---------- nav.wrap does not depend on 'wrapscan' ----------
  t.fixture({ "foo", "x" })
  registry.add({ text = "foo", kind = "literal" })
  config.setup({ nav = { scope = "all", center = false, wrap = true } })
  local wrapscan = vim.o.wrapscan
  vim.o.wrapscan = false
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  local wrapped = nav.next()
  local landed = vim.api.nvim_win_get_cursor(0)[1]
  vim.o.wrapscan = wrapscan
  t.ok("nav/nowrapscan: nav.wrap still wraps", wrapped)
  t.eq("nav/nowrapscan: lands on line 1", landed, 1)
  registry.clear()
  config.setup()
end

return M
