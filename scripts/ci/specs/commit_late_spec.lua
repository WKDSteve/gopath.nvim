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

  -- ── the float, the offer for a missing commit, and a list that answers before it closes ──

  local function reset_layout()
    pcall(vim.cmd, "silent! tabonly")
    pcall(vim.cmd, "silent! only")
    vim.cmd("enew!")
  end

  local function windows()
    return #vim.api.nvim_list_wins()
  end

  local leaves = {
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

  ---A second window, and the question asked in the first.
  ---@return integer other
  local function asked_here()
    reset_layout()
    vim.cmd("split")
    local other = vim.api.nvim_get_current_win()
    vim.cmd("wincmd p")
    H.buf({ "asked here" })
    return other
  end

  ---`gopath.open.commit` over a git whose answers are given by the case.
  ---@param status "local"|"missing"
  ---@param extra table<string, any> further modules to replace
  ---@param fn fun(OC: table, git: table)
  local function with_git(status, extra, fn)
    local git = { status = status }
    local modules = {
      ["lib.nvim.git.commit_ref"] = {
        resolve_async = function(_, _, cb)
          git.resolve = function()
            cb({ status = git.status, full = ("a"):rep(40), dir = "/r" })
          end
        end,
        lines_async = function(_, _, cb)
          git.show = function()
            cb({ "commit" })
          end
        end,
        url_async = function(_, _, cb)
          git.url = function()
            cb("https://example.invalid/c")
          end
        end,
        fetch_async = function(_, _, cb)
          git.fetched = function()
            git.status = "local"
            cb(true)
          end
        end,
      },
    }
    for name, value in pairs(extra) do
      modules[name] = value
    end
    H.with_modules(modules, function()
      fn(require("gopath.open.commit"), git)
    end, { unload = { "gopath.open.commit" } })
    H.fresh("gopath.open.commit")
    reset_layout()
  end

  H.check("a late answer opens no float once the user has gone on", function()
    with_git("local", {}, function(OC, git)
      for how, leave in pairs(leaves) do
        local other = asked_here()
        local said = H.capture_notify(function()
          OC.open({ commit = { sha = "aaaaaaa" } }, "float")
          git.resolve()
          leave(other)
          local at, wins = vim.api.nvim_get_current_win(), windows()
          git.show()
          H.eq(windows(), wins, how .. ": no float")
          H.eq(vim.api.nvim_get_current_win(), at, how .. ": the focus stays")
        end)
        H.match(H.notify_text(said), "not opened", how .. ": said")
      end
    end)
  end)

  H.check("the float opens where the user still is, also asked for from a float", function()
    with_git("local", {}, function(OC, git)
      for _, case in ipairs({ "a window", "a float that stays", "a float closed by the call" }) do
        asked_here()
        local asked_in
        if case ~= "a window" then
          asked_in = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
            relative = "editor",
            width = 20,
            height = 2,
            row = 1,
            col = 1,
          })
        end
        -- what closes its float does so before it asks gopath
        if case == "a float closed by the call" then vim.api.nvim_win_close(asked_in, true) end
        local wins = windows()
        H.capture_notify(function()
          OC.open({ commit = { sha = "aaaaaaa" } }, "float")
          git.resolve()
          git.show()
        end)
        H.eq(windows(), wins + 1, case .. ": a float more")
        H.truthy(vim.api.nvim_win_get_config(0).relative ~= "", case .. ": in it")
      end
    end)
  end)

  H.check("the float draws our border until 'winborder' is set", function()
    if vim.fn.exists("&winborder") == 0 then
      print("n/a  'winborder' came with Neovim 0.11")
      return
    end
    local winborder, seen = vim.o.winborder, {}
    with_git("local", {}, function(OC, git)
      for _, option in ipairs({ "", "double" }) do
        vim.o.winborder = option
        asked_here()
        H.capture_notify(function()
          OC.open({ commit = { sha = "aaaaaaa" } }, "float")
          git.resolve()
          git.show()
        end)
        seen[#seen + 1] = vim.api.nvim_win_get_config(0).border[1]
      end
    end)
    vim.o.winborder = winborder
    H.eq(table.concat(seen, " "), "╭ ╔")
  end)

  ---The offer for a missing commit, recorded; `answer(choice)` picks from it.
  local function recorded_select()
    local rec = { asked = 0 }
    rec.kit = {
      select = function(o)
        rec.asked = rec.asked + 1
        rec.answer = o.on_select
      end,
    }
    return rec
  end

  H.check("a missing commit is only said, not asked about, once the user has gone on", function()
    local rec = recorded_select()
    with_git("missing", { ["ui.kit"] = rec.kit }, function(OC, git)
      for how, leave in pairs(leaves) do
        for _, step in ipairs({ "resolve", "url" }) do
          local label = how .. " before " .. step
          local other = asked_here()
          local said = H.capture_notify(function()
            OC.open({ commit = { sha = "aaaaaaa" } }, "split")
            if step == "url" then git.resolve() end
            leave(other)
            if step == "resolve" then git.resolve() end
            git.url()
          end)
          H.eq(rec.asked, 0, label .. ": no dialog")
          H.match(H.notify_text(said), "is not in r", label .. ": said")
        end
      end
    end)
  end)

  H.check("after a chosen fetch the commit opens only where the user still is", function()
    for _, target in ipairs({ "split", "float" }) do
      for _, gone in ipairs({ false, true }) do
        local label = target .. (gone and ", gone on" or ", still there")
        local rec = recorded_select()
        with_git("missing", { ["ui.kit"] = rec.kit }, function(OC, git)
          local other = asked_here()
          local said = H.capture_notify(function()
            OC.open({ commit = { sha = "aaaaaaa" } }, target)
            git.resolve()
            git.url()
            H.eq(rec.asked, 1, label .. ": offered")
            rec.answer("fetch")
            if gone then vim.api.nvim_set_current_win(other) end
            local wins = windows()
            git.fetched()
            git.resolve()
            git.show()
            H.eq(windows(), wins + (gone and 0 or 1), label)
          end)
          H.eq(H.notify_text(said):find("not opened", 1, true) ~= nil, gone, label .. ": said")
        end)
      end
    end
  end)

  -- Another `vim.ui.select` may call back while its own window is still the current one.
  for _, target in ipairs({ "split", "vsplit", "tab", "float", "current" }) do
    H.check("asked with a list that answers before it closes, " .. target .. " opens", function()
      with_git("local", { ["ui.kit"] = false }, function(OC, git)
        asked_here()
        local asked_in = vim.api.nvim_get_current_win()
        H.with_field(vim.ui, "select", function(_, _, on_choice)
          local list = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
            relative = "editor",
            width = 20,
            height = 6,
            row = 1,
            col = 1,
          })
          on_choice(target)
          if vim.api.nvim_win_is_valid(list) then vim.api.nvim_win_close(list, true) end
        end, function()
          local said = H.capture_notify(function()
            OC.ask({ path = "aaaaaaa", commit = { sha = "aaaaaaa" } })
            git.resolve()
            git.show()
          end)
          H.eq(H.notify_text(said):find("not opened", 1, true), nil, "nothing refused")
        end)
        H.eq(vim.api.nvim_get_current_line(), "commit", "the commit is current")
        H.truthy(vim.api.nvim_win_is_valid(asked_in) or target == "current", "asked window kept")
      end)
    end)
  end
end
