-- scripts/ci/specs/commit_names_spec.lua
-- The file lines of a `git show` buffer as git writes them: a name with a blank gets a TAB behind it on the `---` and
-- `+++` lines, a name with non-ASCII bytes comes in C quotes. Nothing is spawned: the buffer text is the input.

---@param H table
return function(H)
  local COMMIT = require("gopath.resolvers.common.commit")

  ---A buffer as `open/commit.lua` leaves it, with the cursor on line `row`.
  ---@param dir string
  ---@param lines string[]
  ---@param row integer
  ---@return GopathResult|nil
  local function resolve(dir, lines, row)
    require("gopath.config").setup({})
    H.buf(lines)
    vim.b.gopath_commit = { dir = dir, full = string.rep("a", 40) }
    vim.api.nvim_win_set_cursor(0, { row, 0 })
    return COMMIT.resolve_in_show()
  end

  H.check("commit diff: a name with a blank, without the TAB git puts behind it", function()
    local dir = H.tmpdir()
    H.write(dir .. "/my notes.md", { "x" })
    local lines =
      { "diff --git a/my notes.md b/my notes.md", "--- a/my notes.md\t", "+++ b/my notes.md\t" }
    for row = 1, 3 do
      local r = resolve(dir, lines, row)
      H.truthy(r, lines[row])
      H.eq(r.kind, "file", "the file of the work tree, line " .. row)
      H.eq(r.path, dir .. "/my notes.md")
    end
  end)

  H.check("commit diff: a quoted name is the file, not the quoted spelling", function()
    local dir = H.tmpdir()
    H.write(dir .. "/\195\156ber uns.md", { "x" })
    local lines = {
      [[diff --git "a/\303\234ber uns.md" "b/\303\234ber uns.md"]],
      [[--- "a/\303\234ber uns.md"]] .. "\t",
      [[+++ "b/\303\234ber uns.md"]] .. "\t",
    }
    for row = 1, 3 do
      local r = resolve(dir, lines, row)
      H.truthy(r, lines[row])
      H.eq(r.path, dir .. "/\195\156ber uns.md", "line " .. row)
    end
  end)

  H.check("commit diff: a deleted file with a blank is read from the parent", function()
    local r = resolve(H.tmpdir(), { "--- a/old notes.md\t", "+++ /dev/null" }, 1)
    H.truthy(r)
    H.eq(r.kind, "commit_file")
    H.eq(r.commit_file.relpath, "old notes.md")
    H.eq(r.commit_file.rev, string.rep("a", 40) .. "^")
  end)
end
