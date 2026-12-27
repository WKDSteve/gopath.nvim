-- scripts/ci/specs/inner_slash_spec.lua
-- A relative path that is not there was opened as the file of the same name in the working folder: the whole-line
-- extractor read `/a.md` out of `nothere/a.md` and looked for it below the working folder.

---@param H table
return function(H)
  ---@return string root  holds a.md and, on top of it, nothing else that is asked for
  local function tree()
    local root = vim.fs.normalize(H.tmpdir(), { expand_env = false })
    H.write(root .. "/a.md", { "one" })
    H.write(root .. "/start/keep.txt", { "x" })
    return root
  end

  ---@return GopathResult|nil
  local function resolve(root, line, anchor)
    vim.cmd.cd({ args = { root }, magic = { file = false, bar = false } })
    local buf = H.line_at(line, anchor, { filetype = "text", name = root .. "/start/in.txt" })
    local res
    H.config_sandbox(function(c)
      c.setup({ tailsearch = { enable = false }, truncated = { enable = false } })
      res = require("gopath.resolve").resolve_at_cursor()
    end)
    vim.api.nvim_buf_delete(buf, { force = true })
    return res
  end

  H.check("a relative path that is not there is not the file of its name in the cwd", function()
    local root = tree()
    for _, case in ipairs({
      { "nothere/a.md", "nothere" },
      { "see nothere/a.md", "see" },
      { "$GOPATH_SPEC_UNSET/a.md", "a.md" },
      { "@nothere/a.md", "@" },
      { "app/[x]/a.md", "app" },
    }) do
      local res = resolve(root, case[1], case[2])
      H.truthy(not (res and res.exists ~= false and res.path == root .. "/a.md"), case[1])
    end
  end)

  H.check("an absolute candidate that stands on its own is still looked for", function()
    local find = require("gopath.resolvers.common.extractor.find")
    for _, case in ipairs({
      { "open /srv/x/y now", "/srv/x/y" },
      { "path=/srv/x/y", "/srv/x/y" },
      { "(/srv/x/y)", "/srv/x/y" },
      { "see:/srv/x/y", "/srv/x/y" },
      { "-I/usr/include/x", "/usr/include/x" },
      { "a/b=/srv/x/y", "/srv/x/y" },
    }) do
      local found = vim.tbl_map(function(c)
        return c.path
      end, find.absolute_paths(case[1]))
      H.contains(found, case[2], case[1])
    end
    for _, line in ipairs({ "a/b/c", "~/bin/x", "$HOME/x", "app/[id]/x", "-Iinc/sub" }) do
      H.eq(#find.absolute_paths(line), 0, line)
    end
  end)
end
