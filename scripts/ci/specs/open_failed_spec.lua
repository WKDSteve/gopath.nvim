-- scripts/ci/specs/open_failed_spec.lua
-- A file that cannot be opened (the answer "quit" to the swap file question, an autocommand that raises) must not leave
-- behind the window that was made for it.

---@param H table
return function(H)
  H.check("no window, tab or buffer is left when the file does not open", function()
    local file = H.write(H.tmpdir() .. "/locked.txt", { "" })
    local group = vim.api.nvim_create_augroup("gopath_open_failed", {})
    vim.api.nvim_create_autocmd("BufReadCmd", {
      group = group,
      pattern = "*/locked.txt",
      callback = function()
        error("E325: ATTENTION")
      end,
    })
    H.buf({ "here" })
    local buf = vim.api.nvim_get_current_buf()
    for _, mode in ipairs({ "vsplit", "window", "tab" }) do
      H.capture_notify(function()
        require("gopath.open").open({ kind = "file", path = file, exists = true }, mode)
      end)
      H.eq(#vim.api.nvim_list_tabpages(), 1, mode .. ": tabs")
      H.eq(#vim.api.nvim_list_wins(), 1, mode .. ": windows")
      H.eq(vim.api.nvim_get_current_buf(), buf, mode .. ": buffer")
      vim.cmd("silent! bwipeout! " .. vim.fn.fnameescape(file)) -- a loaded buffer would just be shown
    end
    vim.api.nvim_del_augroup_by_id(group)
  end)
end
