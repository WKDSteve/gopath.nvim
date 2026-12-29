---@module 'gopath.open.place'
---@brief The window a question was asked in, for an answer that comes later.
---@description
--- A list or a dialog stays open while another window is entered. What is picked then belongs to the window it was asked
--- in: opened in the current one it would replace a buffer nobody asked about.

local LOG = require("gopath.util.log")

local M = {}

---Modes that put nothing in place of a buffer: they do not need the window.
local OWN_PLACE = {
  window = true,
  split = true,
  vsplit = true,
  tab = true,
  explorer = true,
  filetree = true,
  float = true,
  web = true,
}
---Of these, the ones that open beside the current window.
local BESIDE = { window = true, split = true, vsplit = true }

---For what opens in the current window: a window that is pinned to its buffer ('winfixbuf': a float of `ui.kit`, a file
---tree) refuses another one with E1513, so the window it was opened from becomes the current one, else another that takes
---a file, else a new split (`lib.nvim.buffer.goto_file`).
---@return fun() undo  Back to where it was, for a file that could not be opened after all
function M.leave_pinned()
  local from = vim.api.nvim_get_current_win()
  if not vim.wo[from].winfixbuf then
    return function() end
  end
  local ok, goto_file = pcall(require, "lib.nvim.buffer.goto_file")
  if not ok then
    return function() end
  end -- an older lib.nvim: Neovim says E1513
  local win, made = goto_file.focus()
  return function()
    if made and vim.api.nvim_win_is_valid(win) then pcall(vim.api.nvim_win_close, win, false) end
    if vim.api.nvim_win_is_valid(from) then vim.api.nvim_set_current_win(from) end
  end
end

---Remember the current window and its buffer.
---@return fun(mode: string|nil, path: string|nil): boolean back  Go back there to open `path`. False, and said, when the
---  window is closed or shows another buffer and `mode` would replace what the current one shows.
function M.here()
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  return function(mode, path)
    mode = mode or "edit"
    if OWN_PLACE[mode] and not BESIDE[mode] then return true end
    if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
      if vim.api.nvim_get_current_win() ~= win then vim.api.nvim_set_current_win(win) end
      return true
    end
    if OWN_PLACE[mode] then return true end
    LOG.warn(
      ("not opened, the window it was asked in is closed or shows another buffer: %s"):format(
        path or "?"
      )
    )
    return false
  end
end

---The same for a result of a resolver: one that never opens in a window needs none.
---@return fun(res: GopathResult, mode: string|nil): boolean back
function M.for_result()
  local back = M.here()
  return function(res, mode)
    if res.kind == "url" or res.kind == "commit" then return true end
    if
      res.path
      and res.kind ~= "help"
      and require("gopath.external").should_open_externally(res.path)
    then
      return true
    end
    return back(mode, res.path or res.subject)
  end
end

return M
