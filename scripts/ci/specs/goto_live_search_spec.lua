-- scripts/ci/specs/goto_live_search_spec.lua
-- gF on a path that is not where it says: the live search looks for the path as the text has it. It used to look for
-- `<folder of the buffer>/lua/zed.lua`, the one place that was known to be empty.

---@param H table
return function(H)
  ---@param path string
  ---@return string
  local function spelled(path)
    return vim.fs.normalize(path, { expand_env = false })
  end

  ---Press gF on `anchor` in `line`, in a buffer of `root`/notes.
  ---@param root string
  ---@param line string
  ---@param anchor string
  ---@param index table<string, string[]>|nil  what the index answers per suffix
  ---@return string|nil opened  below `root`
  ---@return string|nil offered  the path that was offered for creation, below `root`
  ---@return integer row
  local function gf(root, line, anchor, index)
    local start = H.line_at(line, anchor, { filetype = "text", name = root .. "/notes/start.txt" })
    local offered
    H.config_sandbox(function(c)
      c.setup({ alternate = { enable = false }, tailsearch = { roots = { root } } })
      H.with_modules({
        ["gopath.truncated.cache"] = {
          search = function(suffix)
            return (index or {})[suffix] or {}
          end,
        },
        ["gopath.create"] = {
          offer = function(res)
            offered = res.path
          end,
        },
      }, function()
        H.capture_notify(function()
          require("gopath.commands").goto_at_cursor("edit")
          H.truthy(
            H.wait(function()
              return offered ~= nil or vim.api.nvim_get_current_buf() ~= start
            end),
            "answered: " .. line
          )
        end)
      end)
    end)
    local now, row = vim.api.nvim_get_current_buf(), vim.api.nvim_win_get_cursor(0)[1]
    local opened = now ~= start and spelled(vim.api.nvim_buf_get_name(now)):sub(#root + 2) or nil
    vim.api.nvim_buf_delete(start, { force = true })
    return opened, offered and spelled(offered):sub(#root + 2), row
  end

  ---@param files string[]
  ---@return string root
  local function tree(files)
    local root = spelled(H.tmpdir())
    H.mkdir(root .. "/notes")
    for _, file in ipairs(files) do
      H.write(root .. "/" .. file, { "one", "two", "three" })
    end
    return root
  end

  H.check("gF: a relative path is found below the roots, with its line", function()
    local root = tree({ "deep/lua/zed.lua" })
    for _, line in ipairs({
      "lua/zed.lua",
      "./lua/zed.lua",
      "../../lua/zed.lua",
      "see lua/zed.lua.",
      "(see also lua/zed.lua)",
    }) do
      H.eq((gf(root, line, "zed")), "deep/lua/zed.lua", line)
    end
    local opened, _, row = gf(root, "lua/zed.lua:3: message", "zed")
    H.eq(opened, "deep/lua/zed.lua", "with a line")
    H.eq(row, 3, "the line")
  end)

  H.check("gF: a name with a blank is taken whole from what encloses it", function()
    local root = tree({ "deep/docs/my notes.md", "deep/my docs/plain.md", "deep/other/notes.md" })
    H.eq((gf(root, "[text](docs/my notes.md)", "notes")), "deep/docs/my notes.md", "a link")
    H.eq((gf(root, '"my docs/plain.md"', "my")), "deep/my docs/plain.md", "quotes")
    H.eq((gf(root, "`docs/my notes.md:2`", "docs")), "deep/docs/my notes.md", "backticks")
    local index = {
      ["my notes.md"] = { root .. "/deep/docs/my notes.md" },
      ["notes.md"] = { root .. "/deep/other/notes.md" },
    }
    H.eq((gf(root, "[a](docs/my notes.md)", "notes", index)), "deep/docs/my notes.md", "the index")
    H.write(root .. "/notes/my own.md", { "" })
    H.eq((gf(root, "[a](my own.md)", "own")), "notes/my own.md", "beside the buffer")
  end)

  H.check("gF: a dollar belongs to the name, wherever the cursor is in it", function()
    local root = tree({
      "deep/$types.ts",
      "deep/docs/$HOME.md",
      "deep/src/$gen/x.lua",
      "deep/lib/alias.ts",
      "deep/other/types.ts",
    })
    H.eq((gf(root, "$types.ts", "types")), "deep/$types.ts", "in front")
    H.eq((gf(root, "$types.ts", "$")), "deep/$types.ts", "the cursor on it")
    H.eq((gf(root, "docs/$HOME.md", "docs")), "deep/docs/$HOME.md", "the cursor before it")
    H.eq((gf(root, "docs/$HOME.md", "HOME")), "deep/docs/$HOME.md", "and behind it")
    local opened, _, row = gf(root, "src/$gen/x.lua:2: message", "x.lua")
    H.eq(opened, "deep/src/$gen/x.lua", "a folder")
    H.eq(row, 2, "with a line")
    H.eq((gf(root, "$lib/alias.ts", "alias")), "deep/lib/alias.ts", "an alias, not a name")
    local index = {
      ["$types.ts"] = { root .. "/deep/$types.ts" },
      ["types.ts"] = { root .. "/deep/other/types.ts" },
    }
    H.eq((gf(root, "$types.ts", "types", index)), "deep/$types.ts", "the index")
    H.write(root .. "/notes/$own.ts", { "" })
    H.write(root .. "/notes/own.ts", { "" })
    H.eq((gf(root, "./$own.ts", "own")), "notes/$own.ts", "beside the buffer")
    H.eq((gf(root, "./own.ts", "own")), "notes/own.ts", "without a dollar")
  end)

  H.check("gF: a file that the index still names, but that is gone, is not opened", function()
    local root = tree({ "deep/lua/zed.lua" })
    local index = { ["lua/zed.lua"] = { root .. "/old/lua/zed.lua" } }
    H.eq((gf(root, "lua/zed.lua", "zed", index)), "deep/lua/zed.lua", "found where it is now")
    index = { ["lua/gone.lua"] = { root .. "/old/lua/gone.lua" } }
    local opened, offered = gf(root, "lua/gone.lua", "gone", index)
    H.is_nil(opened)
    H.eq(offered, "notes/lua/gone.lua", "nowhere: the offer to create it")
  end)

  H.check("gF: a path found nowhere is still offered for creation beside the buffer", function()
    local root = tree({ "deep/lua/zed.lua" })
    local opened, offered = gf(root, "no/such.lua", "such")
    H.is_nil(opened)
    H.eq(offered, "notes/no/such.lua")
    opened, offered = gf(root, "(see also no/such.lua)", "such")
    H.is_nil(opened)
    H.eq(offered, "notes/no/such.lua", "not the whole bracket")
  end)

  H.check("gF: the offer to create a file has its whole name", function()
    local root = tree({ "notes/my docs/there.md" })
    for _, case in ipairs({
      { "[a](my notes.md)", "notes", "my notes.md" },
      { "[a](my notes.md)", "my", "my notes.md" },
      { "[a](<sub/my notes.md>)", "notes", "sub/my notes.md" },
      { '"my notes.md"', "notes", "my notes.md" },
      { "`sub/my notes.md:3`", "notes", "sub/my notes.md" },
      { '"my docs/plain.md"', "plain", "my docs/plain.md" }, -- the folder is there
      { "$types.ts", "types", "$types.ts" },
      { "docs/$HOME.md", "docs", "docs/$HOME.md" },
      -- a word in front of a path, or two paths
      { "(see also no/such.lua)", "such", "no/such.lua" },
      { '"see no/such.lua"', "such", "no/such.lua" },
      { "`nvim such.lua`", "such", "such.lua" },
      { '"no/such.lua such.txt"', "no", "no/such.lua" },
    }) do
      local opened, offered = gf(root, case[1], case[2])
      H.is_nil(opened, case[1])
      H.eq(offered, "notes/" .. case[3], case[1] .. " @ " .. case[2])
    end
  end)
end
