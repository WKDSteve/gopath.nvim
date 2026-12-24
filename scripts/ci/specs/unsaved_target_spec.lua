-- scripts/ci/specs/unsaved_target_spec.lua
-- The place of a definition is looked up in the text the jump lands in: with unsaved edits above it, the file on disk
-- has it on another line.

---@param H table
return function(H)
  H.check("a definition below unsaved edits is found on its line in the buffer", function()
    local root = H.tmpdir()
    local file = H.write(root .. "/lua/gp_unsaved.lua", {
      "local M = {}",
      "function M.foo() end",
      "M.foo()",
      "return M",
    })
    local function line_of()
      local res = require("gopath.registry").run_language_pipeline("lua", "treesitter", {})
      return res and res.range and res.range.line
    end
    H.config_sandbox(function(c)
      c.setup({})
      vim.cmd.edit(vim.fn.fnameescape(file))
      vim.bo.filetype = "lua"
      vim.api.nvim_win_set_cursor(0, { 3, 3 })
      H.eq(line_of(), 2, "unchanged")
      vim.api.nvim_buf_set_lines(0, 1, 1, false, { "-- new", "-- new" })
      vim.api.nvim_win_set_cursor(0, { 5, 3 })
      H.eq(line_of(), 4, "in the same buffer")
      vim.bo.modified = false
      vim.cmd("silent! bwipeout!")
    end)
  end)
end
