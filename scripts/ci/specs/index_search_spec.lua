-- scripts/ci/specs/index_search_spec.lua
-- A lookup in the path index (`search_first` of gopath.truncated.cache) asks for up to six ends of a path. One after the
-- other, each took 165 ms at 300,000 paths when it found nothing, and the editor waited. Now it is one pass, and the
-- commands do it in pieces. What is found must not change: the old way is kept here to compare with (with one rule since: an end of a path
-- begins at a separator, index_boundary_spec.lua).

---@param H table
return function(H)
  local cache = require("gopath.truncated.cache")
  local uv = vim.uv

  local MANY = 120000
  local AT_ONCE = 40000 -- paths looked at between two turns of the loop

  ---Run `fn` with `paths` as the index, and no cache file.
  ---@param paths string[]
  ---@param fn fun()
  local function with_index(paths, fn)
    cache.setup({ roots = { H.tmpdir() } })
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

  ---`search` as it was before, for one tail.
  ---@param paths string[]
  ---@param tail string
  ---@return string[]
  local function old_search(paths, tail)
    local normalized_tail = tail:gsub("\\", "/"):lower()
    local tail_parts = vim.split(normalized_tail, "/", { trimempty = true })
    local tail_len = #normalized_tail
    local last_part = (#tail_parts > 1) and tail_parts[#tail_parts] or nil
    local matches = {}
    local other_case, exact = {}, false
    local raw_tail = tail:gsub("\\", "/")
    for i = 1, #paths do
      local normalized_path = paths[i]:gsub("\\", "/"):lower()
      if
        #normalized_path >= tail_len
        and normalized_path:sub(-tail_len) == normalized_tail
        and (
          normalized_path:sub(-tail_len - 1, -tail_len - 1) == "/"
          or normalized_tail:sub(1, 1) == "/"
        )
      then
        matches[#matches + 1] = paths[i]
        if paths[i]:gsub("\\", "/"):sub(-tail_len) == raw_tail then
          exact = true
        else
          other_case[#matches] = true
        end
      elseif last_part and normalized_path:find(last_part, 1, true) then
        local path_parts = vim.split(normalized_path, "/", { trimempty = true })
        local tail_idx = 1
        for _, part in ipairs(path_parts) do
          if tail_idx <= #tail_parts and part == tail_parts[tail_idx] then
            tail_idx = tail_idx + 1
          end
        end
        if tail_idx > #tail_parts then matches[#matches + 1] = paths[i] end
      end
    end
    if exact and next(other_case) then
      local kept = {}
      for i, p in ipairs(matches) do
        if not other_case[i] then kept[#kept + 1] = p end
      end
      return kept
    end
    return matches
  end

  ---@param paths string[]
  ---@param tails string[]
  ---@return string[] hits
  ---@return integer at  which tail had them, 0 for none
  local function old_first(paths, tails)
    for i, tail in ipairs(tails) do
      local hits = old_search(paths, tail)
      if #hits > 0 then return hits, i end
    end
    return {}, 0
  end

  ---@param done fun(): boolean
  ---@param what string
  local function wait(done, what)
    H.truthy(vim.wait(20000, done, 1), what)
  end

  H.check("lookup: finds what the old search found, in the same order", function()
    local seed = 11
    local function random(n)
      seed = (seed * 1103515245 + 12345) % 2147483648
      return math.floor(seed / 65536) % n + 1
    end
    -- few names, so that every kind of match happens: whole, in order with gaps, another case, a part of a name
    local names =
      { "a", "A", "b", "lua", "Lua", "x.lua", "X.lua", "ax.lua", "init.lua", ".x", "a b", "$c" }
    local signs = { "/", "/", "/", "/", "/", "/", "/", "\\", "//" }
    local function some_path(most)
      local text = names[random(#names)]
      for _ = 2, random(most) do
        text = text .. signs[random(#signs)] .. names[random(#names)]
      end
      return text
    end
    local TS = require("gopath.resolvers.common.tailsearch")
    local which, compared = {}, 0
    for _ = 1, 200 do
      local paths = {}
      for i = 1, random(40) do
        paths[i] = "/" .. some_path(6)
      end
      with_index(paths, function()
        for _ = 1, 10 do
          local tail = some_path(6)
          local lists =
            { TS.suffix_candidates(tail, 6), { tail }, { "/" .. tail }, { tail .. "/" } }
          lists[5] = { some_path(3), some_path(3), "" } -- tails that are not the ends of one path
          for _, tails in ipairs(lists) do
            local expected, at = old_first(paths, tails)
            local got = cache.search_first(tails)
            if not vim.deep_equal(got, expected) then
              error(
                ("tails %s in %s: expected %s, got %s"):format(
                  vim.inspect(tails),
                  vim.inspect(paths),
                  vim.inspect(expected),
                  vim.inspect(got)
                )
              )
            end
            which[at], compared = true, compared + 1
          end
        end
      end)
    end
    H.eq(compared, 10000)
    for at = 0, 6 do
      H.truthy(which[at], "a lookup answered by tail " .. at .. " is among them")
    end
  end)

  ---@param extra string[]
  ---@return string[]
  local function large(extra)
    local paths = {}
    for i = 1, MANY do
      paths[i] = ("/r/d%03d/File_%d.lua"):format(i % 100, i)
    end
    -- spread over the list, so that they come in different pieces
    for i, p in ipairs(extra) do
      paths[math.floor(MANY * i / (#extra + 1))] = p
    end
    return paths
  end

  H.check("lookup: a large index is looked through in pieces, with the same answer", function()
    local extra =
      { "/r/z/c/needle.lua", "/r/b/z/c/needle.lua", "/r/q/needle.lua", "/r/b/c/needle.lua" }
    local paths = large(extra)
    with_index(paths, function()
      for _, tails in ipairs({
        { "a/b/c/needle.lua", "b/c/needle.lua", "c/needle.lua", "needle.lua" },
        { "a/b/nothing.lua", "b/nothing.lua", "nothing.lua" },
        { "d007/File_7.lua", "File_7.lua" },
      }) do
        local turns, per_turn = 0, {}
        local prepare = assert(uv.new_prepare())
        prepare:start(function()
          turns = turns + 1
        end)
        local got
        -- the list as it is read: a path is counted when the lookup takes it
        local norm = cache._get_state().norm
        local proxy = newproxy(true)
        getmetatable(proxy).__index = function(_, i)
          per_turn[turns] = (per_turn[turns] or 0) + 1
          return norm[i]
        end
        getmetatable(proxy).__len = function()
          return #norm
        end
        H.with_field(cache._get_state(), "norm", proxy, function()
          cache.search_first_async(tails, function(hits)
            got = hits
          end)
          H.eq(got, nil, "the call returns first")
          wait(function()
            return got ~= nil
          end, "answered")
        end)
        prepare:close()
        local most = 0
        for _, n in pairs(per_turn) do
          most = math.max(most, n)
        end
        H.truthy(most <= AT_ONCE * 1.1, "paths in one turn: " .. most)
        H.same(got, (old_first(paths, tails)))
      end
    end)
  end)

  H.check("lookup: an index that is replaced meanwhile changes nothing in the answer", function()
    local paths = large({ "/r/a/needle.lua", "/r/b/needle.lua" })
    with_index(paths, function()
      local got
      cache.search_first_async({ "needle.lua" }, function(hits)
        got = hits
      end)
      local state = cache._get_state()
      state.paths, state.norm = { "/new/needle.lua" }, { "/new/needle.lua" }
      wait(function()
        return got ~= nil
      end, "answered")
      H.same(got, { "/r/a/needle.lua", "/r/b/needle.lua" })
    end)
  end)

  H.check("lookup: a small index is answered on the spot", function()
    with_index({ "/r/a.lua" }, function()
      local got
      cache.search_first_async({ "a.lua" }, function(hits)
        got = hits
      end)
      H.same(got, { "/r/a.lua" })
      local left, res = cache.deferred({}, function()
        return cache.search("a.lua")
      end)
      H.eq(left, nil)
      H.same(res, { "/r/a.lua" })
    end)
  end)

  -- ── jumps ──────────────────────────────────────────────────────────────────

  ---Run `fn` with two cut paths in the buffer whose files a large index knows. The live search finds nothing.
  ---@param fn fun(t: { target: string, second: string, opened: string[], searched: integer, commands: table })
  local function with_cut_paths(fn)
    local root = H.tmpdir()
    local t = { opened = {}, searched = 0 }
    t.target = H.write(root .. "/deep/er/Target_file.lua", { "" })
    t.second = H.write(root .. "/deep/er/Second_file.lua", { "" })
    with_index(large({ t.target, t.second }), function()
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
        H.capture_notify(function()
          fn(t)
        end)
      end, { unload = { "gopath.commands" } })
    end)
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

  H.check("jump: it opens the file once the index has answered", function()
    for _, jump in ipairs({ "goto_at_cursor", "probe_selection" }) do
      with_cut_paths(function(t)
        t.commands[jump](jump == "probe_selection" and { ask = false } or "edit")
        H.same(t.opened, {}, jump .. " returns first")
        wait(function()
          return #t.opened > 0
        end, "the jump came")
        H.same(t.opened, { t.target })
        H.eq(t.searched, 0, "without the live search")
      end)
    end
  end)

  H.check("jump: a second one meanwhile takes its place", function()
    for _, first in ipairs({ "goto_at_cursor", "probe_selection" }) do
      for _, then_ in ipairs({ "goto_at_cursor", "probe_selection" }) do
        for _, moved in ipairs({ true, false }) do
          with_cut_paths(function(t)
            t.commands[first](first == "probe_selection" and { ask = false } or "edit")
            if moved then H.cursor_on(2, "Second") end
            t.commands[then_](then_ == "probe_selection" and { ask = false } or "edit")
            wait(function()
              return #t.opened > 0
            end, "the jump came")
            let_turn(60)
            H.same(t.opened, { moved and t.second or t.target }, first .. ", then " .. then_)
          end)
        end
      end
    end
  end)

  H.check("jump: nothing opens when the user has gone elsewhere by then", function()
    for _, jump in ipairs({ "goto_at_cursor", "probe_selection" }) do
      for what, leave in pairs({
        cursor = function()
          H.cursor_on(2, "Second")
        end,
        buffer = function()
          H.buf({ "...er/Second_file.lua" })
        end,
      }) do
        with_cut_paths(function(t)
          t.commands[jump](jump == "probe_selection" and { ask = false } or "edit")
          leave()
          let_turn(120)
          H.same(t.opened, {}, jump .. ", another " .. what)
          H.eq(t.searched, 0)
        end)
      end
    end
  end)

  H.check("jump: resolve_at_cursor, which has to answer at once, still does", function()
    with_cut_paths(function(t)
      local res = require("gopath.resolve").resolve_at_cursor({})
      H.eq(res and res.path, t.target)
    end)
  end)
end
