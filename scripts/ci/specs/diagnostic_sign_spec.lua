-- scripts/ci/specs/diagnostic_sign_spec.lua
-- What a compiler or a search writes behind a file name: `a.md:3:2: error`, `a.ts(3,2): error`, `see a.md.`. The file
-- was reported as not there, and offered to be created: `a.ts(3` for the second.

---@param H table
return function(H)
  ---@param line string
  ---@param anchor string
  ---@return GopathResult|nil res
  ---@return string root
  local function resolve(line, anchor)
    local root = vim.fs.normalize(H.tmpdir(), { expand_env = false })
    for _, file in ipairs({ "a.md", "src/a.ts", "a(1).md" }) do
      H.write(root .. "/" .. file, { "one", "two", "three" })
    end
    vim.cmd.cd({ args = { root }, magic = { file = false, bar = false } })
    local buf = H.line_at(line, anchor, { filetype = "text", name = root .. "/start.txt" })
    local res
    H.config_sandbox(function(c)
      c.setup({ tailsearch = { enable = false }, truncated = { enable = false } })
      res = require("gopath.resolve").resolve_at_cursor()
    end)
    vim.api.nvim_buf_delete(buf, { force = true })
    return res, root
  end

  ---@param res GopathResult
  local function full(res)
    return vim.fs.normalize(vim.fn.fnamemodify(res.path, ":p"), { expand_env = false })
  end

  H.check("a sign behind the name or the location is not part of the name", function()
    for _, case in ipairs({
      { "a.md:3:2: error", "a.md", "a.md", 3, 2 },
      { "a.md:3: message", "a.md", "a.md", 3, 1 },
      { "see a.md.", "a.md", "a.md" },
      { "a.md, then", "a.md", "a.md" },
      { "src/a.ts(3,2): error TS1005", "src", "src/a.ts", 3, 2 },
      { "a.md(2,1): warning", "a.md", "a.md", 2, 1 },
      { "a(1).md", "a(", "a(1).md" },
    }) do
      local res, root = resolve(case[1], case[2])
      H.truthy(res and res.exists, case[1])
      H.eq(full(res), root .. "/" .. case[3], case[1])
      H.eq(res.range and res.range.line, case[4], case[1] .. ": line")
      H.eq(res.range and res.range.col, case[5], case[1] .. ": column")
    end
  end)

  H.check("a name that is not there is offered without the sign", function()
    local res, root = resolve("new/b.ts(3,2): error", "new")
    H.eq(res and full(res), root .. "/new/b.ts")
    H.falsy(res.exists)
  end)
end
