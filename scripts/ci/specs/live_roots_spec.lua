-- scripts/ci/specs/live_roots_spec.lua
-- Which folders the live search walks when none are named, and that it reads each of them once.

---@param H table
return function(H)
  local TS = require("gopath.resolvers.common.tailsearch")
  local finder = require("gopath.truncated.finder")
  local windows = vim.fn.has("win32") == 1

  ---One spelling to compare folders by.
  ---@param path string
  ---@return string
  local function same(path)
    path = path:gsub("\\", "/"):gsub("/+$", "")
    return windows and path:lower() or path
  end

  ---Run `fn` in an editor whose working directory is `at.cwd` and whose home and own folders are below `at.base`:
  ---nothing outside the fixtures is walked.
  ---@param at { base: string, cwd: string, home?: string }
  ---@param fn fun()
  local function editor(at, fn)
    vim.cmd.cd(vim.fn.fnameescape(at.cwd))
    H.with_field(vim.fn, "stdpath", function(what)
      return H.mkdir(at.base .. "/nvim-" .. what)
    end, function()
      H.with_field(vim.uv, "os_homedir", function()
        return at.home or (at.base .. "/home")
      end, fn)
    end)
  end

  ---The folders that `fn` reads, with how often each.
  ---@param fn fun()
  ---@return table<string, integer>
  local function reads(fn)
    local count = {}
    local scandir = vim.uv.fs_scandir
    H.with_field(vim.uv, "fs_scandir", function(dir, ...)
      count[same(dir)] = (count[same(dir)] or 0) + 1
      return scandir(dir, ...)
    end, fn)
    return count
  end

  ---@param tail string
  ---@param opts table|nil
  ---@return string[] hits
  ---@return table<string, integer> count
  local function find(tail, opts)
    local out
    local count = reads(function()
      finder.find_async(tail, opts, function(hits)
        out = hits
      end)
      H.wait(function()
        return out ~= nil
      end)
    end)
    H.truthy(out, "answered")
    return out, count
  end

  ---@param count table<string, integer>
  local function each_once(count)
    H.truthy(next(count), "something was read")
    for dir, times in pairs(count) do
      H.eq(times, 1, "reads of " .. dir)
    end
  end

  ---Both lists of automatic roots, that of the open keys and that of the probe, for the current buffer.
  ---@param check fun(roots: table<string, boolean>, who: string)
  local function both(check)
    local walked
    H.with_field(vim.uv, "fs_scandir", function(dir, cb)
      walked[same(dir)] = true
      cb("not read in this spec")
    end, function()
      walked = {}
      local done = false
      finder.find_async("x.lua", nil, function()
        done = true
      end)
      H.wait(function()
        return done
      end)
    end)
    check(walked, "open keys")
    local listed = {}
    for _, root in ipairs(TS.guess_roots()) do
      listed[same(root)] = true
    end
    check(listed, "probe")
  end

  -- ── which roots ────────────────────────────────────────────────────────────

  H.check("roots: the folder of the buffer and its git root are walked", function()
    local base = H.tmpdir()
    H.mkdir(base .. "/repo/.git")
    H.mkdir(base .. "/cwd")
    H.buf({ "" }, { name = H.write(base .. "/repo/src/a.md") })
    editor({ base = base, cwd = base .. "/cwd" }, function()
      both(function(roots, who)
        for _, dir in ipairs({ "repo/src", "repo", "cwd", "nvim-config", "nvim-data", "nvim-cache" }) do
          H.truthy(roots[same(base .. "/" .. dir)], who .. ": " .. dir)
        end
      end)
    end)
  end)

  H.check(
    "roots: of the buffer that was asked from, not of the one that is current by then",
    function()
      local base = H.tmpdir()
      H.mkdir(base .. "/cwd")
      local hit = H.write(base .. "/from/deep/hit.lua")
      local from = H.buf({ "" }, { name = H.write(base .. "/from/a.md") })
      H.buf({ "" }, { name = H.write(base .. "/other/b.md") })
      editor({ base = base, cwd = base .. "/cwd" }, function()
        H.same(vim.tbl_map(same, (find("hit.lua", { bufnr = from }))), { same(hit) })
      end)
    end
  )

  H.check("roots: the home folder and what holds it only as working directory", function()
    local base = H.tmpdir()
    local home = base .. "/users/me"
    H.mkdir(home .. "/.git")
    H.mkdir(base .. "/cwd")
    for _, dir in ipairs({ home, base .. "/users" }) do
      H.buf({ "" }, { name = H.write(dir .. "/note.md") })
      editor({ base = base, cwd = base .. "/cwd", home = home }, function()
        both(function(roots, who)
          H.falsy(roots[same(dir)], who .. ": folder of the buffer " .. dir)
        end)
      end)
      editor({ base = base, cwd = dir, home = home }, function()
        both(function(roots, who)
          H.truthy(roots[same(dir)], who .. ": working directory " .. dir)
        end)
      end)
    end

    H.buf({ "" }, { name = H.write(home .. "/notes/a.md") })
    editor({ base = base, cwd = base .. "/cwd", home = home }, function()
      both(function(roots, who)
        H.truthy(roots[same(home .. "/notes")], who .. ": a folder below it")
        H.falsy(roots[same(home)], who .. ": as git root (a dotfiles repository)")
      end)
    end)
  end)

  H.check(
    "roots: a git root that is left out makes room for that of the working directory",
    function()
      local base = H.tmpdir()
      H.mkdir(base .. "/home/.git")
      H.mkdir(base .. "/repo/.git")
      H.mkdir(base .. "/repo/src")
      H.buf({ "" }, { name = H.write(base .. "/home/notes/a.md") })
      editor({ base = base, cwd = base .. "/repo/src" }, function()
        both(function(roots, who)
          H.truthy(roots[same(base .. "/repo")], who)
        end)
      end)
    end
  )

  H.check("roots: the root of a drive is neither folder of the buffer nor git root", function()
    local base = H.tmpdir()
    H.mkdir(base .. "/cwd")
    local drive = vim.fs.normalize(base):match("^%a:") or ""
    ---@param name string
    ---@param git string
    local function check(name, git)
      H.buf({ "" }, { name = name })
      H.with_modules({
        ["lib.nvim.fs.find_root"] = function()
          return {
            find = function()
              return git
            end,
          }
        end,
      }, function()
        -- a home folder on no drive: that it is above the home folder must not be what keeps the drive out
        editor({ base = base, cwd = base .. "/cwd", home = "nowhere" }, function()
          both(function(roots, who)
            H.falsy(roots[same(drive .. "/")], who .. ": " .. name)
          end)
        end)
      end)
    end
    check(drive .. "/gopath-spec-no-such-file.md", base .. "/none")
    check(H.write(base .. "/a/a.md"), drive .. "/")
  end)

  ---Fail when one of `calls` of libuv gets a path that `foreign` knows, while `fn` runs.
  ---@param foreign fun(path: string): boolean
  ---@param fn fun()
  local function untouched(foreign, fn)
    local touched = {}
    local function guard(call, inner)
      local real = vim.uv[call]
      return function()
        H.with_field(vim.uv, call, function(path, ...)
          if type(path) == "string" and foreign(path) then
            touched[#touched + 1] = call .. " " .. path
            -- the walk waits for its answer
            local cb = select("#", ...) > 0 and select(-1, ...)
            if type(cb) == "function" then cb("not there") end
            return nil
          end
          return real(path, ...)
        end, inner)
      end
    end
    guard("fs_stat", guard("fs_realpath", guard("fs_scandir", fn)))()
    H.same(touched, {}, "not looked at")
  end

  ---Both searches for a buffer called `name`, whose git root would be `git`.
  ---@param base string
  ---@param name string
  ---@param git string|nil
  ---@return string[] asked  folders whose git root was looked for
  local function searches(base, name, git)
    local asked = {}
    H.with_field(vim.api, "nvim_buf_get_name", function()
      return name
    end, function()
      H.with_modules({
        ["lib.nvim.fs.find_root"] = function()
          return {
            find = function(dir)
              asked[#asked + 1] = same(dir)
              return git
            end,
          }
        end,
      }, function()
        editor({ base = base, cwd = base .. "/cwd" }, function()
          find("x.lua")
          H.truthy(#TS.guess_roots() >= 4, "the other roots stay")
        end)
      end)
    end)
    return asked
  end

  H.check("roots: a share is not taken, and not looked at", function()
    local base = H.tmpdir()
    H.mkdir(base .. "/cwd")
    local function share(path)
      return path:find("gopath-spec.invalid", 1, true) ~= nil
    end
    untouched(share, function()
      local names = { "//gopath-spec.invalid/share/dir/a.md" }
      -- a backslash is an ordinary character of a file name elsewhere: such a name has no folder
      if windows then
        vim.list_extend(names, {
          "\\\\gopath-spec.invalid\\share\\a.md",
          "\\\\?\\UNC\\gopath-spec.invalid\\share\\a.md",
        })
      end
      for _, name in ipairs(names) do
        for _, dir in ipairs(searches(base, name)) do
          H.eq(dir, same(base .. "/cwd"), "no git root is looked for there")
        end
      end
      searches(base, H.write(base .. "/a/a.md"), "//gopath-spec.invalid/share")
    end)
  end)

  H.check(
    "roots: a drive letter that stands for a share is not taken, and not looked at",
    function()
      if not windows then
        print("n/a  drive letters are a thing of Windows")
        return
      end
      local base = H.tmpdir()
      H.mkdir(base .. "/cwd")
      local ROOTS = require("gopath.truncated.roots")
      local fixed = base:match("^%a"):upper()
      H.eq(ROOTS._drive_type(fixed), 3, "what the system says of the drive of the fixtures")
      for _, kind in ipairs({ 4, 1 }) do
        H.with_field(ROOTS, "_drive_type", function(letter)
          return letter:upper() == "Q" and kind or 3
        end, function()
          untouched(function(path)
            return path:lower():find("^q:") ~= nil or path:lower():find("?[/\\]q:") ~= nil
          end, function()
            for _, name in ipairs({ "Q:/dir/a.md", "q:\\dir\\a.md", "\\\\?\\Q:\\dir\\a.md" }) do
              searches(base, name)
            end
            searches(base, H.write(base .. "/a/a.md"), "Q:/dir")
          end)
        end)
      end
    end
  )

  H.check("roots: a link to a left-out folder is left out", function()
    local base = H.tmpdir()
    H.mkdir(base .. "/cwd")
    H.write(base .. "/home/a.md")
    local linked, why =
      vim.uv.fs_symlink(base .. "/home", base .. "/link", { dir = true, junction = true })
    if not linked then
      print("n/a  this system lets the account make no link to a folder: " .. tostring(why))
      return
    end
    H.with_field(vim.api, "nvim_buf_get_name", function()
      return base .. "/link/a.md"
    end, function()
      editor({ base = base, cwd = base .. "/cwd" }, function()
        both(function(roots, who)
          H.falsy(roots[same(base .. "/link")], who)
        end)
      end)
    end)
  end)

  -- ── one walk over what the roots share ─────────────────────────────────────

  H.check(
    "walk: buffer folder, working directory and git root in one another are read once",
    function()
      local base = H.tmpdir()
      H.mkdir(base .. "/repo/.git")
      local hit = H.write(base .. "/repo/src/mod/deep/hit.lua")
      H.write(base .. "/repo/docs/x.md")
      H.buf({ "" }, { name = H.write(base .. "/repo/src/mod/a.md") })
      editor({ base = base, cwd = base .. "/repo/src" }, function()
        local hits, count = find("hit.lua")
        H.same(vim.tbl_map(same, hits), { same(hit) })
        H.eq(count[same(base .. "/repo/docs")], 1, "the outer root is walked")
        each_once(count)
      end)
    end
  )

  H.check("probe: one walk, also for a name with a blank or a dollar that is not there", function()
    local base = H.tmpdir()
    H.mkdir(base .. "/repo/.git")
    local hit = H.write(base .. "/repo/src/mod/lua/x.lua")
    H.buf({ "" }, { name = H.write(base .. "/repo/src/a.md") })
    editor({ base = base, cwd = base .. "/repo/src" }, function()
      for _, raw in ipairs({ "lua/x.lua", "mod lua/x.lua", "$gone lua/x.lua" }) do
        local done, res = false, nil
        local count = reads(function()
          H.with_modules({
            ["gopath.truncated.cache"] = H.fake_index(function()
              return {}
            end),
          }, function()
            TS.probe(raw, { ask = false }, function(r)
              done, res = true, r
            end)
            H.wait(function()
              return done
            end)
          end)
        end)
        local want = not raw:find("$", 1, true) and same(hit) or nil
        H.eq(res and same(res.path), want, raw)
        each_once(count)
      end
    end)
  end)

  H.check("fallback: only when the first tail has no file, within the limit", function()
    local root = H.tmpdir()
    H.write(root .. "/lua/x.lua")
    H.write(root .. "/b/lua/x.lua")
    local whole = H.write(root .. "/z/deep/see lua/x.lua")
    local opts = { roots = { root }, fallback = "lua/x.lua" }
    H.same(vim.tbl_map(same, (find("see lua/x.lua", opts))), { same(whole) }, "the first wins")
    H.eq(#find("no lua/x.lua", opts), 2, "else the second")
    opts.limit = 1
    H.eq(#find("no lua/x.lua", opts), 1, "its limit")
    H.same(
      vim.tbl_map(same, (find("see lua/x.lua", opts))),
      { same(whole) },
      "the second does not end the walk"
    )
  end)

  H.check("walk: a nested root still finds what the outer walk does not reach", function()
    H.config_sandbox(function(c)
      c.setup({ truncated = { excluded_dirs = { "skipped" }, max_depth = 1 } })
      local root = H.tmpdir()
      -- the walk goes max_depth + 2 = 3 folders down
      local deep = H.write(root .. "/1/2/3/4/5/deep.lua")
      local hidden = H.write(root .. "/skipped/in/hidden.lua")
      H.same(find("deep.lua", { roots = { root } }), {}, "too deep for the outer root")
      H.same(find("hidden.lua", { roots = { root } }), {}, "in an excluded folder")
      for _, order in ipairs({ { 1, 2, 3 }, { 3, 2, 1 } }) do
        local all = { root, root .. "/1/2", root .. "/skipped/in" }
        local roots = vim.tbl_map(function(i)
          return all[i]
        end, order)
        local hits, count = find("deep.lua", { roots = roots })
        H.same(vim.tbl_map(same, hits), { same(deep) })
        each_once(count)
        H.same(vim.tbl_map(same, (find("hidden.lua", { roots = roots }))), { same(hidden) })
      end
    end)
  end)

  H.check("walk: a link to a folder that holds another root is still followed", function()
    local base = H.tmpdir()
    local hit = H.write(base .. "/dotfiles/plugin/hit.lua")
    H.mkdir(base .. "/cwd")
    -- a junction needs no privilege on Windows
    local function link(target, at)
      assert(vim.uv.fs_symlink(target, at, { dir = true, junction = true }))
    end
    link(base .. "/dotfiles", base .. "/cwd/conf")
    H.buf({ "" }, { name = H.write(base .. "/dotfiles/lua/a.md") })
    link(base .. "/dotfiles", base .. "/dotfiles/lua/up")
    editor({ base = base, cwd = base .. "/cwd" }, function()
      local hits, count = find("hit.lua")
      H.same(
        vim.tbl_map(function(path)
          return same(assert(vim.uv.fs_realpath(path)))
        end, hits),
        { same(hit) },
        "the folder of the buffer does not keep the link out"
      )
      H.eq(count[same(base .. "/cwd/conf/lua")], nil, "a root is not read through the link")
      H.eq(count[same(base .. "/dotfiles/lua/up")], nil, "a link up from a root is not followed")
      each_once(count)
    end)
  end)

  H.check(
    "walk: a link into a part of another root that its walk leaves out is followed",
    function()
      local base = H.tmpdir()
      H.mkdir(base .. "/repo/.git")
      local hit = H.write(base .. "/repo/build/out/hit.lua")
      local once = H.write(base .. "/repo/lib/once.lua")
      H.mkdir(base .. "/cwd")
      for at, target in pairs({
        ["/cwd/gen"] = "/repo/build/out",
        ["/cwd/lib"] = "/repo/lib",
        ["/repo/build/out/up"] = "/repo/build",
      }) do
        assert(vim.uv.fs_symlink(base .. target, base .. at, { dir = true, junction = true }))
      end
      H.buf({ "" }, { name = H.write(base .. "/repo/src/a.md") })
      editor({ base = base, cwd = base .. "/cwd" }, function()
        for tail, file in pairs({ ["hit.lua"] = hit, ["once.lua"] = once }) do
          local hits, count = find(tail)
          H.eq(#hits, 1, tail)
          H.eq(same(assert(vim.uv.fs_realpath(hits[1]))), same(file))
          H.eq(count[same(base .. "/cwd/lib")], nil, "what the root has read is not read again")
          H.eq(count[same(base .. "/cwd/gen/up")], nil, "a link up is not followed")
          each_once(count)
        end
      end)
    end
  )

  H.check("walk: a sibling whose name starts alike is no nested root", function()
    local base = H.tmpdir()
    H.write(base .. "/foo/in/hit.lua")
    H.write(base .. "/foobar/in/hit.lua")
    local hits, count = find("hit.lua", { roots = { base .. "/foo", base .. "/foobar" } })
    H.eq(#hits, 2)
    each_once(count)
  end)

  H.check("walk: one folder in several spellings is one root", function()
    local base = H.tmpdir()
    local hit = H.write(base .. "/Repo/Sub/hit.lua")
    local roots = { base, base .. "/", base .. "/Repo/Sub/", base .. "/Repo//Sub" }
    if windows then
      vim.list_extend(roots, {
        (base:gsub("/", "\\")),
        base:upper() .. "\\REPO\\SUB\\",
        base:lower() .. "/repo",
      })
    end
    local hits, count = find("hit.lua", { roots = roots })
    H.same(vim.tbl_map(same, hits), { same(hit) }, "one file, one entry")
    local total = 0
    for _, times in pairs(count) do
      total = total + times
    end
    H.eq(total, 3, "base, Repo and Sub")

    if not windows then return end
    -- some file systems (RAM disks) have no real path to tell: the spelling decides
    H.with_field(vim.uv, "fs_realpath", function() end, function()
      hits, count =
        find("hit.lua", { roots = { base, (base:upper():gsub("/", "\\")) .. "\\REPO\\" } })
    end)
    H.eq(#hits, 1, "without real paths")
    each_once(count)
  end)
end
