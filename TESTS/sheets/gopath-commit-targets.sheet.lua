-- Feature gopath.commits (TESTS/sheets/features.lua): <leader>pc asks where to open the commit under the cursor, and
-- `:Gopath commit <place>` opens it there at once: a float, a split, a tab, the current window, the web. git is real,
-- the browser is a recording stand-in, and so is the selector (vim.ui.select).
return {
  id = "gopath.commit-targets",
  feature = "gopath.commits",
  title = "gopath.nvim: <leader>pc and :Gopath commit open the commit in the place that was picked",
  sizes = { { rows = 40, cols = 120 } },
  fakes = { "xdg-open", "open", "explorer.exe", "rundll32.exe" },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
  vim.env.GIT_ALLOW_PROTOCOL = "file"
  _G.record_opener()
  _G.setup({ mappings = { ask_commit = "<leader>pc" } })
  _G.write("work/a.txt", { "alpha" })
  _G.git("work", { "init", "-q" })
  _G.git("work", { "add", "." })
  _G.git("work", { "commit", "-q", "-m", "c1: the first" })
  _G.git("work", { "remote", "add", "origin", "git@github.com:octo/demo.git" })
  _G.C1 = _G.git("work", { "rev-parse", "HEAD" })
  -- a hash is told from a number by a letter in it, and one in a hundred has none in its first ten digits
  local short = _G.C1:sub(1, math.max(10, _G.C1:find("%a") or 0, _G.C1:find("%d") or 0))
  _G.write("work/NOTES.md", { "first " .. short, "no hash here" })
  vim.o.hidden = true
  vim.o.columns, vim.o.lines = 120, 40
  vim.cmd.edit(vim.fn.fnameescape(_G.DIR .. "/work/NOTES.md"))
  vim.api.nvim_win_set_cursor(0, { 1, 8 })
  _G.note = vim.api.nvim_get_current_win()
  vim.ui.select = function(items, opts, on_choice)
    _G.ASKED = { items = items, rows = vim.tbl_map(opts.format_item, items), on_choice = on_choice }
  end
  -- the user picks the entry `target`
  _G.pick = function(target)
    local asked = _G.ASKED
    _G.ASKED = nil
    for _, item in ipairs(asked.items) do
      if item == target then return asked.on_choice(item) end
    end
    error("no entry " .. target)
  end
  -- the commit is what the current window shows
  _G.shown = function()
    return vim.api.nvim_buf_get_name(0):find("gopath://commit/work/", 1, true) ~= nil
      and table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("c1: the first", 1, true) ~= nil
  end
  -- where: windows of this tab page, tab pages, "float" when the current window floats, and the outer layout
  _G.place = function()
    local layout = vim.fn.winlayout()[1]
    return ("%d %d %s"):format(#vim.api.nvim_tabpage_list_wins(0), #vim.api.nvim_list_tabpages(), _G.dialog() and "float" or layout)
  end
  _G.home = function()
    return vim.api.nvim_get_current_win() == _G.note and vim.endswith(vim.api.nvim_buf_get_name(0), "NOTES.md")
      and _G.place() == "1 1 leaf" and vim.deep_equal(vim.api.nvim_win_get_cursor(0), { 1, 8 })
  end]],
      note = "a note that names a commit of its repository, the cursor on the hash; the browser and the selector are stand-ins",
    },
    { keys = [[\pc]], note = "<leader>pc" },
    { wait = [[_G.ASKED ~= nil]], timeout = 10000, note = "it asks where" },
    {
      expect = [[vim.deep_equal(_G.ASKED.items, { "web", "float", "split", "vsplit", "tab", "current" }) or error(vim.inspect(_G.ASKED.items), 0)]],
      note = "the web and five places in the editor",
    },
    { lua = [[_G.ASKED.on_choice(nil) _G.ASKED = nil]], note = "<Esc>: none of them" },
    { expect = [[_G.home() and #_G.handed() == 0]], note = "nothing is opened" },
    { keys = [[\pc]], note = "<leader>pc" },
    { wait = [[_G.ASKED ~= nil]], timeout = 10000, note = "it asks" },
    { lua = [[_G.pick("float")]], note = "the user picks float" },
    { wait = [[_G.shown()]], timeout = 10000, note = "the commit is there" },
    {
      expect = [[_G.place() == "2 1 float" or error(_G.place(), 0)]],
      note = "float: in its place",
    },
    { keys = [[q]], note = "q" },
    { expect = [[_G.home()]], note = "back in the note, nothing is left open" },
    { keys = [[\pc]], note = "<leader>pc" },
    { wait = [[_G.ASKED ~= nil]], timeout = 10000, note = "it asks" },
    { lua = [[_G.pick("split")]], note = "the user picks split" },
    { wait = [[_G.shown()]], timeout = 10000, note = "the commit is there" },
    { expect = [[_G.place() == "2 1 col" or error(_G.place(), 0)]], note = "split: in its place" },
    { keys = [[q]], note = "q" },
    { expect = [[_G.home()]], note = "back in the note, nothing is left open" },
    { keys = [[\pc]], note = "<leader>pc" },
    { wait = [[_G.ASKED ~= nil]], timeout = 10000, note = "it asks" },
    { lua = [[_G.pick("vsplit")]], note = "the user picks vsplit" },
    { wait = [[_G.shown()]], timeout = 10000, note = "the commit is there" },
    { expect = [[_G.place() == "2 1 row" or error(_G.place(), 0)]], note = "vsplit: in its place" },
    { keys = [[q]], note = "q" },
    { expect = [[_G.home()]], note = "back in the note, nothing is left open" },
    { keys = [[\pc]], note = "<leader>pc" },
    { wait = [[_G.ASKED ~= nil]], timeout = 10000, note = "it asks" },
    { lua = [[_G.pick("tab")]], note = "the user picks tab" },
    { wait = [[_G.shown()]], timeout = 10000, note = "the commit is there" },
    { expect = [[_G.place() == "1 2 leaf" or error(_G.place(), 0)]], note = "tab: in its place" },
    { keys = [[q]], note = "q" },
    { expect = [[_G.home()]], note = "back in the note, nothing is left open" },
    { keys = [[\pc]], note = "<leader>pc" },
    { wait = [[_G.ASKED ~= nil]], timeout = 10000, note = "it asks" },
    { lua = [[_G.pick("current")]], note = "the user picks current" },
    { wait = [[_G.shown()]], timeout = 10000, note = "the commit is there" },
    {
      expect = [[_G.place() == "1 1 leaf" or error(_G.place(), 0)]],
      note = "current: in its place",
    },
    { keys = [[q]], note = "q" },
    {
      expect = [[_G.home() or error(vim.api.nvim_buf_get_name(0) .. vim.inspect(vim.api.nvim_win_get_cursor(0)), 0)]],
      note = "back in the note, nothing is left open",
    },
    { keys = [[:Gopath commit split<CR>]], note = ":Gopath commit split" },
    { wait = [[_G.shown()]], timeout = 10000, note = "the commit is there, without a question" },
    { expect = [[_G.ASKED == nil and _G.place() == "2 1 col"]], note = "in its place" },
    { keys = [[q]], note = "q" },
    { keys = [[:Gopath commit vsplit<CR>]], note = ":Gopath commit vsplit" },
    { wait = [[_G.shown()]], timeout = 10000, note = "the commit is there, without a question" },
    { expect = [[_G.ASKED == nil and _G.place() == "2 1 row"]], note = "in its place" },
    { keys = [[q]], note = "q" },
    { keys = [[:Gopath commit tab<CR>]], note = ":Gopath commit tab" },
    { wait = [[_G.shown()]], timeout = 10000, note = "the commit is there, without a question" },
    { expect = [[_G.ASKED == nil and _G.place() == "1 2 leaf"]], note = "in its place" },
    { keys = [[q]], note = "q" },
    { keys = [[:Gopath commit web<CR>]], note = ":Gopath commit web" },
    {
      wait = [[(function()
  local new = _G.handed()
  return #new == 1 and new[1][#new[1] ] == "https://github.com/octo/demo/commit/" .. _G.C1
end)()]],
      timeout = 10000,
      note = "the browser gets the page of the commit",
    },
    { expect = [[_G.home()]], note = "the note stays" },
    {
      lua = [[vim.api.nvim_win_set_cursor(0, { 2, 3 }) _G.NOTES = {}]],
      note = "a line without a hash",
    },
    { keys = [[:Gopath commit split<CR>]], note = ":Gopath commit split" },
    { wait = [[#_G.NOTES > 0]], timeout = 10000, note = "it says something" },
    { expect = [[_G.place() == "1 1 leaf" and #_G.handed() == 0]], note = "and opens nothing" },
  },
}
