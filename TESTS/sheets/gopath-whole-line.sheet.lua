-- Feature gopath.whole-line (TESTS/sheets/features.lua): gF finds the path in a line of a trace or a message wherever the
-- cursor stands, with its line and column, in the forms of Node, cargo, Python and a test runner.
return {
  id = "gopath.whole-line",
  feature = "gopath.whole-line",
  title = "gopath.nvim: gF finds the path of a trace anywhere on the line",
  engine = "rpc",
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
_G.setup()
local wide = {}
for i = 1, 6 do wide[i] = "a line of some length" end
_G.write("src/app.ts", wide)
_G.write("src/views.py")
_G.write("src/main.rs")
_G.write("with space/notes.md")]],
      note = "four files",
    },
    { lua = [[_G.on("    at Object.run (src/app.ts:4:2)", 1)]] },
    { keys = [[gF]], note = "a Node trace, the cursor before the path" },
    { wait = [[_G.at("src/app.ts", 4)]], timeout = 8000 },
    { expect = [[vim.api.nvim_win_get_cursor(0)[2] == 1]], note = "on the column, too" },
    { lua = [[_G.on("  --> src/main.rs:5:1 in the build", 25)]] },
    { keys = [[gF]], note = "a cargo message, the cursor behind the path" },
    { wait = [[_G.at("src/main.rs", 5)]], timeout = 8000 },
    { lua = [[_G.on('  File "' .. _G.DIR .. '/src/views.py", line 3, in get', 1)]] },
    { keys = [[gF]], note = "a Python trace: a whole path in quotes, the line in words" },
    { wait = [[_G.at("src/views.py", 3)]], timeout = 8000 },
    { lua = [[_G.on('  File "with space/notes.md", line 4', 1)]] },
    { keys = [[gF]], note = "a name with a blank in it" },
    { wait = [[_G.at("with space/notes.md", 4)]], timeout = 8000 },
    { lua = [[_G.on("FAILED src/views.py:2: assert 1 == 2", 1)]] },
    { keys = [[gF]], note = "a test runner, the cursor on another word" },
    { wait = [[_G.at("src/views.py", 2)]], timeout = 8000 },
    { lua = [[_G.on("see src/app.ts and src/main.rs", 21)]] },
    { keys = [[gF]], note = "two paths: the one under the cursor" },
    { wait = [[_G.at("src/main.rs")]], timeout = 8000 },
    { lua = [[_G.NOTES = {}; _G.on("(nothing) named", 2)]] },
    { keys = [[gF]], note = "a line without a path" },
    {
      wait = [[#_G.NOTES > 0 and vim.api.nvim_buf_get_name(0) == ""]],
      timeout = 8000,
      note = "a message, nothing is opened",
    },
  },
}
