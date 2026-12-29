-- scripts/ci/specs/pinned_window_spec.lua
-- A float or a panel that is pinned to its buffer ('winfixbuf') refuses another one with E1513: what opens in the
-- current window opens in the window it was opened from.

---@param H table
return function(H)
  local api = vim.api

  ---Run `fn(win, float)`: the cursor is in a pinned float opened from `win`.
  local function in_pinned_float(fn)
    vim.cmd("silent! only | enew!")
    local win = api.nvim_get_current_win()
    local buf = api.nvim_create_buf(false, true)
    local float = api.nvim_open_win(
      buf,
      true,
      { relative = "editor", row = 1, col = 1, width = 40, height = 3 }
    )
    vim.wo[float].winfixbuf = true
    H.capture_notify(function()
      fn(win, float)
    end)
    H.eq(api.nvim_win_get_buf(float), buf, "the float keeps its buffer")
    for _, w in ipairs(api.nvim_list_wins()) do
      if api.nvim_win_is_valid(w) and api.nvim_win_get_config(w).relative ~= "" then
        api.nvim_win_close(w, true)
      end
    end
    vim.cmd("silent! only")
  end

  local file = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({ "one", "two", "three" }, file)
  local result = {
    kind = "file",
    path = vim.fs.normalize(file),
    exists = true,
    range = { line = 3, col = 1 },
    language = "lua",
    source = "builtin",
    confidence = 1,
  }

  H.check("a file opens in the window the pinned float was opened from", function()
    in_pinned_float(function(win)
      require("gopath.open").open(result, "edit")
      H.eq(api.nvim_get_current_win(), win, "the focus")
      H.eq(vim.fs.basename(api.nvim_buf_get_name(0)), vim.fs.basename(file), "the file")
      H.eq(api.nvim_win_get_cursor(win)[1], 3, "the line")
    end)
  end)

  H.check("a file that cannot be opened leaves the focus in the pinned float", function()
    pcall(vim.cmd, "bwipeout! " .. vim.fn.fnameescape(file))
    in_pinned_float(function(_, float)
      H.with_modules({
        ["lib.nvim.buffer.open_literal"] = function()
          error("refused")
        end,
      }, function()
        require("gopath.open").open(result, "edit")
      end)
      H.eq(api.nvim_get_current_win(), float, "the focus")
    end)
  end)

  H.check("a commit and a file of a commit open there, too", function()
    H.with_modules({
      ["lib.nvim.git"] = {
        run_async = function(_, _, cb)
          cb({ ok = true, stdout = "old\n" })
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
    }, function()
      local OC = require("gopath.open.commit")
      in_pinned_float(function(win)
        OC.open({ commit = { sha = "aaaaaaa" } }, "current")
        H.eq(api.nvim_get_current_win(), win, "commit: the focus")
        H.eq(api.nvim_get_current_line(), "commit", "commit: the text")
      end)
      in_pinned_float(function(win)
        OC.open_file(
          { commit_file = { rev = ("a"):rep(40), relpath = "x.txt", dir = "/r" } },
          "edit"
        )
        H.eq(api.nvim_get_current_win(), win, "file of a commit: the focus")
        H.eq(api.nvim_get_current_line(), "old", "file of a commit: the text")
      end)
    end)
  end)

  vim.fn.delete(file)
end
