---@module 'gopath.util.share'
---@brief Paths on another computer, and who may look at them.
---@description
--- On Windows a look at `\\server\x` or `//server/x` connects to that computer: the editor waits for it (up to twenty
--- seconds for one that is gone), and the account's credentials are offered to it. So text under the cursor is only
--- followed there when the user asked for exactly that with a key or a command (`gF`, `gM`, `gT`, ...). A caller that
--- merely looks (a right-click menu, a hover, a view of a log) resolves inside `M.looking`, where the resolvers leave
--- such a path alone. The same on every system: the texts travel, and one rule can be tested everywhere.
---
--- A path the user configured (a root, a `$VAR`, the folder of the buffer) is not judged here.

local M = {}

local looking = false

---Run `fn` with the flag at `value`. An error of `fn` passes through.
---@generic T
---@param value boolean
---@param fn fun(): T
---@return T
local function with(value, fn)
  local before = looking
  looking = value
  local out = { pcall(fn) }
  looking = before
  if not out[1] then error(out[2], 0) end
  return unpack(out, 2, table.maxn(out))
end

---Run `fn` as a look only: no path on another computer is touched meanwhile.
---The flag ends with `fn`: work that goes on later must not touch a path from the text.
---@generic T
---@param fn fun(): T
---@return T
function M.looking(fn)
  return with(true, fn)
end

---Run `fn`, which waits with the event loop running: what runs there meanwhile (a jump of the user that waited for the
---index) is not part of the look.
---@generic T
---@param fn fun(): T
---@return T
function M.waiting(fn)
  return with(false, fn)
end

local MODULE = "lib.nvim.fs.foreign_host"

---@type fun(path: string): string|nil
local lib_host

---What a lib.nvim without the module leaves: a path that is plainly on this computer is, any other one is not looked at.
---@param path string
---@return string|nil
local function careful(path)
  local scheme = path:match("^(%a[%w+.-]*):")
  if scheme then return scheme:lower() == "file" and "" or nil end
  local rooted = path:find("^[/\\]") and path ~= "/"
  return rooted and not path:find("^/[^/\\?]") and "" or nil
end

---Whether `path` is on another computer, by the rule of lib.nvim (`lib.nvim.fs.foreign_host`): `//server/x`,
---`\\server\x`, `file://server/x`, `\\?\UNC\server\x`, and any device path that can lead there.
---Slashes with white space behind them are no path but a comment: the texts come from lines of a buffer.
---@param path string
---@return boolean
function M.is(path)
  if path:gsub("\\", "/"):gsub("^[Ff][Ii][Ll][Ee]:", ""):find("^//+%s") then return false end
  if not lib_host then
    local ok, found = pcall(require, MODULE)
    lib_host = ok and type(found) == "function" and found or nil
    if not lib_host then
      lib_host = careful
      vim.schedule(function()
        require("gopath.util.log").warn(
          ("lib.nvim is too old, it has no %s: until it is updated, a menu or a hover looks at no path that may be on another computer"):format(
            MODULE
          )
        )
      end)
    end
  end
  return lib_host(path) ~= nil
end

---Whether `path` must not be touched now: it is on another computer and the caller only looks.
---@param path string
---@return boolean
function M.refused(path)
  return looking and M.is(path)
end

---What closes a text that one of these opens.
local CLOSING =
  { ['"'] = '"', ["'"] = "'", ["`"] = "`", ["<"] = ">", ["("] = ")", ["["] = "]", ["{"] = "}" }

---The path on another computer the cursor is on, as the line has it, when the caller only looks. A share has to follow
---the computer (`//server/x`): one word behind two slashes is a comment (`//TODO`) or a division.
---@param line string
---@param col integer 1-based
---@return string|nil path without the signs around it
function M.at(line, col)
  if not looking then return nil end
  local init = 1
  while true do
    local from = line:find("[/\\][/\\]", init)
    if not from then return nil end
    local before = line:sub(1, from - 1)
    local scheme = before:match("[Ff][Ii][Ll][Ee]:$")
    local start = scheme and from - #scheme or from
    local lead = line:sub(start - 1, start - 1)
    local close = CLOSING[lead]
    local stop = close and line:find(close, from, true)
      or line:find("[%s\"'`<>|]", from)
      or (#line + 1)
    if stop <= from then stop = #line + 1 end
    local text = line:sub(start, stop - 1)
    -- inside a word it is a doubled separator (`src//x`, `C:\\x`), or the rest of a URL
    local own = lead == "" or lead:match("[%s\"'`<%(%[{=,;|]") ~= nil
    if own and M.is(text) and text:gsub("\\", "/"):match("//+[^/%s]+/+[^/%s]") then
      local first, last = start - (close and 1 or 0), stop - (close and 0 or 1)
      if col >= first and col <= last then return (text:gsub("[%.,;:]+$", "")) end
    end
    init = math.max(stop, from + 2)
  end
end

return M
