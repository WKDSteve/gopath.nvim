---@module 'gopath.resolvers.python.import_path'
---@brief Resolve Python import statements under the cursor into module files.
---@description
--- Handles the common Python import forms:
---   • `import foo.bar`                → foo/bar.py or foo/bar/__init__.py
---   • `import foo.bar as b`           → foo/bar.py
---   • `from foo.bar import baz`       → foo/bar.py  (or foo/bar/baz.py if baz is a submodule)
---   • `from . import x` / `from .foo` → relative to the current package
---   • `from ..pkg import y`           → parent-package relative
---
--- With the cursor on a name imported from a package, the module of that name in it (x.py or
--- x/__init__.py) wins over the package's own __init__.py.
---
--- Resolution is rooted at the project root (nearest pyproject.toml / setup.py /
--- setup.cfg / .git) and additionally tried relative to the current file's
--- directory. Standard-library and site-packages modules are intentionally not
--- resolved offline; an LSP handles those when available.

local H = require("gopath.resolvers.common.lang_helper")
local PATH = require("gopath.util.path")

local M = {}

local PY_ROOT_MARKERS = { "pyproject.toml", "setup.py", "setup.cfg", "requirements.txt", ".git" }

---Convert a dotted module name to candidate file paths under `root`.
---@internal
---@param root string  Absolute search root
---@param dotted string  e.g. "foo.bar.baz"
---@return string[] candidates
local function dotted_to_candidates(root, dotted)
  local rel = dotted:gsub("%.", "/")
  return {
    PATH.join(root, rel .. ".py"),
    PATH.join(root, rel, "__init__.py"),
  }
end

---The module `name` of the package in `package_dir`. A name imported from a package may be a module of it; one imported
---from a plain foo.py is not.
---@internal
---@param abs string|nil  File of the module that is imported from
---@param package_dir string
---@param name string|nil  Imported name under the cursor
---@return string|nil
local function submodule(abs, package_dir, name)
  if not name or (abs and vim.fs.basename(abs) ~= "__init__.py") then return nil end
  return H.first_existing(dotted_to_candidates(package_dir, name))
end

---Resolve a relative import like `.foo`, `..bar.baz` against the current package.
---@internal
---@param dots string  Leading dots ("." or ".." …)
---@param tail string|nil  Dotted module after the dots (may be nil/empty)
---@param name string|nil  Imported name under the cursor
---@return string|nil abs
local function resolve_relative(dots, tail, name)
  -- One dot = current package dir; each extra dot climbs one level.
  local dir = H.current_file_dir()
  for _ = 2, #dots do
    dir = vim.fn.fnamemodify(dir, ":h")
  end

  local abs, package_dir
  if tail and tail ~= "" then
    abs = H.first_existing(dotted_to_candidates(dir, tail))
    package_dir = PATH.join(dir, (tail:gsub("%.", "/")))
  else
    -- `from . import x` → the package __init__ itself
    abs = H.first_existing({ PATH.join(dir, "__init__.py") })
    package_dir = dir
  end

  return submodule(abs, package_dir, name) or abs
end

---The name in the list of `from … import a, b as c` that the cursor is on: `b` for each part of `b as c`.
---Reads one line, so a name on a later line of a parenthesised list is not seen.
---@internal
---@param line string
---@param col integer  1-based byte column
---@return string|nil
local function imported_name_at(line, col)
  local _, pos = line:find("^%s*from%s+[%w_%.\128-\255]+%s+import%f[^%w_]")
  if not pos then return nil end
  local stop = (line:find("[#;]", pos + 1) or #line + 1) - 1
  local at = col - pos -- the column within the list behind `import`
  for from, entry, to in line:sub(pos + 1, stop):gmatch("()([^,%(%)]+)()") do
    if at >= from + #entry:match("^%s*") and at < to - #entry:match("%s*$") then
      return entry:match("^%s*([%w_\128-\255]+)")
    end
  end
  return nil
end

---Parse the current line for a Python import.
---@internal
---@param line string
---@return string|nil dotted    Dotted module name (e.g. "foo.bar")
---@return string|nil rel_dots  Leading dots for relative imports, else nil
---@return string|nil imported  First imported name in a `from … import X` form
local function parse_import(line)
  -- Relative: from .foo import x  /  from .. import y
  local dots, tail = line:match("^%s*from%s+(%.+)([%w_%.]*)%s+import")
  if dots then
    local imported = line:match("import%s+([%w_]+)")
    return tail, dots, imported
  end

  -- from foo.bar import baz
  local mod = line:match("^%s*from%s+([%w_%.]+)%s+import")
  if mod then
    local imported = line:match("import%s+([%w_]+)")
    return mod, nil, imported
  end

  -- import foo.bar  /  import foo.bar as b
  mod = line:match("^%s*import%s+([%w_%.]+)")
  if mod then return mod, nil, nil end

  return nil, nil, nil
end

---Resolve `dotted` (and an optional imported submodule name) under `root`.
---@internal
---@param root string
---@param dotted string
---@param imported string|nil
---@param name string|nil  Imported name under the cursor
---@return string|nil abs
local function resolve_under(root, dotted, imported, name)
  -- 1. The module itself: foo/bar.py or foo/bar/__init__.py; of a package the module under the cursor
  local abs = H.first_existing(dotted_to_candidates(root, dotted))
  abs = submodule(abs, PATH.join(root, (dotted:gsub("%.", "/"))), name) or abs
  if abs then return abs end

  -- 2. `from foo.bar import baz` where baz is a submodule: foo/bar/baz.py
  if imported then
    abs = H.first_existing(dotted_to_candidates(root, dotted .. "." .. imported))
    if abs then return abs end
  end

  return nil
end

---@return GopathResult|nil
function M.resolve()
  local line = H.current_line()
  local dotted, rel_dots, imported = parse_import(line)
  if not dotted and not rel_dots then return nil end

  local name = imported_name_at(line, H.cursor_col())
  local abs
  if rel_dots then
    abs = resolve_relative(rel_dots, dotted, name)
  elseif dotted then
    -- `elseif dotted` rather than `else`: the guard above already rules out
    -- "neither", so this is the same branch, said in a way that carries.
    -- Try project root first, then current-file dir as a fallback.
    local root = H.find_root(PY_ROOT_MARKERS) or H.current_file_dir()
    abs = resolve_under(root, dotted, imported, name)
    if not abs then abs = resolve_under(H.current_file_dir(), dotted, imported, name) end
  end

  if not abs then return nil end

  return H.make_result({
    language = "python",
    path = abs,
    exists = true,
    kind = "module",
    confidence = 0.8,
  })
end

return M
