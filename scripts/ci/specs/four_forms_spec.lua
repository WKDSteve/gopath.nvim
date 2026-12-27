-- scripts/ci/specs/four_forms_spec.lua
-- Four forms gF read wrongly: `./a.js` imported by a TypeScript file beside an a.ts, a Go module `foo` taken for the
-- start of `foobar`, the second module of `import pkg.a, pkg.sub`, and `${UNSET}/a.md` answered with another a.md.

---@param H table
return function(H)
  local function tree()
    local root = vim.fs.normalize(H.tmpdir(), { expand_env = false })
    for _, file in ipairs({
      "web/a.ts",
      "web/a.js",
      "web/only.ts",
      "web/view.tsx",
      "go/bar/bar/wrong.go",
      "go/bar/x.go",
      "py/pkg/__init__.py",
      "py/pkg/a.py",
      "py/pkg/sub/__init__.py",
      "py/.git/HEAD",
      "md/a.md",
    }) do
      H.write(root .. "/" .. file, { "x" })
    end
    H.write(root .. "/go/go.mod", { "module example.com/foo" })
    return root
  end

  ---@param root string
  ---@param from string  File the cursor is in, below `root`
  ---@param filetype string
  ---@param line string
  ---@param anchor string
  ---@return string|nil path  Below `root`
  ---@return boolean|nil exists
  local function resolve(root, from, filetype, line, anchor)
    local folder = vim.fs.dirname(root .. "/" .. from)
    vim.cmd.cd({ args = { folder }, magic = { file = false, bar = false } })
    local buf = H.line_at(line, anchor, { filetype = filetype, name = root .. "/" .. from })
    local res
    H.config_sandbox(function(c)
      c.setup({ tailsearch = { enable = false }, truncated = { enable = false } })
      res = require("gopath.resolve").resolve_at_cursor()
    end)
    vim.api.nvim_buf_delete(buf, { force = true })
    if not res then return nil, nil end
    local path = vim.fs.normalize(vim.fn.fnamemodify(res.path, ":p"), { expand_env = false })
    return (path:sub(#root + 2)), res.exists
  end

  H.check("a TypeScript file imports a.ts under the name a.js, a JavaScript file a.js", function()
    local root = tree()
    for _, case in ipairs({
      { "web/main.ts", "typescript", "import x from './a.js'", "./a.js", "web/a.ts" },
      { "web/main.ts", "typescript", "import x from './only.js'", "only", "web/only.ts" },
      { "web/main.tsx", "typescriptreact", "import x from './view.jsx'", "view", "web/view.tsx" },
      { "web/main.js", "javascript", "import x from './a.js'", "./a.js", "web/a.js" },
      -- beside the import the name is only a file name
      { "web/main.ts", "typescript", "// built to ./a.js", "./a.js", "web/a.js" },
    }) do
      H.eq(resolve(root, case[1], case[2], case[3], case[4]), case[5], case[1] .. ": " .. case[3])
    end
  end)

  H.check("a Go module is not the start of another module's name", function()
    local root = tree()
    local hit = resolve(root, "go/main.go", "go", 'import "example.com/foobar/bar"', "foobar")
    H.truthy(hit ~= "go/bar/bar/wrong.go", "foobar is not below foo: " .. tostring(hit))
    H.eq(resolve(root, "go/main.go", "go", 'import "example.com/foo/bar"', "foo/"), "go/bar/x.go")
  end)

  H.check("of `import pkg.a, pkg.sub` the module under the cursor is taken", function()
    local root = tree()
    local line = "import pkg.a, pkg.sub as s  # and, more"
    for _, case in ipairs({
      { "pkg.a", "py/pkg/a.py" },
      { "pkg.sub", "py/pkg/sub/__init__.py" },
      { "as s", "py/pkg/sub/__init__.py" },
      { "import", "py/pkg/a.py" },
    }) do
      H.eq(resolve(root, "py/main.py", "python", line, case[1]), case[2], case[1])
    end
  end)

  H.check("behind a variable that is not set no other file is taken", function()
    local root = tree()
    vim.env.GOPATH_SPEC_UNSET = nil
    for _, line in ipairs({
      "see ${GOPATH_SPEC_UNSET}/a.md",
      "see (${GOPATH_SPEC_UNSET}/a.md).",
      "see %GOPATH_SPEC_UNSET%/a.md",
    }) do
      local path, exists = resolve(root, "md/start.md", "text", line, "a.md")
      H.falsy(exists, line .. " -> " .. tostring(path))
    end
    -- a `$name/` without braces may be a folder alias: it keeps falling back to the path behind it
    H.eq(resolve(root, "md/start.md", "text", "see a.md", "a.md"), "md/a.md")
  end)
end
