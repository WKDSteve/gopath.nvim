-- scripts/ci/specs/dotfile_tail_spec.lua
-- The dot of `.config/x.lua` belongs to the name; only `./`, `../` and the dots of a shortened path are cut off. The
-- search asked for `config/x.lua` and never found a dotfile.

---@param H table
return function(H)
  H.check("the leading dot of a name stays", function()
    local TS = require("gopath.resolvers.common.tailsearch")
    for raw, want in pairs({
      [".gitignore"] = ".gitignore",
      [".config/nvim/init.lua"] = ".config/nvim/init.lua",
      [".config/nvim/init.lua:3"] = ".config/nvim/init.lua",
      [".config/nvim/init.lua:3:4"] = ".config/nvim/init.lua",
      ["./x.lua"] = "x.lua",
      ["../x.lua"] = "x.lua",
      [".../x/y.lua:3"] = "x/y.lua",
      ["...ua/x/y.lua"] = "ua/x/y.lua",
      ["/x/y.lua"] = "x/y.lua",
    }) do
      H.eq((TS.sanitize(raw)), want, raw)
    end
  end)

  H.check("a line that names a dotfile finds it in the index", function()
    local root = H.tmpdir()
    local file = H.write(root .. "/.config/deep/i.lua", { "" })
    H.with_modules({
      ["gopath.truncated.cache"] = {
        search = function(tail)
          return tail == ".config/deep/i.lua" and { file } or {}
        end,
      },
    }, function()
      H.line_at("see .config/deep/i.lua:1 now", "deep")
      local res = require("gopath.resolvers.common.linepath").resolve()
      H.eq(res and res.path, vim.fs.normalize(file))
    end)
  end)
end
