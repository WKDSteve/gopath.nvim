-- scripts/ci/specs/index_save_spec.lua
-- Saving the path index (gopath.truncated.index_file, and `_save_to_disk` of gopath.truncated.cache) must not hold up
-- the editor: encoded and written in one go, the index of 22,000 files took 80 ms of the main loop, that of 300,000
-- more than a second. What counts is how much is done between two turns of the event loop, so the checks count turns
-- and paths; none of them looks at a clock.

---@param H table
return function(H)
  local cache = require("gopath.truncated.cache")
  local uv = vim.uv

  local MANY = 20000
  local AT_ONCE = 1000 -- paths handled between two turns of the loop

  ---@param n integer
  ---@param tag string
  ---@return string[]
  local function list(n, tag)
    local paths = {}
    for i = 1, n do
      paths[i] = ('/r/%s/d%03d/file "%d" ü.lua'):format(tag, i % 100, i)
    end
    return paths
  end

  ---Run `fn(file, dir)` with the index stored as `file` in a directory of its own, and whatever `fn` does to the
  ---state undone afterwards.
  ---@param fn fun(file: string, dir: string)
  local function with_file(fn)
    local dir, root = H.tmpdir(), H.tmpdir()
    local file = dir .. "/gopath_fs_cache_aaaaaaaa.json"
    cache.setup({ roots = { root } })
    local state = cache._get_state()
    H.with_field(cache._get_config(), "cache_file", file, function()
      state.saved = nil
      fn(file, dir)
    end)
    state.paths, state.norm, state.saved, state.last_built = {}, {}, nil, nil
  end

  ---The index in `file`; fails unless it is one whole JSON object.
  ---@param file string
  ---@return table
  local function read(file)
    local fd = assert(io.open(file, "rb"))
    local text = fd:read("*a")
    fd:close()
    return vim.json.decode(text)
  end

  ---@param dir string
  ---@return string[]
  local function names(dir)
    local found = {}
    for name in vim.fs.dir(dir) do
      found[#found + 1] = name
    end
    table.sort(found)
    return found
  end

  ---Run `fn(turns)` with a counter of the event loop's turns.
  ---@param fn fun(turns: { n: integer })
  local function with_turns(fn)
    local turns = { n = 0 }
    local prepare = assert(uv.new_prepare())
    prepare:start(function()
      turns.n = turns.n + 1
    end)
    local ok, err = pcall(fn, turns)
    prepare:close()
    if not ok then error(err, 0) end
  end

  ---@param done fun(): boolean
  ---@param what string
  local function wait(done, what)
    H.truthy(vim.wait(20000, done, 1), what)
  end

  H.check("save: a large index is written in pieces, with the loop turning in between", function()
    with_file(function(file, dir)
      with_turns(function(turns)
        local state = cache._get_state()
        state.paths, state.last_built = list(MANY, "a"), 1234
        local encode, per_turn = vim.json.encode, {}
        local written
        H.with_field(vim.json, "encode", function(value, ...)
          if type(value) == "table" then per_turn[turns.n] = (per_turn[turns.n] or 0) + #value end
          return encode(value, ...)
        end, function()
          cache._save_to_disk(function(ok)
            written = ok
          end)
          H.eq(uv.fs_stat(file), nil, "the call returns before the file is there")
          wait(function()
            return written ~= nil
          end, "the save finished")
        end)
        H.eq(written, true)

        local most, total = 0, 0
        for _, n in pairs(per_turn) do
          most, total = math.max(most, n), total + n
        end
        H.truthy(total >= MANY, "every path went through the encoder, got " .. total)
        H.truthy(most <= AT_ONCE + 1, "paths encoded in one turn: " .. most)

        local index = read(file)
        H.truthy(vim.deep_equal(index.paths, state.paths), "every path, in order")
        H.eq(index.last_built, 1234)
        H.eq(index.version, 1)
        H.same(index.scan_roots, cache._get_config().scan_roots)
        H.same(names(dir), { vim.fs.basename(file) }, "no temp file stays")
      end)
    end)
  end)

  H.check("save: an index of nothing and one of a single path are valid files too", function()
    with_file(function(file)
      for _, paths in ipairs({ {}, { "/r/one.lua" }, list(1000, "a"), list(1001, "b") }) do
        cache._get_state().paths = paths
        local written
        cache._save_to_disk(function(ok)
          written = ok
        end)
        wait(function()
          return written ~= nil
        end, "the save finished")
        H.truthy(vim.deep_equal(read(file).paths, paths), #paths .. " paths")
      end
    end)
  end)

  H.check("build: collecting the paths of a scan gives the loop back as well", function()
    local root = H.tmpdir()
    local per_dir, dirs = 100, 40
    for d = 1, dirs do
      local dir = ("%s/d%02d"):format(root, d)
      vim.fn.mkdir(dir, "p")
      for i = 1, per_dir do
        assert(uv.fs_close(assert(uv.fs_open(dir .. "/F" .. i .. ".lua", "w", 420))))
      end
    end
    with_file(function()
      cache._get_config().scan_roots = { root }
      with_turns(function(turns)
        local lower, per_turn = string.lower, {}
        local done
        H.with_field(string, "lower", function(s)
          per_turn[turns.n] = (per_turn[turns.n] or 0) + 1
          return lower(s)
        end, function()
          cache.build_async(function(ok)
            done = ok
          end)
          wait(function()
            return done ~= nil
          end, "the build finished")
        end)
        local state = cache._get_state()
        H.eq(#state.paths, per_dir * dirs)
        H.eq(
          state.norm[1],
          (state.paths[1]:gsub("\\", "/"):lower()),
          "the mirror belongs to the list"
        )
        H.eq(#state.norm, #state.paths)
        local most = 0
        for _, n in pairs(per_turn) do
          most = math.max(most, n)
        end
        H.truthy(most <= AT_ONCE + 100, "paths handled in one turn: " .. most)
      end)
    end)
  end)

  H.check("build: thousands of directories come in sorted order", function()
    -- more than one sorted run has to be merged, the last one being short
    local root = H.tmpdir()
    for i = 1, 2300 do
      local dir = ("%s/d%04d"):format(root, i)
      assert(uv.fs_mkdir(dir, 493))
      assert(uv.fs_close(assert(uv.fs_open(dir .. "/f.lua", "w", 420))))
    end
    with_file(function()
      cache._get_config().scan_roots = { root }
      local done
      cache.build_async(function(ok)
        done = ok
      end)
      wait(function()
        return done ~= nil
      end, "the build finished")
      local paths = cache._get_state().paths
      H.eq(#paths, 2300)
      for i = 1, #paths do
        local dir = paths[i]:match("d%d%d%d%d")
        if dir ~= ("d%04d"):format(i) then error(("path %d is %s"):format(i, paths[i])) end
      end
    end)
  end)

  H.check(
    "save: an index that changes meanwhile is saved after the running one, never mixed",
    function()
      with_file(function(file, dir)
        local state = cache._get_state()
        local first, second, third = list(MANY, "a"), list(MANY + 500, "b"), list(MANY - 500, "c")
        local order, on_disk = {}, nil

        state.paths, state.last_built = first, 1
        cache._save_to_disk(function()
          order[#order + 1] = "first"
          on_disk = read(file)
        end)
        state.paths, state.last_built = second, 2
        cache._save_to_disk(function()
          order[#order + 1] = "second"
        end)
        state.paths, state.last_built = third, 3
        cache._save_to_disk(function()
          order[#order + 1] = "third"
        end)
        wait(function()
          return #order == 3
        end, "every caller heard back")

        H.same(order, { "first", "second", "third" })
        H.eq(on_disk.last_built, 1)
        H.truthy(vim.deep_equal(on_disk.paths, first), "the first index is whole")
        local final = read(file)
        H.eq(final.last_built, 3)
        H.truthy(vim.deep_equal(final.paths, third), "and the newest one is on disk in the end")
        H.same(names(dir), { vim.fs.basename(file) })
      end)
    end
  )

  H.check("save: whoever reads during saves of two editors finds one whole index", function()
    with_file(function(file, dir)
      local index_file = require("gopath.truncated.index_file")
      local a, b = list(MANY, "a"), list(MANY / 2, "b")
      local left, reads, next_read = 1, 0, 0
      index_file.write(file, { paths = a, scan_roots = {}, version = 1 }, function()
        left = 0
      end)
      wait(function()
        return left == 0
      end, "there is an index to read")
      left = 6
      for _ = 1, 3 do
        for _, paths in ipairs({ a, b }) do
          index_file.write(file, { paths = paths, scan_roots = {}, version = 1 }, function(ok, err)
            H.eq(ok, true, tostring(err))
            left = left - 1
          end)
        end
      end
      wait(function()
        -- a reader without a pause has the file open most of the time, and Windows replaces no open file
        if uv.hrtime() < next_read then return left == 0 end
        -- Windows opens no file in the moment it is being replaced: that reader finds nothing, never a part
        local fd = io.open(file, "rb")
        if fd then
          fd:close()
          local got, index = pcall(read, file)
          if not got and tostring(index):find("Permission denied", 1, true) then
            return left == 0
          end
          H.truthy(got, tostring(index))
          local paths = index.paths
          H.truthy(#paths == #a or #paths == #b, "a whole list, got " .. #paths)
          H.truthy(vim.deep_equal(paths, #paths == #a and a or b), "of one editor")
          reads = reads + 1
          next_read = uv.hrtime() + 20e6
        end
        return left == 0
      end, "every write finished")
      H.truthy(reads > 0, "the file was read meanwhile")
      H.same(names(dir), { vim.fs.basename(file) })
    end)
  end)

  H.check("save: a target that is in use for a moment is replaced once it is free", function()
    with_file(function(file, dir)
      H.write(file, { '{"paths":["/r/old.lua"],"scan_roots":[],"version":1}' })
      local rename, tries, written = uv.fs_rename, 0, nil
      local free_at = uv.hrtime() + 1.2e9 -- a second and a bit: a virus scanner takes its time
      -- in the module the function is wrapped when it loads
      package.loaded["gopath.truncated.index_file"] = nil
      H.with_field(uv, "fs_rename", function(from, to, cb)
        tries = tries + 1
        if uv.hrtime() < free_at then
          vim.schedule(function()
            cb("EPERM: operation not permitted: " .. from)
          end)
          return
        end
        return rename(from, to, cb)
      end, function()
        require("gopath.truncated.index_file").write(
          file,
          { paths = { "/r/new.lua" }, scan_roots = {}, version = 1 },
          function(ok)
            written = ok
          end
        )
        wait(function()
          return written ~= nil
        end, "the save finished")
      end)
      package.loaded["gopath.truncated.index_file"] = nil
      H.eq(written, true)
      H.truthy(tries > 2 and tries < 20, "tried again, less and less often: " .. tries)
      H.same(read(file).paths, { "/r/new.lua" })
      H.same(names(dir), { vim.fs.basename(file) })
    end)
  end)

  H.check("save: quitting meanwhile leaves the index of before and no temp file", function()
    with_file(function(file, dir)
      H.write(file, { '{"paths":["/r/old.lua"],"scan_roots":[],"version":1}' })
      require("gopath.bindings.autocmds").setup({})
      with_turns(function(turns)
        cache._get_state().paths = list(MANY, "a")
        local called = false
        cache._save_to_disk(function()
          called = true
        end)
        cache._save_to_disk()
        wait(function()
          return #names(dir) == 2
        end, "the save is under way")
        vim.api.nvim_exec_autocmds("VimLeavePre", { group = "GopathIndexSaveAbort" })
        H.same(names(dir), { vim.fs.basename(file) }, "gone at once: the editor does not wait")

        local at = turns.n
        wait(function()
          return turns.n > at + 50
        end, "the loop went on")
        H.same(names(dir), { vim.fs.basename(file) }, "and nothing comes back")
        H.same(read(file).paths, { "/r/old.lua" })
        H.eq(called, false)
      end)
    end)
  end)

  H.check("save: an error half-way is reported, and the index of before stays", function()
    with_file(function(file, dir)
      H.write(file, { '{"paths":["/r/old.lua"],"scan_roots":[],"version":1}' })
      cache._get_state().paths = list(MANY, "a")
      local encode, calls, written = vim.json.encode, 0, nil
      local notes = H.capture_notify(function()
        H.with_field(vim.json, "encode", function(...)
          calls = calls + 1
          if calls == 8 then error("no more") end
          return encode(...)
        end, function()
          cache._save_to_disk(function(ok)
            written = ok
          end)
          wait(function()
            return written ~= nil
          end, "the save finished")
        end)
      end)
      H.eq(written, false)
      H.match(H.notify_text(notes), "Failed to write cache file")
      H.match(H.notify_text(notes), "no more")
      H.same(read(file).paths, { "/r/old.lua" })
      H.same(names(dir), { vim.fs.basename(file) })
    end)
  end)
end
