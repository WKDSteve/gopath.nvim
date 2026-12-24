-- scripts/ci/specs/path_names_spec.lua
-- File names and folder layouts that are ordinary on Linux: non-ASCII letters, names that hold a variable or a
-- pattern character, two names that differ in case only, linked files and folders (dotfiles). The scans walk real
-- directories; the search tool is asserted by its argv.

---@param H table
return function(H)
  local finder = require("gopath.truncated.finder")
  local cache = require("gopath.truncated.cache")
  local windows = vim.fn.has("win32") == 1

  ---@param line string
  ---@param anchor string
  ---@param path string
  local function resolves(line, anchor, path)
    H.line_at(line, anchor)
    local res = require("gopath.resolve").resolve_at_cursor({})
    H.truthy(res and res.exists, "found: " .. line)
    H.eq(((res or {}).path or ""):gsub("\\", "/"), path)
  end

  local function live(tail, root)
    local hits
    finder.find_async(tail, { roots = { root } }, function(h)
      hits = h
    end)
    H.truthy(
      H.wait(function()
        return hits ~= nil
      end),
      "the walk ended"
    )
    return hits
  end

  H.check("non-ASCII names: a $VAR path, a backticked path with a line, a truncated one", function()
    local root = H.tmpdir()
    local file = root .. "/docs/Übergröße.md"
    H.write(file, { "" })
    H.config_sandbox(function(c)
      c.setup({ env_variable_resolution = { enable = true } })
      vim.env.GOPATH_SPEC_DIR = root
      local ok, err = pcall(function()
        resolves("see $GOPATH_SPEC_DIR/docs/Übergröße.md now", "$GOPATH", file)
        resolves("see `" .. file .. ":3` now", "docs", file)
        -- a typographic quote still ends the path
        resolves("see “$GOPATH_SPEC_DIR/docs/Übergröße.md” now", "$GOPATH", file)
      end)
      vim.env.GOPATH_SPEC_DIR = nil
      if not ok then error(err, 0) end
    end)
    H.line_at("bei docs/Übergröße.md:3 steht", "docs")
    H.eq(require("gopath.providers.token").extract_at_cursor(), "docs/Übergröße.md:3")
    local found = require("gopath.resolvers.common.extractor.find").stack_patterns(
      "in `/r/Übergröße [x].md:3` und `/r/ä.md:4`"
    )
    H.eq(found[1] and found[1].path, "/r/ä.md", "the backtick before a path is not part of it")
    local TS = require("gopath.resolvers.common.tailsearch")
    H.eq(
      (TS.sanitize(".../docs/Übergröße.md:7")),
      "docs/Übergröße.md",
      "a tail keeps its letters"
    )
    H.eq((TS.sanitize(".../a+b.md")), "a+b.md", "and its plus sign")
    H.eq((TS.sanitize("…/docs/a.md:7")), "docs/a.md", "the one-character ellipsis is cut")
    H.eq((TS.sanitize("…/docs/a.md")), "docs/a.md", "without a line too")
  end)

  H.check("a file called $HOME.md opens under that name", function()
    local root = H.tmpdir()
    H.write(root .. "/$HOME.md", { "" })
    resolves("see " .. root .. "/$HOME.md now", "HOME", root .. "/$HOME.md")
  end)

  H.check("the `#` of a file name is no anchor, and a bare word is no end of a name", function()
    local root = H.tmpdir()
    H.write(root .. "/a#b.md", { "" })
    local state = cache._get_state()
    local paths, norm = state.paths, state.norm
    state.paths, state.norm = { "/p/.testing.lua", "/p/a" }, {}
    local ok, err = pcall(function()
      resolves(root .. "/a#b.md", "#b", root .. "/a#b.md")
      H.same(cache.search("a"), { "/p/a" })
      H.same(cache.search("ting.lua"), { "/p/.testing.lua" }, "a name cut in front still is")
    end)
    state.paths, state.norm = paths, norm
    if not ok then error(err, 0) end
  end)

  H.check(
    "a `%` or a `'` in a name does not lead to the file named by what stands before it",
    function()
      local root = H.tmpdir()
      for _, name in ipairs({ "it", "it's.md", "100", "100%20.md", "plain.md" }) do
        H.write(root .. "/" .. name, { "" })
      end
      resolves(root .. "/it's.md", "it's", root .. "/it's.md")
      resolves('see "' .. root .. "/it's.md:3\" now", "it's", root .. "/it's.md")
      resolves("see '" .. root .. "/it's.md' now", "s.md", root .. "/it's.md")
      resolves("[a](" .. root .. "/100%20.md)", "100", root .. "/100%20.md")
      -- no such name: the `'` is a quote, the `%` belongs to the text
      resolves("see '" .. root .. "/plain.md' now", "plain", root .. "/plain.md")
      resolves("see " .. root .. "/it'll now", "it", root .. "/it")
      resolves("see " .. root .. "/100% now", "100", root .. "/100")
    end
  )

  H.check("gM and gT on a folder reveal the folder, whatever its name holds", function()
    local root = H.tmpdir()
    H.write(root .. "/two", { "" })
    local revealed
    H.with_modules({
      ["gopath.external"] = {
        reveal = function(path)
          revealed = path
          return true
        end,
      },
      ["gopath.util.filetree"] = {
        adapter = function()
          return {
            open_reveal = function(path)
              revealed = path
              return true
            end,
          }
        end,
      },
    }, function()
      for _, name in ipairs({ "plain", "two words", "a$HOME", "a#1", "100%", "it's" }) do
        vim.fn.mkdir(root .. "/" .. name, "p")
        H.line_at('see "' .. root .. "/" .. name .. '/" now', name)
        for _, kind in ipairs({ "explorer", "filetree" }) do
          revealed = nil
          require("gopath.commands").goto_at_cursor(kind)
          H.eq((tostring(revealed):gsub("\\", "/")), root .. "/" .. name, kind)
        end
      end
    end)
  end)

  H.check("gM and gT on a folder: a file the index has below that name is only a guess", function()
    local root = H.tmpdir()
    H.write(root .. "/src/deep/target.lua", { "" })
    local index = H.fake_index(function(tail)
      return tail:find("^src/deep") and { root .. "/src/deep/target.lua" } or {}
    end)
    local cwd = vim.fn.getcwd()
    vim.cmd.cd(vim.fn.fnameescape(root))
    local revealed
    local ok, err = pcall(H.with_modules, {
      ["gopath.truncated.cache"] = index,
      ["gopath.external"] = {
        reveal = function(path)
          revealed = path
          return true
        end,
      },
    }, function()
      for _, line in ipairs({ "see src/deep/ here", "see src/deep here" }) do
        H.line_at(line, "deep")
        revealed = nil
        require("gopath.commands").goto_at_cursor("explorer")
        H.eq(vim.fn.fnamemodify((tostring(revealed):gsub("\\", "/")), ":t"), "deep", line)
      end
    end)
    vim.cmd.cd(vim.fn.fnameescape(cwd))
    if not ok then error(err, 0) end
  end)

  H.check("the search tool gets the name as text", function()
    local argvs = {}
    local system, executable = vim.system, vim.fn.executable
    local tools = { fdfind = 1 }
    vim.fn.executable = function(name)
      return tools[name] or 0
    end
    vim.system = function(cmd)
      argvs[#argvs + 1] = cmd
      return {
        wait = function()
          return { code = 2, signal = 0, stdout = "/r/a/[x]+.md\n" }
        end,
      }
    end
    local ok, err = pcall(function()
      H.same(finder.find("a/[x]+.md", { roots = { "/r" } }), { "/r/a/[x]+.md" })
      tools = { rg = 1 }
      -- rg ends with 2 when one folder was unreadable and lists the rest
      H.same(finder.find("a/[x]+.md", { roots = { "/r" } }), { "/r/a/[x]+.md" })
    end)
    vim.system, vim.fn.executable = system, executable
    if not ok then error(err, 0) end
    H.contains(argvs[1], "--fixed-strings")
    H.eq(argvs[1][#argvs[1] - 2], "--", "a name with a leading dash is no option")
    H.contains(argvs[2], "--glob=**/\\[x\\]+.md")
    -- both read what git ignores and follow links: not into these
    H.contains(argvs[1], "--exclude=node_modules")
    H.contains(argvs[2], "--glob=!node_modules")
  end)

  H.check("two names that differ in case only: the spelling asked for wins", function()
    local state = cache._get_state()
    local paths, norm = state.paths, state.norm
    state.paths, state.norm = { "/p/makefile", "/p/sub/Makefile", "/p/README.md" }, {}
    local ok, err = pcall(function()
      H.same(cache.search("Makefile"), { "/p/sub/Makefile" })
      H.same(cache.search("makefile"), { "/p/makefile" })
      H.same(cache.search("readme.md"), { "/p/README.md" }, "another case still finds the only one")
    end)
    state.paths, state.norm = paths, norm
    if not ok then error(err, 0) end
  end)

  H.check("a linked folder is walked once, also when the link leads back", function()
    local base = H.tmpdir()
    local root, dotfiles = base .. "/root", H.tmpdir()
    H.write(root .. "/conf/own.lua", { "" })
    H.write(dotfiles .. "/nvim/deep/linked.lua", { "" })
    -- a junction needs no privilege on Windows
    local function link(target, at)
      assert(vim.uv.fs_symlink(target, at, { dir = true, junction = true }))
    end
    link(dotfiles .. "/nvim", root .. "/conf/nvim")
    link(root .. "/conf", root .. "/again")
    link(base, root .. "/up")
    H.eq(#live("deep/linked.lua", root), 1, "a file in a linked folder")
    H.eq(#live("own.lua", root), 1, "a link into the root, or to what holds it, is not walked")
  end)

  if windows then return end

  H.check("roots that differ in case only have an index each", function()
    local root = H.tmpdir()
    local files = {}
    for _, name in ipairs({ "App", "app" }) do
      cache.setup({ roots = { root .. "/" .. name } })
      files[#files + 1] = cache._get_config().cache_file
    end
    H.truthy(files[1] ~= files[2], "two cache files")
    cache.setup({})
  end)

  H.check("shorten_known: another spelling is another folder", function()
    if vim.fn.has("mac") == 1 then return end
    local ES = require("gopath.env_shorten")
    local dirs = { { dir = "/home/x/repos", var = "REPOS_DIR" } }
    H.eq((ES.shorten_known("/home/x/repos/a", dirs)), "$REPOS_DIR/a")
    H.eq((ES.shorten_known("/home/x/Repos/a", dirs)), "/home/x/Repos/a")
  end)

  H.check("linked files and folders are found, a loop ends", function()
    local root, dotfiles = H.tmpdir(), H.tmpdir()
    H.mkdir(root .. "/conf")
    H.write(root .. "/conf/own.lua", { "" })
    H.write(dotfiles .. "/nvim/deep/linked.lua", { "" })
    assert(vim.uv.fs_symlink(dotfiles .. "/nvim", root .. "/conf/nvim"))
    assert(vim.uv.fs_symlink(dotfiles .. "/nvim/deep/linked.lua", root .. "/conf/file.lua"))
    assert(vim.uv.fs_symlink(root, root .. "/conf/up"))
    assert(vim.uv.fs_symlink(dotfiles .. "/nvim", dotfiles .. "/nvim/deep/again"))

    H.eq(#live("conf/file.lua", root), 1, "a linked file")
    H.eq(#live("nvim/deep/linked.lua", root), 1, "a file in a linked folder")
    H.eq(#live("own.lua", root), 1, "a link back to the root is not walked")

    local indexed
    -- the index of this throwaway tree is not written
    local index_file = {
      write = function(_, _, cb)
        cb(true, nil, 0)
        return function() end
      end,
    }
    H.with_modules({ ["gopath.truncated.index_file"] = index_file }, function()
      cache.setup({ roots = { root } })
      cache.build_async(function()
        indexed = #cache.search("conf/file.lua")
      end)
      H.truthy(H.wait(function()
        return indexed ~= nil
      end))
      cache.setup({})
    end)
    H.eq(indexed, 1, "the index holds a linked file")
  end)
end
