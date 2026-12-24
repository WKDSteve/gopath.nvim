---@module 'gopath.external.helpers.rundll32'
--- The command that opens a file, a folder or an address on Windows without lib.nvim.
---
--- Not `cmd.exe /c start`, which cuts a target at an `&`, and not `explorer.exe`, which cuts a path at a
--- comma when nothing puts quotes around it.

local M = {}

---The program by its full path, so that the search path does not decide which one starts; its bare name
---when the folder of Windows is not known.
---@return string
local function program()
  for _, variable in ipairs({ "SystemRoot", "windir" }) do
    local root = vim.env[variable]
    if root and root:match("^%a:[/\\]") then
      return (root:gsub("/", "\\"):gsub("\\+$", "")) .. "\\System32\\rundll32.exe"
    end
  end
  return "rundll32.exe"
end

---@param target string  A path, or an address with a scheme (two letters at least: one is a drive)
---@return string[] argv
function M.argv(target)
  if target:match("^%a[%w+.-]+:") then
    -- a quote does not survive in the rest of the command line, which rundll32 reads as the address
    target = target:gsub('"', "%%22")
  else
    target = target:gsub("/", "\\"):gsub("([^:\\])\\+$", "%1")
  end
  return { program(), "url.dll,FileProtocolHandler", target }
end

return M
