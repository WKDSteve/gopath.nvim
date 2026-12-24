-- scripts/ci/specs/commit_late_spec.lua
-- git answers later: what it shows must not replace the buffer the user has gone to since.

---@param H table
return function(H)
  H.check("a late commit or file of a commit does not replace another buffer", function()
    local answers = {}
    H.with_modules({
      ["lib.nvim.git"] = {
        run_async = function(_, _, cb)
          answers.file = function()
            cb({ ok = true, stdout = "old\n" })
          end
        end,
      },
      ["lib.nvim.git.commit_ref"] = {
        resolve_async = function(_, _, cb)
          cb({ status = "local", full = ("a"):rep(40), dir = "/r" })
        end,
        lines_async = function(_, _, cb)
          answers.commit = function()
            cb({ "commit" })
          end
        end,
      },
    }, function()
      local OC = require("gopath.open.commit")
      local ask = {
        file = function()
          OC.open_file(
            { commit_file = { rev = ("a"):rep(40), relpath = "x.txt", dir = "/r" } },
            "edit"
          )
        end,
        commit = function()
          OC.open({ commit = { sha = "aaaaaaa" } }, "current")
        end,
      }
      for name, run in pairs(ask) do
        H.capture_notify(function()
          H.buf({ "asked here" })
          run()
          H.buf({ "gone on" })
          answers[name]()
          H.eq(vim.api.nvim_get_current_line(), "gone on", name .. ": another buffer")
          run()
          answers[name]()
          H.eq(vim.api.nvim_get_current_line() == "gone on", false, name .. ": same buffer")
        end)
      end
    end, { unload = { "gopath.open.commit" } })
    H.fresh("gopath.open.commit")
  end)
end
