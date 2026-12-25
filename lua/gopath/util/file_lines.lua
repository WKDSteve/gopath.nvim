---@module 'gopath.util.file_lines'
---@brief The lines of a file as the user sees them: from its loaded buffer, else from disk.
---@description
--- A position found in the file on disk is wrong for a buffer with unsaved edits, and that buffer is where the jump
--- lands.

local SHARE = require("gopath.util.share")
local entry_key = require("lib.nvim.fs.entry_key")
local literal = require("lib.nvim.fs.literal")
local same_path = require("lib.nvim.fs.same_path")

local M = {}

---Either name can lead through a link: Neovim resolves the folder of a buffer's name, except on Windows. The two are
---resolved only for a loaded buffer whose file has the same name, and not on another computer.
---@param path string
---@return integer|nil bufnr  the loaded buffer of exactly this file
local function loaded(path)
  path = path:gsub("\\", "/")
  local tail = path:match("[^/]*$")
  local namesakes = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
      local name = vim.api.nvim_buf_get_name(buf):gsub("\\", "/")
      if name == path then return buf end
      if tail ~= "" and same_path(name:match("[^/]*$"), tail) then
        namesakes[#namesakes + 1] = { buf = buf, name = name }
      end
    end
  end
  if #namesakes == 0 or SHARE.is(path) then return nil end
  local folders = {}
  local key = entry_key(literal.absolute(path), folders)
  for _, other in ipairs(namesakes) do
    if same_path(entry_key(other.name, folders), key) then return other.buf end
  end
  return nil
end

---@param path string
---@param max integer|nil  only this many lines
---@return string[]|nil lines  nil when the file cannot be read
function M.read(path, max)
  local buf = loaded(path)
  if buf then return vim.api.nvim_buf_get_lines(buf, 0, max or -1, false) end
  -- the path can come from a language server, which no stage has judged
  if SHARE.refused(path) or vim.fn.filereadable(path) ~= 1 then return nil end
  -- a third argument that is nil reads nothing
  local ok, lines
  if max then
    ok, lines = pcall(vim.fn.readfile, path, "", max)
  else
    ok, lines = pcall(vim.fn.readfile, path)
  end
  return ok and lines or nil
end

---Changes with every edit of the loaded buffer and with every write of the file.
---@param path string
---@return string
function M.stamp(path)
  local buf = loaded(path)
  if buf then return ("buf:%d:%d"):format(buf, vim.api.nvim_buf_get_changedtick(buf)) end
  local st = not SHARE.refused(path) and vim.uv.fs_stat(path)
  return st and (st.mtime.sec .. "." .. st.mtime.nsec .. ":" .. st.size) or "?"
end

return M
