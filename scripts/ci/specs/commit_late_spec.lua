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
  -- A new window takes the focus: asked for with one, the answer must find the user where they asked, too.
  local targets = {
    { name = "split", commit = "split", file = "window" },
    { name = "vsplit", commit = "vsplit", file = "vsplit" },
    { name = "tab", commit = "tab", file = "tab" },
  }
  for _, target in ipairs(targets) do
    ---@param check fun(what: string, run: fun(), answer: fun())
    local function with_late_git(check)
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
        check("commit", function()
          OC.open({ commit = { sha = "aaaaaaa" } }, target.commit)
        end, function()
          answers.commit()
        end)
        check("file", function()
          OC.open_file(
            { commit_file = { rev = ("a"):rep(40), relpath = "x.txt", dir = "/r" } },
            target.file
          )
        end, function()
          answers.file()
        end)
      end, { unload = { "gopath.open.commit" } })
      H.fresh("gopath.open.commit")
    end

    local function reset()
      pcall(vim.cmd, "silent! tabonly")
      pcall(vim.cmd, "silent! only")
      vim.cmd("enew!")
    end

    local function windows()
      return #vim.api.nvim_list_wins()
    end

    H.check("a late answer opens no " .. target.name .. " once the user has gone on", function()
      local gone = {
        ["another window"] = function(other)
          vim.api.nvim_set_current_win(other)
        end,
        ["another buffer"] = function()
          H.buf({ "gone on" })
        end,
        ["a closed window"] = function()
          vim.api.nvim_win_close(0, true)
        end,
      }
      with_late_git(function(what, run, answer)
        for how, leave in pairs(gone) do
          local label = what .. ", " .. how
          reset()
          vim.cmd("split")
          local other = vim.api.nvim_get_current_win()
          vim.cmd("wincmd p")
          H.buf({ "asked here" })
          local said = H.capture_notify(function()
            run()
            leave(other)
            local at, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
            local wins = windows()
            answer()
            H.eq(windows(), wins, label .. ": no new window")
            H.eq(vim.api.nvim_get_current_win(), at, label .. ": the focus stays")
            H.eq(vim.api.nvim_get_current_buf(), buf, label .. ": the buffer stays")
          end)
          H.match(H.notify_text(said), "not opened", label .. ": said")
        end
        reset()
      end)
    end)

    H.check("a late answer opens the " .. target.name .. " where the user still is", function()
      with_late_git(function(what, run, answer)
        reset()
        H.buf({ "asked here" })
        local wins, tabs = windows(), #vim.api.nvim_list_tabpages()
        H.capture_notify(function()
          run()
          answer()
        end)
        H.eq(windows(), wins + 1, what .. ": a window more")
        H.eq(#vim.api.nvim_list_tabpages(), tabs + (target.name == "tab" and 1 or 0), what)
        H.eq(vim.api.nvim_get_current_line() == "asked here", false, what .. ": in it")
        reset()
      end)
    end)
  end
end
