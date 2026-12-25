---@module 'gopath.truncated.roots'
---@brief The folders the live search walks when the user has named none.
---@description
--- The working directory and Neovim's own folders are always taken. The folder of the buffer and the git root are picked
--- by the plugin, not by the user, so they are left out when a walk there would be out of proportion: the home folder
--- and what holds it, the root of a drive, and anything on another computer. Those are told by the text of the path and
--- by the type of the drive before the path is looked at: a look at a share that is gone blocks the editor.
---
--- One root may lie in another. Both stay in the list: the outer walk reaches less deep and skips excluded folders, so
--- the inner one finds more. `gopath.truncated.finder` walks what they share only once.

local SHARE = require("gopath.util.share")

local M = {}
local uv = vim.uv or vim.loop
local WINDOWS = vim.fn.has("win32") == 1

---One spelling of a folder to compare by: no trailing slash, and on Windows forward slashes, no `\\?\` in front of the
---drive, lower case.
---@param dir string
---@return string
local function key(dir)
  if WINDOWS then dir = dir:gsub("\\", "/"):gsub("^//[?.]/(%a:)", "%1"):lower() end
  return (dir:gsub("/+$", ""))
end

---@param dir string
---@return boolean
local function is_dir(dir)
  local st = uv.fs_stat(dir)
  return st ~= nil and st.type == "directory"
end

---What Windows says a drive is (`GetDriveTypeA`): 3 a fixed disk, 4 a network drive, 1 nothing there. It asks the
---system's own table, not the drive. nil when that cannot be told.
---@param letter string
---@return integer|nil
function M._drive_type(letter)
  local ok, kind = pcall(function()
    local ffi = require("ffi")
    pcall(ffi.cdef, "unsigned int GetDriveTypeA(const char *lpRootPathName);")
    return tonumber(ffi.load("kernel32").GetDriveTypeA(letter .. ":\\"))
  end)
  return ok and kind or nil
end

---Whether `dir` is on another computer: a share, or a drive letter that stands for one (or for nothing).
---@param dir string
---@return boolean
local function remote(dir)
  if SHARE.is(dir) then return true end
  local letter = WINDOWS and key(dir):match("^(%a):")
  local kind = letter and M._drive_type(letter)
  return kind == 4 or kind == 1
end

---Whether `dir` is the root of a drive, the home folder or a folder above it.
---@param dir string
---@return boolean
local function too_broad(dir)
  local d = key(dir)
  if d == "" or (WINDOWS and d:find("^%a:$")) then return true end
  local home = uv.os_homedir()
  if type(home) ~= "string" or home == "" then return false end
  local real = not remote(home) and uv.fs_realpath(home) or home
  return vim.startswith(key(home) .. "/", d .. "/") or vim.startswith(key(real) .. "/", d .. "/")
end

---Whether the plugin may take `dir` as a root by itself.
---@param dir string
---@return boolean
local function allowed(dir)
  if remote(dir) or too_broad(dir) then return false end
  -- a link, a short name (`STEFAN~1`) or a `subst` drive hides where it leads
  local real = uv.fs_realpath(dir)
  return real == nil or not (remote(real) or too_broad(real))
end

---The git root of `dir`: a walk up to a `.git` marker (`lib.nvim.fs.find_root`), NOT `git rev-parse`: that was a
---process on the main loop without a time limit, and a stalled git froze Neovim. `truncated/cache.lua` does the same.
---@param dir string
---@return string|nil
local function git_root(dir)
  if remote(dir) or not is_dir(dir) then return nil end
  local ok, find_root = pcall(require, "lib.nvim.fs.find_root")
  if not ok then return nil end
  local ok_find, root = pcall(function()
    return find_root({ markers = { ".git" } }).find(dir)
  end)
  return ok_find and root or nil
end

---The roots of a live search, in order: folder of the buffer, working directory, git root (of the buffer, else of the
---working directory), Neovim's config, data and cache folders, `extra`. Only folders that exist, each once.
---@param bufnr integer|nil  default: the current buffer
---@param extra string[]|nil  roots the user named: taken as they are
---@return string[]
function M.auto(bufnr, extra)
  local seen, out = {}, {}
  ---@param dir any
  local function add(dir)
    if type(dir) ~= "string" or dir == "" or seen[key(dir)] or not is_dir(dir) then return end
    seen[key(dir)] = true
    out[#out + 1] = dir
  end

  bufnr = bufnr or 0
  local cwd = uv.cwd() or vim.fn.getcwd()
  local name = vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_get_name(bufnr) or ""
  local projects = { cwd }
  if name ~= "" then
    local dir = vim.fs.dirname(name)
    if allowed(dir) then add(dir) end
    table.insert(projects, 1, dir)
  end
  add(cwd)
  for _, dir in ipairs(projects) do
    local root = git_root(dir)
    if root and allowed(root) then
      add(root)
      break
    end
  end
  for _, what in ipairs({ "config", "data", "cache" }) do
    add(vim.fn.stdpath(what))
  end
  for _, dir in ipairs(extra or {}) do
    add(dir)
  end
  return out
end

return M
