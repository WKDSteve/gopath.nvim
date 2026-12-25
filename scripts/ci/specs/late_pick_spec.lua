-- scripts/ci/specs/late_pick_spec.lua
-- A list or a question stays open while another window is entered. What is picked opens in the window it was asked in,
-- never over the buffer of another one.

---@param H table
return function(H)
  local api = vim.api
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local path = dir .. "/picked.txt"
  vim.fn.writefile({ "picked" }, path)
  local function file(p)
    return { kind = "file", path = p, exists = true, language = "text" }
  end

  local answer ---@type fun()
  local pdf_in ---@type integer|nil
  local stubs = {
    ["ui.kit"] = {
      select = function(o)
        answer = function()
          o.on_select(o.items[1], 1)
        end
      end,
    },
    ["gopath.create"] = {
      offer = function(res, on_created)
        answer = function()
          on_created(vim.tbl_extend("force", res, { path = path, exists = true }))
        end
      end,
    },
    ["gopath.resolvers.common.tailsearch"] = {
      probe = function(_, o, on_done)
        if o.wanted({ path }, false) then
          answer = function()
            on_done(file(path))
          end
        end
      end,
    },
    ["pdfport"] = {
      open = function()
        pdf_in = api.nvim_get_current_win()
      end,
    },
    ["lib.nvim.git.commit_ref"] = {
      resolve_async = function(_, _, cb)
        cb({ status = "local", full = ("a"):rep(40), dir = "/r" })
      end,
      lines_async = function(_, _, cb)
        cb({ "commit" })
      end,
    },
  }

  ---Everything that opens something once a question is answered.
  local ask = {
    ["a similar file"] = function(mode)
      require("gopath.alternate").try_resolve_with_matches(
        { { filename = "picked.txt", path = path, similarity = 90 } },
        dir .. "/pickt.txt",
        { mode = mode }
      )
    end,
    ["a task in several places"] = function(mode)
      local res = file(path)
      res.alternatives = { file(path), file(dir .. "/other.txt") }
      require("gopath.commands").open_result(res, mode)
    end,
    ["a file created on demand"] = function(mode)
      require("gopath.open").open(
        { kind = "file", path = dir .. "/missing.txt", exists = false },
        mode
      )
    end,
    ["one of several matches"] = function(mode)
      require("gopath.commands").probe_selection({ open_cmd = mode == "window" and "split" or mode })
    end,
  }

  local a, b
  local function windows()
    vim.cmd("silent! only!")
    vim.cmd.enew()
    api.nvim_buf_set_lines(0, 0, -1, false, { "elsewhere" })
    b = { win = api.nvim_get_current_win(), buf = api.nvim_get_current_buf() }
    vim.cmd("noautocmd new")
    api.nvim_buf_set_lines(0, 0, -1, false, { "picked.txt" })
    a = { win = api.nvim_get_current_win(), buf = api.nvim_get_current_buf() }
    answer, pdf_in = nil, nil
  end
  local function first_line(win)
    return api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, 1, false)[1]
  end

  ---Ask in `a`, go to `b`, answer there.
  ---@return string said
  local function detour(run, mode, before)
    windows()
    local said = H.capture_notify(function()
      run(mode)
      api.nvim_set_current_win(b.win)
      if before then before() end
      assert(answer, "nothing was asked")()
    end)
    return vim.inspect(said)
  end
  local function close_a()
    api.nvim_win_close(a.win, true)
  end
  local function other_buffer()
    api.nvim_win_set_buf(a.win, api.nvim_create_buf(true, false))
  end

  local function with_stubs(fn)
    vim.o.hidden = true
    local modules = { "gopath.open", "gopath.open.commit", "gopath.commands", "gopath.alternate" }
    H.with_modules(stubs, fn, { unload = modules })
    for _, name in ipairs(modules) do
      H.fresh(name)
    end
  end

  for name, run in pairs(ask) do
    H.check(name .. " opens where it was asked for", function()
      with_stubs(function()
        detour(run, "edit")
        H.eq(first_line(a.win), "picked", "in the window it was asked in")
        H.eq(api.nvim_win_get_buf(b.win), b.buf, "the other window keeps its buffer")
        H.eq(api.nvim_get_current_win(), a.win, "the focus is on what was opened")

        detour(run, "window")
        H.eq(
          api.nvim_win_get_position(0)[1] < api.nvim_win_get_position(b.win)[1],
          true,
          "split beside it"
        )
        H.eq(first_line(0), "picked")
        H.eq(api.nvim_win_get_buf(a.win), a.buf)
      end)
    end)
    H.check(name .. " replaces no other buffer when that window is gone", function()
      with_stubs(function()
        for how, before in pairs({ closed = close_a, ["other buffer"] = other_buffer }) do
          local said = detour(run, "edit", before)
          H.eq(api.nvim_win_get_buf(b.win), b.buf, how .. ": the other window keeps its buffer")
          H.eq(api.nvim_get_current_win(), b.win, how .. ": the focus stays")
          H.eq(said:find("not opened", 1, true) ~= nil, true, how .. ": said: " .. said)
        end
        -- a split takes no buffer from anyone
        detour(run, "window", close_a)
        H.eq(first_line(0), "picked")
        H.eq(api.nvim_win_get_buf(b.win), b.buf)
      end)
    end)
  end

  H.check("a commit asked for in the current window opens in the one it was asked in", function()
    with_stubs(function()
      local kit = stubs["ui.kit"]
      local select = kit.select
      kit.select = function(o)
        answer = function()
          o.on_select("current")
        end
      end
      local function run()
        require("gopath.open.commit").ask({ path = "aaaaaaa", commit = { sha = "aaaaaaa" } })
      end
      detour(run)
      H.eq(first_line(a.win), "commit")
      H.eq(api.nvim_win_get_buf(b.win), b.buf)
      detour(run, nil, close_a)
      H.eq(api.nvim_win_get_buf(b.win), b.buf)
      kit.select = select
    end)
  end)

  H.check("a PDF inside Neovim opens in the window it was asked in", function()
    with_stubs(function()
      local kit = stubs["ui.kit"]
      local select = kit.select
      kit.select = function(o)
        answer = function()
          o.on_select(o.items[2])
        end -- "Buffer"
      end
      local function run()
        require("gopath.open").open(file(dir .. "/x.pdf"), "edit")
      end
      detour(run)
      H.eq(pdf_in, a.win)
      detour(run, nil, close_a)
      H.eq(pdf_in, nil, "not over another buffer")
      kit.select = select
    end)
  end)
  vim.cmd("silent! only!")
  vim.fn.delete(dir, "rf")
end
