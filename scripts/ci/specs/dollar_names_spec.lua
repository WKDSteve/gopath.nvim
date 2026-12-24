-- scripts/ci/specs/dollar_names_spec.lua
-- A `$` in the name of a file that a search found is a letter, not a variable (`$HOME.md`, `$types.ts`).

---@param H table
return function(H)
  H.check("the index, the live search and the language resolvers keep the name", function()
    local root = vim.fs.normalize(vim.uv.fs_realpath(H.tmpdir()), { expand_env = false })
    local file = root .. "/docs/$HOME.md"
    H.write(file, { "" })
    local TS = require("gopath.resolvers.common.tailsearch")
    H.with_modules({
      ["gopath.truncated.cache"] = {
        search = function()
          return { file }
        end,
      },
    }, function()
      H.eq((TS.resolve_cached("docs/$HOME.md", {}) or {}).path, file, "index")
    end)
    local hits
    require("gopath.truncated.finder").find_async("docs/$HOME.md", { roots = { root } }, function(h)
      hits = h
    end)
    H.wait(function()
      return hits ~= nil
    end)
    H.same(hits, { file }, "live search")
    local lang = require("gopath.resolvers.common.lang_helper")
    H.eq(lang.first_existing({ file }), file, "language resolvers")
  end)
end
