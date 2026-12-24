-- scripts/ci/specs/help_quickfix_spec.lua
-- A help search without a hit must not leave the user with an empty quickfix list instead of their own.

---@param H table
return function(H)
  H.check("the quickfix list survives a help search without a hit", function()
    H.buf({ "x" })
    vim.fn.setqflist({}, " ", { title = "mine", items = { { text = "entry", lnum = 1 } } })
    H.capture_notify(function()
      local subject = "zz_no_such_help_9"
      require("gopath.open.help").open({ kind = "help", subject = subject }, { target = "edit" })
    end)
    H.eq(vim.fn.getqflist({ title = 0 }).title, "mine")
    H.eq(#vim.fn.getqflist(), 1)
    vim.cmd("silent! helpclose")
    vim.fn.setqflist({}, "f")
  end)
end
