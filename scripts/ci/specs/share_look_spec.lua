-- scripts/ci/specs/share_look_spec.lua
-- A path on another computer (`//server/x`) is not looked up for a caller that only looks: the right-click menu,
-- hover.nvim and images.nvim (`resolve_at_cursor()`), a line of a log (`resolve_line`). Every look at the disk is
-- recorded. On Windows it would be a connection to that computer; the calls are the same on every system.

---@param H table
return function(H)
  local FAR = "gopath-far"
  -- each with what it answers for a path that is not there: a recorded look at the other computer is never made
  local LOOKS = {
    {
      vim.uv,
      {
        fs_stat = false,
        fs_lstat = false,
        fs_realpath = false,
        fs_scandir = false,
        fs_open = false,
      },
    },
    {
      vim.fn,
      {
        findfile = "",
        finddir = "",
        filereadable = 0,
        isdirectory = 0,
        glob = "",
        globpath = "",
        resolve = "",
        getftype = "",
        readfile = {},
        readdir = {},
      },
    },
    { io, { open = false } },
  }

  ---The paths with the name of the other computer that `fn` asked the disk for.
  ---@param fn fun()
  ---@return string[]
  local function looked(fn)
    local out, saved = {}, {}
    local function record(mod, name, answer)
      local real = mod[name]
      saved[#saved + 1] = { mod, name, real }
      mod[name] = function(...)
        local path, mods = ...
        local far = type(path) == "string" and path:find(FAR, 1, true)
        -- `:p` looks whether the path is a folder; the other modifiers only cut the text
        if far and not (name == "fnamemodify" and not mods:find(":p", 1, true)) then
          out[#out + 1] = name .. " " .. path
          return answer or nil
        end
        return real(...)
      end
    end
    for _, group in ipairs(LOOKS) do
      for name, answer in pairs(group[2]) do
        record(group[1], name, answer)
      end
    end
    record(vim.fn, "fnamemodify", "")
    local ok, err = pcall(fn)
    for _, s in ipairs(saved) do
      s[1][s[2]] = s[3]
    end
    if not ok then error(err, 0) end
    return out
  end

  ---Those of `list` that leave this computer: the others are names below a local folder.
  ---@param list string[]
  ---@return string[]
  local function outside(list)
    return vim.tbl_filter(function(look)
      local path = look:match("^%S+ (.*)$"):gsub("\\", "/")
      return path:find("^//") ~= nil or path:find("^[Ff][Ii][Ll][Ee]:") ~= nil
    end, list)
  end

  ---The same spelling with `\`, and with both kinds.
  local function spellings(path)
    return { path, (path:gsub("/", "\\")), (path:gsub("^//", "/\\")), (path:gsub("^//", "\\/")) }
  end

  local lines = {}
  for _, path in ipairs(spellings("//" .. FAR .. "/share/x.md")) do
    for _, form in ipairs({
      "see %s now",
      '"%s"',
      "'%s'",
      "`%s`",
      "<%s>",
      "(%s)",
      "[a](%s)",
      "%s:12",
      "%s:12:3:",
    }) do
      lines[#lines + 1] = (form:gsub("%%s", (path:gsub("%%", "%%%%"))))
    end
  end
  for _, path in ipairs({
    "//" .. FAR .. "/share/a%20b.md",
    "\\\\" .. FAR .. "\\share\\it's.md",
    "//" .. FAR .. "/share/$HOME.md",
    "//" .. FAR .. "/share/a#b.md",
    "//" .. FAR .. "/share/folder/",
    "file://" .. FAR .. "/share/x.md",
    "file:////" .. FAR .. "/share/x.md",
    "\\\\?\\UNC\\" .. FAR .. "\\share\\x.md",
    "//?/UNC/" .. FAR .. "/share/x.md",
    "\\\\.\\UNC\\" .. FAR .. "\\share\\x.md",
    '"//' .. FAR .. '/share/my notes.md"',
    "///" .. FAR .. "/share/x.md",
    "//" .. FAR .. "?/share/x.md",
    "\\\\" .. FAR .. "?\\share\\x.md",
    "//" .. FAR .. ":445/share/x.md",
    "//" .. FAR .. "@80/share/x.md",
    "file:///%2F" .. FAR .. "/share/x.md",
    "file:///??/UNC/" .. FAR .. "/share/x.md",
    "//./C:/../UNC/" .. FAR .. "/share/x.md",
  }) do
    lines[#lines + 1] = path
  end
  -- the computer alone: one word behind two slashes is mostly a comment, so the rest of the line is still read
  local bare = {}
  for _, path in ipairs(spellings("//" .. FAR)) do
    for _, form in ipairs({ "see %s now", '"%s"', "(%s)", "%s/", "%s:12", "%s?/", "%s?" }) do
      bare[#bare + 1] = (form:gsub("%%s", (path:gsub("%%", "%%%%"))))
    end
  end
  local all = vim.list_extend(vim.deepcopy(lines), bare)

  H.check("looking: no look at the disk for the path under the cursor", function()
    for _, line in ipairs(lines) do
      H.line_at(line, FAR, { filetype = "markdown" })
      local res
      local list = looked(function()
        res = require("gopath.resolve").resolve_at_cursor()
      end)
      H.eq(table.concat(list, "\n"), "", line)
      if res and res.kind == "file" then
        H.eq(res.exists, false, line)
        H.eq(res.unchecked, true, "it says that nobody looked: " .. line)
        H.contains({ "/", "\\" }, res.path:sub(1, 1), line)
      end
    end
  end)

  H.check(
    "looking: none either when the cursor is elsewhere on the line, or no URL is recognised",
    function()
      local config = require("gopath.config")
      H.config_sandbox(function(c)
        for _, url in ipairs({ true, false }) do
          c.setup({ url = { enable = url } })
          H.eq(config.get().url.enable, url)
          -- without the URL stage the `file:` forms reach the later ones
          local some = url and all
            or vim.tbl_filter(function(line)
              return line:find("^file:") ~= nil
            end, all)
          for i, line in ipairs(some) do
            -- the first column, the last one, and a word, a blank and a sign in front; three of them for each line, in
            -- turn, as all of them take half a minute on a busy machine
            local at_all = {
              { line, 0 },
              { line, #line - 1 },
              { "word = " .. line, 0 },
              { "word = " .. line, 4 },
              { "word = " .. line, 5 },
              { "word = " .. line, 6 },
              { "at f (" .. line .. ') in "' .. line .. '"', 1 },
            }
            for n = 0, 2 do
              local at = at_all[(i + 2 * n) % #at_all + 1]
              H.buf({ at[1] }, { filetype = "lua" })
              vim.api.nvim_win_set_cursor(0, { 1, at[2] })
              local list = looked(function()
                require("gopath").resolve()
              end)
              H.eq(table.concat(outside(list), "\n"), "", ("%s, column %d"):format(at[1], at[2]))
            end
          end
        end
      end)
    end
  )

  H.check("looking: an import of such a path, from its name and from the path", function()
    for ft, line in pairs({
      javascript = 'import name from "//%s/share/x"',
      typescript = [[import name from "\\\\%s\\share\\x"]],
      c = '#include "//%s/share/x.h"',
      cpp = "#include <//%s/share/x.h>",
      go = 'import name "//%s/share/x"',
      lua = 'local name = require("//%s/share/x")',
      rust = '#[path = "//%s/share/x.rs"] mod name;',
      zig = 'const name = @import("//%s/share/x.zig");',
    }) do
      line = line:format(FAR)
      H.buf({ line }, { filetype = ft })
      local name, path = line:find("name", 1, true), line:find(FAR, 1, true)
      for _, col in ipairs({ 0, (name or 1) - 1, path - 4, path, #line - 1 }) do
        vim.api.nvim_win_set_cursor(0, { 1, col })
        local list = looked(function()
          require("gopath.resolve").resolve_at_cursor()
        end)
        H.eq(table.concat(outside(list), "\n"), "", ("%s: %s, column %d"):format(ft, line, col))
      end
    end
  end)

  H.check(
    "looking: a line of text (resolve_line), and a file beside such a path is still found",
    function()
      local root = H.tmpdir()
      H.write(root .. "/near.md", { "" })
      for _, line in ipairs(all) do
        local res
        local list = looked(function()
          require("gopath").resolve_line(line)
          require("gopath").resolve_line(line .. " near.md:3", { dir = root })
          H.line_at(line .. " " .. root .. "/near.md:3", "near.md")
          res = require("gopath").resolve()
        end)
        H.eq(table.concat(outside(list), "\n"), "", line)
        H.eq((res or {}).path, root .. "/near.md", line)
      end
    end
  )

  ---`fn` with a language server that names line 1, column 4 (in UTF-16) of `uri` as the definition.
  ---@param uri string
  ---@param fn fun()
  local function with_server(uri, fn)
    local fields = {
      get_clients = function()
        return { { id = 1, name = "fake" } }
      end,
      get_client_by_id = function()
        return { id = 1, offset_encoding = "utf-16" }
      end,
      buf_request_sync = function()
        return { { result = { uri = uri, range = { start = { line = 0, character = 4 } } } } }
      end,
    }
    local function run(name)
      local key, value = next(fields, name)
      if not key then return fn() end
      H.with_field(vim.lsp, key, value, function()
        run(key)
      end)
    end
    run()
  end

  H.check("looking: a language server that answers with such a path", function()
    with_server("file://" .. FAR .. "/share/x.lua", function()
      H.line_at("thing.run()", "run", { filetype = "lua" })
      local res
      local list = looked(function()
        res = require("gopath.resolve").resolve_at_cursor()
      end)
      H.eq(table.concat(list, "\n"), "")
      H.eq(res.source, "lsp")
      H.eq(res.path, "//" .. FAR .. "/share/x.lua")
      H.eq(res.exists, false)
      H.eq(res.unchecked, true, "it says that nobody looked")
      list = looked(function()
        res = require("gopath.resolve").resolve_at_cursor({ shares = true })
      end)
      H.contains(list, "filereadable //" .. FAR .. "/share/x.lua", "a key looks as before")
      H.is_nil(res.unchecked)
    end)
  end)

  H.check("a jump that goes on while a look waits for the server is no look", function()
    local share = require("gopath.util.share")
    local far, inside = "//" .. FAR .. "/share/x.lua", nil
    with_server("file:///x.lua", function()
      H.with_field(vim.lsp, "buf_request_sync", function()
        inside = share.refused(far)
      end, function()
        share.looking(function()
          require("gopath.providers.lsp").definition_at_cursor(50)
          H.eq(share.refused(far), true, "the look goes on after it")
        end)
      end)
    end)
    H.eq(inside, false)
  end)

  H.check("looking: what a look starts in the background does not look later either", function()
    local cache = require("gopath.truncated.cache")
    local config, state = cache._get_config(), cache._get_state()
    local before = { roots = config.scan_roots, file = config.cache_file }
    local root = H.tmpdir()
    H.write(root .. "/share/x.md", { "" })
    cache.setup({ roots = { root } })
    config.cache_file = H.tmpdir() .. "/index.json"
    H.write(config.cache_file, { "no index" }) -- rejected: the lookup starts a build
    state.paths, state.norm, state.last_built, state.saved = {}, {}, nil, nil
    local list, done
    H.capture_notify(function()
      list = looked(function()
        H.line_at("see .../gone/x.md //" .. FAR .. "/share/x.md", "gone", { filetype = "markdown" })
        require("gopath.resolve").resolve_at_cursor()
        H.line_at("//" .. FAR .. " .../share/x.md", "share", { filetype = "markdown" })
        require("gopath.resolve").resolve_at_cursor()
        done = H.wait(function()
          return state.last_built ~= nil and not state.building
        end)
      end)
    end)
    cache.abort_save()
    config.scan_roots, config.cache_file = before.roots, before.file
    state.paths, state.norm, state.last_built, state.saved = {}, {}, nil, nil
    H.eq(done, true, "a build ran")
    H.eq(table.concat(outside(list), "\n"), "")
  end)

  H.check("looking: a name that another line binds to such a path", function()
    for ft, text in pairs({
      lua = { 'local name = require("//%s/share/x")', "name.run()" },
      javascript = { 'import name from "//%s/share/x"', "name.run()" },
      python = { 'name = __import__("//%s/share/x")', "name.run()" },
      c = { '#include "//%s/share/x.h"', "name();" },
      go = { 'import name "//%s/share/x"', "name.Run()" },
      rust = { '#[path = "//%s/share/x.rs"] mod name;', "name::run();" },
    }) do
      H.buf({ text[1]:format(FAR), text[2] }, { filetype = ft })
      for _, col in ipairs({ 0, 5 }) do
        vim.api.nvim_win_set_cursor(0, { 2, col })
        local list = looked(function()
          require("gopath.resolve").resolve_at_cursor()
        end)
        H.eq(table.concat(outside(list), "\n"), "", ("%s, column %d"):format(ft, col))
      end
    end
  end)

  H.check("looking: the right-click menu, and its Open looks", function()
    local entries
    local mods = {
      ["ui.contextmenu"] = {
        entry = function(on, label, fn)
          return on and { name = label, cmd = fn } or nil
        end,
        group = function(out, ...)
          for i = 1, select("#", ...) do
            out[#out + 1] = (select(i, ...))
          end
        end,
      },
    }
    H.with_modules(mods, function()
      H.line_at("see //" .. FAR .. "/share/x.md:3 now", FAR)
      local list = looked(function()
        entries = require("gopath.integrations.menu").items()
      end)
      H.eq(table.concat(list, "\n"), "", "the menu")
      H.eq(#entries, 1, "only Open: whether it can be revealed is not known")
      H.with_modules({ ["gopath.open"] = { open = function() end } }, function()
        local commands = H.fresh("gopath.commands")
        local res = require("gopath.resolve").resolve_at_cursor()
        list = looked(function()
          commands.open_result(res, "edit")
        end)
      end)
      H.same(list, { "fs_stat //" .. FAR .. "/share/x.md" }, "the user chose it")
    end)
  end)

  H.check("a key of the user looks as before", function()
    H.line_at("see //" .. FAR .. "/share/x.md now", FAR)
    local list = looked(function()
      require("gopath.resolve").resolve_at_cursor({ shares = true })
    end)
    H.truthy(#outside(list) > 0, "looked up")
    -- gF, gM, gT, gY, g? and the check
    local seen = {}
    H.with_modules({
      ["gopath.resolve"] = {
        resolve_at_cursor = function(opts)
          seen[#seen + 1] = opts and opts.shares or false
          return nil, "none"
        end,
      },
    }, function()
      local commands = H.fresh("gopath.commands")
      H.line_at(" ", " ")
      H.capture_notify(function()
        for _, kind in ipairs({ "edit", "explorer", "filetree" }) do
          pcall(commands.goto_at_cursor, kind)
        end
        commands.copy_location()
        commands.check_under_cursor()
      end)
    end)
    H.same(seen, { true, true, true, true, true })
  end)

  H.check("local paths, comments and doubled separators resolve as before", function()
    local share = require("gopath.util.share")
    for _, path in ipairs({
      "\\\\?\\C:\\x.md",
      "file:///home/x.md",
      "file://C:/x.md",
      "file:////%3F/C:/x.md",
      "/home/x.md",
      "a//b/c.md",
      -- a comment, whatever lib.nvim says to it
      "// see x.md",
      "//\tserver/x.md",
      "file:// see/x.md",
    }) do
      H.eq(share.is(path), false, path)
    end
    local root = H.tmpdir()
    H.write(root .. "/src/x.md", { "" })
    for _, line in ipairs({
      "see " .. root .. "/src/x.md now",
      "see " .. root .. "//src//x.md now",
      "// " .. root .. "/src/x.md",
      "//note " .. root .. "/src/x.md",
    }) do
      H.line_at(line, "src")
      local res = require("gopath.resolve").resolve_at_cursor()
      H.truthy(res and res.exists, line)
      H.eq(vim.fs.normalize(res.path), root .. "/src/x.md", line)
    end
    H.eq(share.refused("//" .. FAR .. "/x"), false, "nothing is refused outside a look")
    pcall(share.looking, function()
      error("x")
    end)
    H.eq(share.refused("//" .. FAR .. "/x"), false, "nor after a look that failed")
  end)

  -- the rule itself, with every spelling, is tested in lib.nvim (`TESTS/fs_foreign_host_spec.lua`)
  H.check(
    "the rule is the one of lib.nvim; an older one is reported, and a look stays careful",
    function()
      local share = require("gopath.util.share")
      for _, path in ipairs({
        "file:%5C%5Cserver%5Cx.md",
        "file:///%3F%3F/UNC/server/x.md",
        "//?/Volume{1-2}/../UNC/server/x.md",
        "file://./C:/x.md",
        "//localhost/c$/x.md",
        "//wsl.localhost/Distro/x.md",
      }) do
        H.eq(share.is(path), true, path)
      end

      local notes = H.capture_notify(function()
        H.with_modules({ ["lib.nvim.fs.foreign_host"] = false }, function()
          local old = require("gopath.util.share")
          for _, path in ipairs({
            "//server/x.md",
            "\\\\server\\x.md",
            "/\\server/x.md",
            "/??/UNC/server/x.md",
            "\\??\\UNC\\server\\x.md",
            "FILE:///%2Fserver/x.md",
          }) do
            H.eq(old.is(path), true, path)
          end
          for _, path in ipairs({ "/", "/home/x.md", "C:\\x.md", "a//b/c.md", "", "// see x.md" }) do
            H.eq(old.is(path), false, path)
          end
          vim.wait(20, function()
            return false
          end)
        end, { unload = { "gopath.util.share" } })
      end)
      H.eq(#notes, 1, H.notify_text(notes))
      H.truthy(notes[1].msg:find("lib.nvim is too old", 1, true), notes[1].msg)
    end
  )

  H.check("health: a lib.nvim without the rule is a warning", function()
    local function warned()
      local out = {}
      H.with_field(vim.health, "warn", function(msg)
        out[#out + 1] = msg
      end, function()
        H.fresh("gopath.health").check()
      end)
      return table.concat(out, "\n"):find("lib.nvim.fs.foreign_host", 1, true) ~= nil
    end
    H.eq(warned(), false)
    H.with_modules({ ["lib.nvim.fs.foreign_host"] = false }, function()
      H.eq(warned(), true)
    end)
    H.fresh("gopath.health")
  end)
end
