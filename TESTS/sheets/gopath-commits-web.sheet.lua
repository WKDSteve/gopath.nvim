-- gF on a hash the clone lacks, in a repository whose remote is on GitHub: the offer has "Open it on the web instead"
-- beside the fetch, and that choice hands the commit page to the browser. The remote is only a URL in the config of a
-- throwaway repository: nothing is fetched, and GIT_ALLOW_PROTOCOL keeps git off the network should a mistake try.
-- The browser is a recording stand-in (`fakes`, `_G.record_opener`). The fetch itself: gopath-commits.sheet.lua.
return {
  id = "gopath.commits-web",
  feature = "gopath.commits",
  title = "gopath.nvim: gF on a missing hash with a GitHub remote opens the commit page",
  fakes = { "xdg-open", "open", "explorer.exe", "rundll32.exe" },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
      vim.env.GIT_ALLOW_PROTOCOL = "file"
      _G.record_opener()
      _G.setup()
      _G.MISSING = "deadbeef12"
      _G.write("work/NOTES.md", { "see " .. _G.MISSING })
      _G.git("work", { "init", "-q" })
      _G.git("work", { "add", "." })
      _G.git("work", { "commit", "-q", "-m", "a note" })
      _G.git("work", { "remote", "add", "origin", "git@github.com:octo/demo.git" })
      vim.cmd.edit(vim.fn.fnameescape(_G.DIR .. "/work/NOTES.md"))
      vim.api.nvim_win_set_cursor(0, { 1, 6 })
      vim.ui.select = function(items, opts, on_choice)
        local rows = vim.tbl_map(opts.format_item, items)
        _G.ASKED = { items = items, rows = rows, on_choice = on_choice }
      end]],
      note = "a repository with a GitHub remote, a note naming a commit it does not have",
    },
    { keys = "gF", note = "gF on the hash: the commit is missing" },
    { wait = [[_G.ASKED ~= nil]], timeout = 10000 },
    {
      expect = [[vim.deep_equal(_G.ASKED.rows, { "Fetch it from the remote", "Open it on the web instead" })]],
      note = "the offer has the fetch and the web",
    },
    { expect = [[#_G.handed() == 0]], note = "nothing is opened before the choice" },
    { lua = [[_G.ASKED.on_choice(_G.ASKED.items[2])]], note = "the user picks the web" },
    {
      wait = [[(function()
        local new = _G.handed()
        return #new == 1 and new[1][#new[1] ] == "https://github.com/octo/demo/commit/" .. _G.MISSING
      end)()]],
      timeout = 8000,
      note = "the browser gets the page of this commit",
    },
    {
      expect = [[not _G.noted("fetching") and not _G.dialog() and vim.endswith(vim.api.nvim_buf_get_name(0), "NOTES.md")]],
      note = "nothing was fetched, the note is still in the window",
    },
  },
}
