-- scripts/ci/specs/index_load_spec.lua
-- Reading the path index from disk (gopath.truncated.index_file `read`, and `ready` of gopath.truncated.cache) must not
-- hold up the editor: read, decoded and lower-cased in one go it took 40 ms at 22,000 paths and 670 ms at 300,000, in
-- the first jump of a session. The checks count turns of the event loop and paths, none of them looks at a clock.

---@param H table
return function(H)
  local cache = require("gopath.truncated.cache")
  local index_file = require("gopath.truncated.index_file")
  local uv = vim.uv

  local MANY = 20000
  -- Paths decoded between two turns of the loop: two or three pieces of 2,560 of these short names, each one twice, as
  -- it is and in lower case.
  local AT_ONCE = 16000

  ---@param n integer
  ---@param tag string
  ---@return string[]
  local function list(n, tag)
    local paths = {}
    for i = 1, n do
      paths[i] = ("/r/%s/d%03d/File_%d.lua"):format(tag, i % 100, i)
    end
    return paths
  end

  ---Names made to look like the borders between two names.
  ---@param n integer
  ---@return string[]
  local function nasty(n)
    local signs =
      { '"', ",", "\\", "/", "a", "B", "[", "]", "{", "}", "\n", "ü", "\t", " ", "Ä", ":" }
    local seed, paths = 7, {}
    for i = 1, n do
      local name = {}
      seed = (seed * 1103515245 + 12345) % 2147483648
      for k = 1, seed % 9 do
        seed = (seed * 1103515245 + 12345) % 2147483648
        name[k] = signs[math.floor(seed / 65536) % #signs + 1]
      end
      paths[i] = table.concat(name)
    end
    return paths
  end

  ---@param file string
  ---@param text string
  local function put(file, text)
    local fd = assert(io.open(file, "wb"))
    fd:write(text)
    fd:close()
  end

  ---The index as this version writes it, or as an older one did (its fields sorted, `paths` in the middle).
  ---@param paths string[]
  ---@param roots string[]
  ---@param old boolean|nil
  ---@return string
  local function encoded(paths, roots, old)
    local json = vim.json.encode
    if old then
      return ('{"excluded_paths":[],"last_built":7,"paths":%s,"scan_roots":%s,"version":1}'):format(
        json(paths),
        json(roots)
      )
    end
    return ('{"version":1,"last_built":7,"scan_roots":%s,"paths":%s}'):format(
      json(roots),
      json(paths)
    )
  end

  ---Run `fn(file, root)` with an empty state and the cache file `file` in a directory of its own.
  ---@param fn fun(file: string, root: string)
  local function with_file(fn)
    local root = H.tmpdir()
    local file = H.tmpdir() .. "/gopath_fs_cache_aaaaaaaa.json"
    cache.setup({ roots = { root } })
    local state = cache._get_state()
    local function reset()
      state.paths, state.norm, state.saved, state.last_built = {}, {}, nil, nil
      state.unusable, state.rebuild_asked = false, false
    end
    reset()
    H.with_field(cache._get_config(), "cache_file", file, function()
      fn(file, root)
    end)
    reset()
  end

  ---@param done fun(): boolean
  ---@param what string
  local function wait(done, what)
    H.truthy(vim.wait(20000, done, 1), what)
  end

  ---@param n integer  turns of the event loop
  local function let_turn(n)
    local seen = 0
    local prepare = assert(uv.new_prepare())
    prepare:start(function()
      seen = seen + 1
    end)
    wait(function()
      return seen >= n
    end, "the loop turned")
    prepare:close()
  end

  ---Wait for `cache.ready`.
  local function load()
    local done = false
    cache.ready(function()
      done = true
    end)
    wait(function()
      return done
    end, "the index was read")
  end

  ---Run `fn` with the next read of the index held: it reads the file, and hands on what it got only at `release()`.
  ---What is meant to happen while a load still runs would else be a bet on the load being the slower one.
  ---@param fn fun(load: { read: fun(), release: fun() })  `read` waits until the file has been read
  local function with_held_load(fn)
    local read, held, first = index_file.read, nil, true
    local function has_read()
      wait(function()
        return held ~= nil
      end, "the file was read")
    end
    H.with_field(index_file, "read", function(path, cb)
      if not first then return read(path, cb) end
      first = false
      read(path, function(index, err)
        held = function()
          cb(index, err)
        end
      end)
    end, function()
      fn({
        read = has_read,
        release = function()
          has_read()
          held()
        end,
      })
    end)
  end

  ---Run `fn` with the rebuilds counted instead of started.
  ---@param fn fun(builds: { n: integer })
  local function with_builds(fn)
    local builds = { n = 0 }
    H.with_field(cache, "build_async", function()
      builds.n = builds.n + 1
    end, function()
      fn(builds)
    end)
  end

  for _, old in ipairs({ false, true }) do
    local form = old and "an older version" or "this version"
    H.check("load: a large index of " .. form .. " is read in pieces", function()
      with_file(function(file, root)
        local paths = list(MANY, "a")
        put(file, encoded(paths, { root }, old))
        local turns, per_turn = 0, {}
        local prepare = assert(uv.new_prepare())
        prepare:start(function()
          turns = turns + 1
        end)
        local decode = vim.json.decode
        H.with_field(vim.json, "decode", function(...)
          local value = decode(...)
          if type(value) == "table" then
            per_turn[turns] = (per_turn[turns] or 0) + #(value.paths or value)
          end
          return value
        end, function()
          load()
        end)
        prepare:close()
        local most, pieces = 0, 0
        for _, n in pairs(per_turn) do
          most, pieces = math.max(most, n), pieces + 1
        end
        H.truthy(most <= AT_ONCE, "paths decoded in one turn: " .. most)
        H.truthy(pieces > 2 * MANY / AT_ONCE, "pieces: " .. pieces)

        local state = cache._get_state()
        H.truthy(vim.deep_equal(state.paths, paths), "every path, in order")
        H.eq(state.norm[MANY], paths[MANY]:lower())
        H.eq(#state.norm, MANY)
        H.eq(state.saved.size, uv.fs_stat(file).size)
        H.eq(state.last_built, uv.fs_stat(file).mtime.sec)
      end)
    end)

    H.check("load: names full of quotes, commas and backslashes, from " .. form, function()
      with_file(function(file, root)
        for _, n in ipairs({ 0, 1, 2, 60000 }) do
          put(file, encoded(nasty(n), { root, root .. "/b", "," }, old))
          local got
          index_file.read(file, function(index, err)
            got = index or err
          end)
          wait(function()
            return got ~= nil
          end, "read")
          H.eq(type(got), "table", tostring(got))
          local whole = vim.json.decode(encoded(nasty(n), { root, root .. "/b", "," }, old))
          H.truthy(vim.deep_equal(got.paths, whole.paths), n .. " paths")
          H.same(got.data.scan_roots, whole.scan_roots)
          H.eq(got.data.last_built, 7)
          for i, p in ipairs(got.paths) do
            if got.norm[i] ~= p:gsub("\\", "/"):lower() then error("mirror of " .. p) end
          end
        end
      end)
    end)
  end

  H.check("load: a file in a form gopath does not write is read as well", function()
    with_file(function(file, root)
      put(
        file,
        ('\239\187\191{ "paths" : [ "/r/A.lua",\n 5, null, "/r/b.lua" ],\n "scan_roots": [ %s ] }'):format(
          vim.json.encode(root)
        )
      )
      load()
      H.same(cache._get_state().paths, { "/r/A.lua", "/r/b.lua" })
      H.same(cache._get_state().norm, { "/r/a.lua", "/r/b.lua" })
    end)
  end)

  H.check("load: a file that is replaced meanwhile is read to its end", function()
    with_file(function(file)
      local a, b = list(MANY, "a"), list(MANY / 2, "b")
      put(file, encoded(a, {}))
      put(file .. ".new", encoded(b, {}))
      local read, got = uv.fs_read, nil
      local reads = 0
      package.loaded["gopath.truncated.index_file"] = nil
      H.with_field(uv, "fs_read", function(...)
        reads = reads + 1
        -- Windows would refuse the rename; the reader must not care either way
        if reads == 5 then uv.fs_rename(file .. ".new", file) end
        return read(...)
      end, function()
        require("gopath.truncated.index_file").read(file, function(index, err)
          got = index or err
        end)
        wait(function()
          return got ~= nil
        end, "read")
      end)
      package.loaded["gopath.truncated.index_file"] = index_file
      H.truthy(reads > 5, "replaced in the middle")
      H.eq(type(got), "table", tostring(got))
      H.truthy(vim.deep_equal(got.paths, a), "the list that was there at the start")
    end)
  end)

  H.check("load: a broken file is dropped and asks for one rebuild", function()
    local function broken(text, what)
      with_file(function(file)
        put(file, text)
        with_builds(function(builds)
          H.capture_notify(function()
            load()
            load()
            cache.search("x.lua")
            let_turn(5)
          end)
          H.eq(#cache._get_state().paths, 0, what)
          H.eq(cache._get_state().unusable, true, what)
          H.eq(builds.n, 1, "rebuilds, " .. what)
        end)
      end)
    end
    local whole = encoded(list(MANY, "a"), { "/r" })
    broken("", "empty")
    broken("no json", "no json")
    broken(whole:sub(1, math.floor(#whole / 2)), "half a file")
    broken(whole:sub(1, -2), "all but the last sign")
    broken(whole:sub(1, 300000) .. "\0\0\0" .. whole:sub(300004), "damaged in the middle")
    broken(whole, "other roots")
  end)

  H.check("load: no file is no reason for a rebuild, and the answer comes at once", function()
    with_file(function()
      with_builds(function(builds)
        local done = false
        cache.ready(function()
          done = true
        end)
        H.eq(done, true)
        let_turn(5)
        H.eq(builds.n, 0)
        H.eq(cache._get_state().unusable, false)
      end)
    end)
  end)

  ---Load with an `fs_open` that fails with EPERM the first `times` times.
  ---@param times integer
  ---@param while_waiting fun()|nil
  ---@return integer tries
  local function load_held(times, while_waiting)
    local open, tries = uv.fs_open, 0
    package.loaded["gopath.truncated.index_file"] = nil
    H.with_field(uv, "fs_open", function(path, flags, mode, cb)
      if not cb then return open(path, flags, mode) end
      tries = tries + 1
      if tries <= times then
        vim.schedule(function()
          cb("EPERM: operation not permitted: " .. path)
          if while_waiting then while_waiting() end
        end)
        return
      end
      return open(path, flags, mode, cb)
    end, function()
      load()
    end)
    package.loaded["gopath.truncated.index_file"] = index_file
    return tries
  end

  H.check("load: a file that is being replaced is opened again, not given up", function()
    with_file(function(file, root)
      put(file, encoded({ "/r/a.lua" }, { root }))
      with_builds(function(builds)
        local tries = load_held(3, function()
          H.eq(cache._get_state().unusable, false, "no verdict while there are tries left")
          H.eq(builds.n, 0, "and no rebuild")
        end)
        H.eq(tries, 4)
        H.same(cache._get_state().paths, { "/r/a.lua" })
        let_turn(5)
        H.eq(builds.n, 0)
      end)
    end)
  end)

  H.check("load: a file that stays locked asks for one rebuild in the end", function()
    with_file(function(file, root)
      put(file, encoded({ "/r/a.lua" }, { root }))
      with_builds(function(builds)
        local notes = H.capture_notify(function()
          H.eq(load_held(1000), 25)
          let_turn(5)
        end)
        H.match(H.notify_text(notes), "EPERM")
        H.eq(builds.n, 1)
      end)
    end)
  end)

  H.check("load: setup() with other roots meanwhile drops the old index", function()
    local other = H.tmpdir()
    with_file(function(file, root)
      local other_file = file .. ".other.json"
      put(file, encoded(list(MANY, "a"), { root }))
      put(other_file, encoded({ "/r/other.lua" }, { other }))
      local seen
      local config = cache._get_config()
      with_held_load(function(held)
        cache.ready(function()
          seen = cache._get_state().paths
        end)
        config.scan_roots, config.cache_file = { other }, other_file
        H.is_nil(seen, "still loading")
        held.release()
        wait(function()
          return seen ~= nil
        end, "the caller heard back")
      end)
      H.same(seen, { "/r/other.lua" }, "with the index of the new roots")
      config.scan_roots = { root }
    end)
  end)

  H.check("load: a build that ends first is not overwritten", function()
    with_file(function(file, root)
      H.write(root .. "/Fresh.lua", { "" })
      put(file, encoded(list(MANY, "a"), { root }))
      local loaded, built = false, false
      with_held_load(function(held)
        cache.ready(function()
          loaded = true
        end)
        -- the load has the old list in hand before the build replaces the file
        held.read()
        cache.build_async(function()
          built = true
        end)
        wait(function()
          return built
        end, "the build ended")
        H.eq(loaded, false, "and before the load")
        held.release()
        H.eq(loaded, true)
      end)
      local state = cache._get_state()
      H.eq(#state.paths, 1)
      H.match(state.paths[1], "Fresh%.lua$")
      H.eq(#require("lib.nvim.fs.json").read(file).paths, 1, "and it is what is on disk")
    end)
  end)

  H.check("load: a caller that cannot wait has its answer at once, also meanwhile", function()
    with_file(function(file, root)
      put(file, encoded(list(MANY, "a"), { root }))
      local loaded = false
      with_held_load(function(held)
        cache.ready(function()
          loaded = true
        end)
        H.eq(loaded, false)
        H.same(cache.search("d007/File_7.lua"), { "/r/a/d007/File_7.lua" })
        local paths = cache._get_state().paths
        held.release()
        H.eq(loaded, true)
        H.truthy(cache._get_state().paths == paths, "the list in use is not exchanged for its twin")
      end)
    end)
  end)

  -- ── the first jump of a session ────────────────────────────────────────────

  ---Run `fn` with the cursor on a cut path whose file only the index knows. The live search finds nothing.
  ---@param fn fun(t: { target: string, opened: string[], searched: integer, commands: table, notes: fun(): string })
  local function with_cut_path(fn)
    with_file(function(file, root)
      local target = root .. "/deep/er/Target_file.lua"
      local second = root .. "/deep/er/Second_file.lua"
      H.write(target, { "" })
      H.write(second, { "" })
      local paths = list(MANY, "a")
      paths[#paths + 1], paths[#paths + 2] = target, second
      put(file, encoded(paths, { root }))

      local t = { target = target, second = second, opened = {}, searched = 0 }
      H.with_modules({
        ["gopath.open"] = {
          open = function(res)
            t.opened[#t.opened + 1] = res.exists and res.path or ("missing " .. res.path)
          end,
        },
        ["gopath.truncated.finder"] = {
          find_async = function(_, _, on_done)
            t.searched = t.searched + 1
            vim.schedule(function()
              on_done({})
            end)
          end,
        },
      }, function()
        t.commands = require("gopath.commands")
        H.buf({ "see ...er/Target_file.lua", "and ...er/Second_file.lua", "" })
        H.cursor_on(1, "Target")
        t.notes = H.capture_notify(function()
          fn(t)
        end)
      end, { unload = { "gopath.commands" } })
    end)
  end

  H.check("first jump: it waits for the index, and finds the file", function()
    with_cut_path(function(t)
      t.commands.goto_at_cursor("edit")
      H.same(t.opened, {}, "the call returns first")
      wait(function()
        return #t.opened > 0
      end, "the jump came")
      H.same(t.opened, { t.target })
      H.eq(t.searched, 0, "without the live search")
      H.cursor_on(2, "Second")
      t.commands.goto_at_cursor("edit")
      wait(function()
        return #t.opened > 1
      end, "the next jump came")
      H.same(t.opened, { t.target, t.second })
    end)
  end)

  H.check("first jump: a probe waits as well", function()
    with_cut_path(function(t)
      t.commands.probe_selection({ ask = false })
      H.same(t.opened, {})
      wait(function()
        return #t.opened > 0
      end, "the jump came")
      H.same(t.opened, { t.target })
      H.eq(t.searched, 0)
    end)
  end)

  H.check("first jump: a second one meanwhile takes its place", function()
    with_cut_path(function(t)
      t.commands.goto_at_cursor("edit")
      H.cursor_on(2, "Second")
      t.commands.goto_at_cursor("edit")
      wait(function()
        return #t.opened > 0
      end, "the jump came")
      let_turn(20)
      H.same(t.opened, { t.second }, "one jump, the second")
    end)
  end)

  H.check("first jump: nothing opens when the cursor or the buffer is another by then", function()
    for _, leave in ipairs({
      function()
        H.cursor_on(2, "Second")
      end,
      function()
        H.buf({ "...er/Second_file.lua" })
      end,
    }) do
      with_cut_path(function(t)
        t.commands.goto_at_cursor("edit")
        leave()
        load()
        let_turn(20)
        H.same(t.opened, {})
        H.eq(t.searched, 0)
      end)
    end
  end)

  H.check("first jump: the same question asked twice is answered once", function()
    with_cut_path(function(t)
      local notes = H.capture_notify(function()
        local heard, note = false, vim.notify
        vim.notify = function(...)
          heard = true
          note(...)
        end
        t.commands.check_under_cursor()
        t.commands.check_under_cursor()
        load()
        wait(function()
          return heard
        end, "the answer came")
        let_turn(20)
      end)
      local _, answers = H.notify_text(notes):gsub("exists: ", "")
      H.eq(answers, 1)
    end)
  end)

  H.check("first jump: resolve_at_cursor, which has to answer at once, still does", function()
    with_cut_path(function(t)
      local res = require("gopath.resolve").resolve_at_cursor({})
      H.eq(res and res.path, t.target)
    end)
  end)
end
