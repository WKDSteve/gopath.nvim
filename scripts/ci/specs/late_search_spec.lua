-- scripts/ci/specs/late_search_spec.lua
-- The background search may answer seconds later: the file must not replace the buffer the user has gone to since, and
-- an older search must not open its file after a newer one.

---@param H table
return function(H)
  H.check("a late answer opens nothing elsewhere, and an overtaken one nothing at all", function()
    local pending, opened = {}, {}
    local TS = require("gopath.resolvers.common.tailsearch")
    H.with_modules({
      ["gopath.resolve"] = {
        resolve_at_cursor = function()
          return { kind = "file", path = "a/b.lua", exists = false }
        end,
      },
      ["gopath.open"] = {
        open = function(res)
          opened[#opened + 1] = res.path
        end,
      },
      ["gopath.resolvers.common.tailsearch"] = {
        sanitize = TS.sanitize,
        resolve_async = function(_, _, on_done)
          pending[#pending + 1] = on_done
        end,
      },
    }, function()
      local commands = require("gopath.commands")
      local function answer(i, path)
        pending[i]({ kind = "file", path = path, exists = true })
        vim.wait(20)
      end
      H.capture_notify(function()
        H.buf({ "a/b.lua" })
        commands.goto_at_cursor("edit")
        H.buf({ "something else" })
        answer(1, "/late.lua")
        H.same(opened, {}, "another buffer")

        commands.goto_at_cursor("edit")
        commands.goto_at_cursor("edit")
        answer(3, "/new.lua")
        answer(2, "/old.lua")
        H.same(opened, { "/new.lua" }, "overtaken")
      end)
    end, { unload = { "gopath.commands" } })
    H.fresh("gopath.commands")
  end)
end
