-- scripts/ci/specs/index_deleted_spec.lua
-- A file that was deleted after the index was built is no hit: it opened as an empty buffer, and the live search,
-- which knows better, was never asked.

---@param H table
return function(H)
  H.check("a deleted file of the index is not reported as existing", function()
    local gone = H.tmpdir() .. "/deep/gone_file.lua"
    H.with_modules({
      ["gopath.truncated.cache"] = {
        search = function()
          return { gone }
        end,
      },
    }, function()
      H.line_at("see deep/gone_file.lua now", "gone")
      local token = require("gopath.resolvers.common.filetoken").resolve()
      H.falsy(token and token.exists, "filetoken")
      H.is_nil(require("gopath.resolvers.common.linepath").resolve(), "linepath")
    end)
  end)
end
