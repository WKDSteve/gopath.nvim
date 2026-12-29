---@module 'gopath.util.log'
---@brief Unified, dev_mode-gated logging for gopath.nvim.
---@description
--- Single source of truth for all user-facing notifications inside gopath.
--- Debug-level messages are silenced unless `config.dev_mode = true`.
--- All other callers should import this module instead of calling vim.notify
--- directly so that the prefix and level policy stay consistent.
---
--- It is lib.nvim's notifier with the prefix "[gopath]".

---@class Gopath.Log : Lib.Notify.Notifier
local M = require("lib.nvim.notify").create("[gopath]")

local _cfg = nil

---Whether `config.dev_mode` is currently enabled.
---@internal
---@return boolean
local function dev_mode()
  local ok, cfg = pcall(function()
    if not _cfg then _cfg = require("gopath.config") end
    return _cfg.get()
  end)
  return ok and type(cfg) == "table" and cfg.dev_mode == true
end

local debug = M.debug

---Emit a message only when dev_mode is active.
---@param msg string
---@param opts? table
function M.debug(msg, opts)
  if dev_mode() then debug(msg, opts) end
end

return M
