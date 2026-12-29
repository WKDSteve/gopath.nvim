---@module 'gopath.external.helpers.ask_program'
--- Asks before the system's handler runs a program that is named by the text of a buffer
--- (`lib.nvim.fs.open.ask_program`). Without that module nothing is asked about a path.
---
--- An address of any scheme but http, https and mailto (`ssh:`, `vscode:`, `url:`, ...) starts whatever the system has
--- for it. Without lib.nvim, or with one that hands such an address on without a question, it is refused.

local M = {}

---Whether `path` is an address that has to be asked about. Not a `file:` address (the opener refuses what it cannot
---check), a complete web or mail address, `www.` with a port, or a file that is called that ("note:1.md").
---@param path string
---@return boolean
local function needs_question(path)
  local bare = path:gsub("^[%s%c\"'<]+", ""):lower()
  if not bare:find("^%a[%w+.-]+:") then return false end
  if path:lower():find("^%s*file:") then return false end
  if not path:find("%c") then
    local lower = path:lower()
    if lower:find("^https?://") or lower:find("^mailto:") then return false end
    if lower:find("^www%.[%w._-]+:%d+$") or lower:find("^www%.[%w._-]+:%d+[/?#]") then
      return false
    end
  end
  -- on Windows only a stream of a file can be called that, and the opener reads the address
  local may_be_file = vim.fn.has("win32") == 0
    and not path:find("://", 1, true)
    and not (path .. "/"):find("/../", 1, true)
  return not (may_be_file and vim.uv.fs_stat(path))
end

---@param path string  A path as it is on disk, or an address
---@param open fun(): boolean
---@return boolean|nil ok  what `open` returned; nil while the question is open; false when nobody can be asked, or for
---an address that is refused
function M.before(path, open)
  local warn = require("gopath.util.log").warn
  local ok, ask_program = pcall(require, "lib.nvim.fs.open.ask_program")
  if needs_question(path) then
    local known, is_program = pcall(require, "lib.nvim.fs.open.is_program")
    if not (ok and known and is_program.asks_schemes) then
      warn(
        "Not opened, asking about such an address needs a newer lib.nvim: " .. vim.fn.strtrans(path)
      )
      return false
    end
  end
  if not ok then return open() end
  return ask_program(path, open, warn)
end

return M
