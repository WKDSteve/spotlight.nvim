---@module 'spotlight.util.path'
---@brief Project-root-relative file keys, used to scope persistence exceptions.
---@description
--- A persistence exception is recorded against the *file path relative to the
--- project root*, not the buffer number: a buffer number is gone the moment the
--- file is closed, and the point of the exception is that it survives
--- reopening the same file.
---
--- Cross-platform: paths are normalized to forward slashes and compared
--- case-insensitively on Windows, where `C:\Repos\x` and `c:\repos\x` are the
--- same file and would otherwise be two different exception keys. A key keeps the
--- case it was made with; whoever compares two of them does it through `M.fold`.

local lib = require("spotlight.util.lib")

local M = {}

---@internal
--- Whether the current platform has case-insensitive, backslash-separated paths.
---@return boolean
local function is_windows()
  local cross = lib.try_require("lib.nvim.cross.platform.is_windows")
  if type(cross) == "function" then
    local ok, yes = pcall(cross)
    if ok then
      return yes == true
    end
  end
  return vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
end

---@internal
--- Normalize a path to forward slashes with no trailing slash.
---@param p string
---@return string
local function slashes(p)
  p = (p:gsub("\\", "/"))
  return (p:gsub("/+$", ""))
end

--- `key` in the form in which two keys of the same file are equal: lowercased on
--- Windows, unchanged everywhere else. For comparing only, never for showing or
--- storing. `tolower()` rather than `string.lower`, which leaves umlauts alone.
---@param key string
---@return string
function M.fold(key)
  if not is_windows() then
    return key
  end
  -- A hand-edited state file can hold a NUL, which `tolower()` raises on.
  return key:find("\0", 1, true) and key:lower() or vim.fn.tolower(key)
end

--- The project root for the current working directory: the git root when there
--- is one, else the cwd. Resolved through `lib.nvim.store.project`, which is the
--- same resolution the store itself uses — so an exception key and the store
--- bucket it lives in can never disagree about what "the project" is.
---@return string
function M.root()
  local store = lib.try_require("lib.nvim.store.project")
  if store and type(store.root) == "function" then
    local ok, root = pcall(store.root)
    if ok and type(root) == "string" and root ~= "" then
      return slashes(root)
    end
  end
  return slashes(vim.fn.getcwd())
end

--- Project-relative key for `bufnr`'s file, or nil for a buffer with no file on
--- disk (a scratch buffer, a terminal, the quickfix window). Callers treat nil
--- as "no exception can apply here", which is the correct answer: there is no
--- stable identity to hang one on.
---@param bufnr integer|nil # Defaults to the current buffer.
---@return string|nil
function M.buffer_key(bufnr)
  bufnr = bufnr or 0
  local ok, name = pcall(vim.api.nvim_buf_get_name, bufnr)
  if not ok or type(name) ~= "string" or name == "" then
    return nil
  end
  local bt = vim.bo[bufnr].buftype
  if bt ~= "" and bt ~= "acwrite" then
    return nil
  end

  local abs = slashes(vim.fn.fnamemodify(name, ":p"))
  local root = M.root()
  if root ~= "" then
    -- Cut by characters: the two cases of a letter may differ in bytes.
    local n = vim.fn.strchars(root)
    if M.fold(vim.fn.strcharpart(abs, 0, n + 1)) == M.fold(root .. "/") then
      return vim.fn.strcharpart(abs, n + 1)
    end
  end
  -- Outside the project: keep the absolute path. The exception still works for
  -- this file, it simply is not portable to another checkout — which matches
  -- reality, since the file is not part of the checkout either.
  return abs
end

--- The absolute, slash-normalized path an `origin` (as `buffer_key` produced
--- and `export()` reports it) points at: the project root joined with a
--- relative origin, or the absolute origin itself. Pure string work: the file
--- need not exist. nil for anything that is not a non-empty string.
---@param origin any
---@return string|nil
function M.origin_path(origin)
  if type(origin) ~= "string" or origin == "" then
    return nil
  end
  local p = slashes(origin)
  if p == "" then
    return nil
  end
  if p:sub(1, 1) == "/" or p:match("^%a:/") or p:match("^%a:$") then
    return p
  end
  return slashes(M.root()) .. "/" .. p
end

return M
