-- TESTS/line_forms_spec.lua -- the forms a trace writes a path in, read from the whole line
-- (`resolvers.common.linepath`) and at the cursor (`resolvers.common.filetoken`): brackets and quotes around the path
-- are no part of it, and its line may stand in words behind it.

local function eq(got, want, what)
  assert(got == want, ("%s: expected %s, got %s"):format(what, vim.inspect(want), vim.inspect(got)))
end
local dir = vim.fs.normalize(vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")))
  .. "/line_forms"
for _, name in ipairs({ "src/app.ts", "src/views.py", "(group)/page.tsx", "my dir/a b.py" }) do
  vim.fn.mkdir(vim.fs.dirname(dir .. "/" .. name), "p")
  vim.fn.writefile({ "1", "2", "3", "4", "5" }, dir .. "/" .. name)
end
local before = vim.fn.getcwd()
vim.cmd.cd(vim.fn.fnameescape(dir))
require("gopath").setup({ deps_popup = false, tailsearch = { enable = false } })
local linepath = require("gopath.resolvers.common.linepath")
local filetoken = require("gopath.resolvers.common.filetoken")

---@param res table|nil
---@return string
local function short(res)
  if not res or not res.exists then return "none" end
  local path = vim.fs.normalize(res.path):gsub("^" .. vim.pesc(dir) .. "/", "")
  return path .. (res.range and (" %d,%d"):format(res.range.line, res.range.col) or "")
end

local LINES = {
  { "    at Object.run (src/app.ts:4:2)", "src/app.ts 4,2" },
  { "    at run (src/app.ts:4)", "src/app.ts 4,1" },
  { "in [src/app.ts:4:2]", "src/app.ts 4,2" },
  { "in <src/app.ts:4>", "src/app.ts 4,1" },
  { "call(src/app.ts:4:2)", "src/app.ts 4,2" },
  { '  File "src/views.py", line 3, in get', "src/views.py 3,1" },
  { '  File "' .. dir .. '/src/views.py", line 3, in get', "src/views.py 3,1" },
  { '  File "my dir/a b.py", line 2', "my dir/a b.py 2,1" },
  { '("' .. dir .. '/src/views.py:3")', "src/views.py 3,1" },
  { "require 'src/app.ts';", "src/app.ts" },
  { "see src/app.ts, then", "src/app.ts" },
  { "[text](src/app.ts)", "src/app.ts" },
  { "in (group)/page.tsx:2", "(group)/page.tsx 2,1" },
  { "at src/app.ts:4:2", "src/app.ts 4,2" },
  { "https://example.test/src/app.ts:4", "none" },
  { 'he said "no way", line 3', "none" },
}
for _, case in ipairs(LINES) do
  eq(short(linepath.resolve(case[1])), case[2], "the line: " .. case[1])
end

vim.cmd.enew()
vim.bo.buftype = "nofile"
local function at(line, on)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { line })
  vim.api.nvim_win_set_cursor(0, { 1, (line:find(on, 1, true)) - 1 })
  return short(filetoken.resolve())
end
eq(at('File "src/views.py", line 3', "views"), "src/views.py 3,1", "at the cursor, a line in words")
eq(at('File "my dir/a b.py", line 2', "dir"), "my dir/a b.py 2,1", "a name with a blank")
eq(at('File "src/views.py:4", line 3', "views"), "src/views.py 4,1", "its own line wins")
eq(at('"src/views.py", then line 3', "views"), "src/views.py", "other words are no line")

vim.cmd.cd(vim.fn.fnameescape(before))
vim.fn.delete(dir, "rf")
