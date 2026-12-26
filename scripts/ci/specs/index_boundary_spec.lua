-- scripts/ci/specs/index_boundary_spec.lua
-- The path index compared ends of paths without asking where a name begins: `a.md` found `Russia.md`, and gF opened
-- that other file. An end begins at a separator. Only a path that the text shows cut off at its left (`…ssia.md`,
-- `...ssia.md`) may begin inside a name.

---@param H table
return function(H)
  local cache = require("gopath.truncated.cache")
  local TS = require("gopath.resolvers.common.tailsearch")

  ---@param path string
  ---@return string
  local function spelled(path)
    return vim.fs.normalize(path, { expand_env = false })
  end

  ---Run `fn` with `paths` as the index, and no cache file.
  ---@param paths string[]
  ---@param fn fun()
  local function with_index(paths, fn)
    cache.setup({ roots = { spelled(H.tmpdir()) } })
    local state = cache._get_state()
    H.with_field(cache._get_config(), "cache_file", H.tmpdir() .. "/none.json", function()
      state.paths, state.norm = paths, {}
      for i, p in ipairs(paths) do
        state.norm[i] = p:gsub("\\", "/"):lower()
      end
      local ok, err = pcall(fn)
      state.paths, state.norm = {}, {}
      if not ok then error(err, 0) end
    end)
  end

  H.check("index: an end of a path begins at a separator", function()
    with_index({
      "/r/Russia.md",
      "C:\\r\\Prussia.md",
      "/r/Data/x.lua",
      "/r/sub/A.md",
    }, function()
      H.same(cache.search("a.md"), { "/r/sub/A.md" }, "a whole name, in any case")
      H.same(cache.search("ssia.md"), {}, "the end of a name")
      H.same(cache.search("ta/x.lua"), {}, "the end of a folder name")
      H.same(cache.search("Data\\x.lua"), { "/r/Data/x.lua" }, "a backslash in the tail")
      H.same(cache.search("r/prussia.md"), { "C:\\r\\Prussia.md" }, "a backslash in the path")
      H.same(cache.search("/sub/A.md"), { "/r/sub/A.md" }, "a tail that begins with the separator")
      H.same(cache.search("/r/sub/A.md"), { "/r/sub/A.md" }, "the whole path")
    end)
  end)

  H.check("index: only the path that was cut may begin inside a name", function()
    with_index({ "/r/Data/lua/x.lua", "/r/other/lua/x.lua", "/r/Russia.md" }, function()
      H.same(
        TS.cache_lookup("ta/lua/x.lua", 6, true),
        { "/r/Data/lua/x.lua" },
        "the cut folder name"
      )
      H.same(
        TS.cache_lookup("ta/lua/x.lua", 6, false),
        { "/r/Data/lua/x.lua", "/r/other/lua/x.lua" },
        "not cut: the shorter end"
      )
      -- `max_components` leaves `lua/x.lua`, which begins at a separator of the text
      H.eq(#TS.cache_lookup("ta/lua/x.lua", 2, true), 2, "a shorter end is not cut")
      H.same(TS.cache_lookup("ssia.md", 6, true), { "/r/Russia.md" }, "a cut file name")
      H.same(TS.cache_lookup("ssia.md", 6), {}, "a file name that is not cut")
    end)
  end)

  H.check("index: the text shows whether a path is cut", function()
    local U = require("gopath.util.path")
    for _, text in ipairs({ "…ssia.md", "...ssia.md:3", "see …ssia.md", '"...ssia.md"' }) do
      H.truthy(U.cut_before(text, "ssia.md"), text)
    end
    for _, text in ipairs({ "ssia.md", "../ssia.md", ".../ssia.md", "…\\ssia.md", "… ssia.md" }) do
      H.falsy(U.cut_before(text, "ssia.md"), text)
    end
  end)

  ---Jump from `line` with the index naming `root`/deep/Russia.md, and nothing else to be found.
  ---@param line string
  ---@param command "goto_at_cursor"|"probe_selection"
  ---@return string|nil opened  below the root
  local function jump(line, command)
    local root = spelled(H.tmpdir())
    H.mkdir(root .. "/notes")
    H.write(root .. "/deep/Russia.md", { "x" })
    local start = H.line_at(line, "md", { filetype = "text", name = root .. "/notes/start.txt" })
    local answered = false
    H.config_sandbox(function(c)
      c.setup({ alternate = { enable = false }, tailsearch = { roots = { root } } })
      with_index({ root .. "/deep/Russia.md" }, function()
        H.with_modules({
          ["gopath.create"] = {
            offer = function()
              answered = true
            end,
          },
        }, function()
          local notes = H.capture_notify(function()
            local commands = require("gopath.commands")
            if command == "goto_at_cursor" then
              commands.goto_at_cursor("edit")
            else
              commands.probe_selection()
            end
            H.wait(function()
              return answered or vim.api.nvim_get_current_buf() ~= start
            end, 3000)
          end)
          answered = answered or #notes > 0
        end)
      end)
    end)
    local now = vim.api.nvim_get_current_buf()
    local opened = now ~= start and spelled(vim.api.nvim_buf_get_name(now)):sub(#root + 2) or nil
    vim.api.nvim_buf_delete(start, { force = true })
    H.truthy(answered or opened, "answered: " .. line)
    return opened
  end

  for _, command in ipairs({ "goto_at_cursor", "probe_selection" }) do
    H.check(command .. ": a name does not open a file whose name ends in it", function()
      for _, line in ipairs({ "a.md", "see a.md:1", "../a.md", ".../a.md" }) do
        H.eq(jump(line, command), nil, line)
      end
    end)

    H.check(command .. ": a cut file name still opens the file", function()
      for _, line in ipairs({ "…ssia.md", "...ssia.md", "see …ssia.md:1" }) do
        H.eq(jump(line, command), "deep/Russia.md", line)
      end
    end)
  end
end
