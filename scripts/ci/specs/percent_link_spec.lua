-- scripts/ci/specs/percent_link_spec.lua
-- The target of a Markdown link writes a blank as `%20`. It was read letter by letter, or cut at the `%`, and a file
-- `20notes.md` was offered for `my%20notes.md`.

---@param H table
return function(H)
  ---@param line string
  ---@param anchor string
  ---@param files string[]
  ---@return GopathResult|nil res
  ---@return string root
  local function resolve(line, anchor, files)
    local root = vim.fs.normalize(H.tmpdir(), { expand_env = false })
    for _, file in ipairs(files) do
      H.write(root .. "/" .. file, { "one", "two", "three" })
    end
    vim.cmd.cd({ args = { root }, magic = { file = false, bar = false } })
    local buf = H.line_at(line, anchor, { filetype = "markdown", name = root .. "/start.md" })
    local res
    H.config_sandbox(function(c)
      c.setup({
        tailsearch = { enable = false },
        truncated = { enable = false },
        languages = { markdown = false },
      })
      res = require("gopath.resolve").resolve_at_cursor()
    end)
    vim.api.nvim_buf_delete(buf, { force = true })
    return res, root
  end

  H.check("a percent-encoded link target is the file it names", function()
    local files = { "my notes.md", "my docs/a b.md", "ü.md", "notes.md" }
    for _, case in ipairs({
      { "[x](my%20notes.md)", "my", "my notes.md" },
      { "[x](my%20notes.md)", "notes", "my notes.md" },
      { "[x](my%20notes.md#part)", "20", "my notes.md" },
      { "[a label](my%20docs/a%20b.md)", "label", "my docs/a b.md" },
      { '[x](%C3%BC.md "Title")', "C3", "ü.md" },
    }) do
      local res, root = resolve(case[1], case[2], files)
      H.eq(res and res.path, root .. "/" .. case[3], case[1] .. " @ " .. case[2])
      H.truthy(res.exists, case[1])
    end
  end)

  H.check("a file that is really called so comes first", function()
    local res, root = resolve("[x](a%20b.md)", "20", { "a%20b.md", "a b.md" })
    H.eq(res and res.path, root .. "/a%20b.md")
  end)

  H.check("a target that is not there is the decoded name", function()
    local res, root = resolve("[x](new%20notes.md)", "notes", { "20notes.md.bak" })
    H.eq(res and res.path, root .. "/new notes.md")
    H.falsy(res.exists)
    for _, w in ipairs(res.written or {}) do
      H.eq(w.path, "new notes.md", "nothing else is searched for")
    end
  end)

  H.check("an address and a text outside a link are not decoded", function()
    local res = resolve("[x](https://example.org/a%20b)", "example", {})
    H.eq(res and res.kind, "url")
    local plain, root = resolve("see my%20notes.md", "20", { "my notes.md" })
    H.truthy(not plain or plain.path ~= root .. "/my notes.md", "no link")
  end)
end
