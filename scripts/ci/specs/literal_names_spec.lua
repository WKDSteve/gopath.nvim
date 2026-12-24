-- scripts/ci/specs/literal_names_spec.lua
-- A selected name with a `$` or a blank (`$types.ts`, `my notes.md`) is searched for as it is written and opened under
-- that name.

---@param H table
return function(H)
  local TS = require("gopath.resolvers.common.tailsearch")

  ---@param path string|nil
  ---@return string|nil
  local function spelled(path)
    return path and vim.fs.normalize(path, { expand_env = false })
  end

  ---The path that `probe` answers for `raw`, nil for nothing found.
  ---@param raw string
  ---@param index table<string, string[]>  what the index answers per suffix
  ---@param root string
  ---@return string|nil
  local function probe(raw, index, root)
    local done, res = false, nil
    H.with_modules({
      ["gopath.truncated.cache"] = {
        search = function(suffix)
          return index[suffix] or {}
        end,
      },
    }, function()
      TS.probe(raw, { roots = { root }, ask = false }, function(r)
        done, res = true, r
      end)
      H.wait(function()
        return done
      end)
    end)
    H.truthy(done, "answered: " .. raw)
    return res and spelled(res.path)
  end

  H.check("probe: the live search finds a name with a dollar or a blank", function()
    local root = spelled(H.tmpdir())
    for _, name in ipairs({
      "docs/$HOME.md",
      "$types.ts",
      "src/$gen/x.lua",
      "docs/my notes.md",
      "my docs/plain.md",
      "docs/pay $5 (1).md",
    }) do
      local file = root .. "/deep/" .. name
      H.write(file, { "" })
      H.eq(probe(name, {}, root), file, name)
      H.eq(probe(".../" .. name, {}, root), file, "cut in front: " .. name)
    end
    H.is_nil(probe("docs/no such.md", {}, root), "neither spelling exists")
  end)

  H.check(
    "probe: the index is asked for the whole name first, then for a path in a sentence",
    function()
      local root, x = H.tmpdir(), spelled(H.tmpdir())
      local index = {}
      for suffix, file in pairs({
        ["my notes.md"] = "/my notes.md",
        ["notes.md"] = "/other/notes.md",
        ["lua/x.lua"] = "/lua/x.lua",
        ["x.lua"] = "/x.lua",
        ["$gen/x.lua"] = "/$gen/x.lua",
      }) do
        H.write(x .. file, { "" })
        index[suffix] = { x .. file }
      end
      H.eq(probe("docs/my notes.md", index, root), x .. "/my notes.md", "a blank in the name")
      H.eq(probe("see lua/x.lua", index, root), x .. "/lua/x.lua", "a word in front of the path")
      H.eq(probe("see $gen/x.lua", index, root), x .. "/$gen/x.lua", "and a dollar in it")
    end
  )

  H.check("open: a dollar stays a letter where fnameescape leaves it alone (Windows)", function()
    local root = H.tmpdir()
    local file = root .. "/$GOPATH_SPEC my.md"
    H.write(file, { "one", "two" })
    vim.env.GOPATH_SPEC = "other"
    local real = vim.fn.fnameescape
    ---@param name string
    ---@return string
    local function windows(name)
      if vim.fn.has("win32") == 1 then return real(name) end
      return (real(name):gsub("\\%$", "$"))
    end
    H.buf({ "here" })
    H.with_field(vim.fn, "fnameescape", windows, function()
      require("gopath.open").open({
        kind = "file",
        path = file,
        exists = true,
        range = { line = 2, col = 1 },
      }, "edit")
    end)
    vim.env.GOPATH_SPEC = nil
    H.eq(spelled(vim.api.nvim_buf_get_name(0)), spelled(file), "the name")
    H.eq(vim.api.nvim_get_current_line(), "two", "its text, at the line")
    H.truthy(vim.bo.buflisted, "listed, as after :edit")
  end)
end
