-- scripts/ci/specs/index_deleted_spec.lua
-- A file that was deleted after the index was built is no hit: it opened as an empty buffer, and the live search,
-- which knows better, was never asked.

---@param H table
return function(H)
  H.check("a deleted file of the index is not reported as existing", function()
    local gone = H.tmpdir() .. "/deep/gone_file.lua"
    H.with_modules({
      ["gopath.truncated.cache"] = {
        search = function()
          return { gone }
        end,
      },
    }, function()
      H.line_at("see deep/gone_file.lua now", "gone")
      local token = require("gopath.resolvers.common.filetoken").resolve()
      H.falsy(token and token.exists, "filetoken")
      H.is_nil(require("gopath.resolvers.common.linepath").resolve(), "linepath")
    end)
  end)

  ---Run `ask` with an index that answers `hits`, and wait for its answer.
  ---@param hits string[]
  ---@param ask fun(TS: table, on_done: fun(res: table|nil))
  ---@param finder table|nil  stands in for the live search
  ---@return table|nil res
  local function answer(hits, ask, finder)
    local done, res = false, nil
    H.with_modules({
      ["gopath.truncated.cache"] = {
        search = function()
          return hits
        end,
      },
      ["gopath.truncated.finder"] = finder or require("gopath.truncated.finder"),
    }, function()
      ask(require("gopath.resolvers.common.tailsearch"), function(r)
        done, res = true, r
      end)
      H.wait(function()
        return done
      end)
    end)
    H.truthy(done, "answered")
    return res
  end

  ---Both ways into the index that go on with the live search, over `roots`.
  ---@param roots string[]
  ---@return table<string, fun(TS: table, on_done: fun(res: table|nil))>
  local function ways(roots)
    return {
      resolve_async = function(TS, on_done)
        TS.resolve_async("deep/x.lua", { roots = roots }, on_done)
      end,
      probe = function(TS, on_done)
        TS.probe("deep/x.lua", { roots = roots, ask = false }, on_done)
      end,
    }
  end

  H.check("the live search answers when the hits of the index are gone", function()
    local root = vim.fs.normalize(H.tmpdir(), { expand_env = false })
    local file = H.write(root .. "/new/deep/x.lua", { "" })
    local other = H.write(root .. "/longer/other/deep/x.lua", { "" })
    H.mkdir(root .. "/dir")
    for name, ask in pairs(ways({ root .. "/new" })) do
      local gone = root .. "/deep/x.lua"
      H.eq((answer({ gone }, ask) or {}).path, file, name .. ": the file that is there now")
      H.eq((answer({ gone, other }, ask) or {}).path, other, name .. ": another hit that exists")
      H.eq((answer({ root .. "/dir" }, ask) or {}).path, file, name .. ": a folder is no file")
    end
    for name, ask in pairs(ways({ root .. "/dir" })) do
      H.is_nil(answer({ root .. "/deep/x.lua" }, ask), name .. ": nowhere")
    end
  end)

  H.check("a hit that exists is kept when the editor was busy before the search", function()
    local file = H.write(H.tmpdir() .. "/deep/x.lua", { "" })
    local live = {
      find_async = function()
        error("the hit of the index is there: no live search")
      end,
    }
    for name, ask in pairs(ways({})) do
      -- longer than the time limit of the check; the clock of the loop stands still meanwhile
      vim.uv.sleep(1200)
      H.eq((answer({ file }, ask, live) or {}).path, file, name)
    end
  end)

  H.check("a drive that does not answer is asked little and not waited for", function()
    local hits = {}
    for i = 1, 500 do
      hits[i] = ("/dead/%03d/deep/x.lua"):format(i)
    end
    local live = {
      find_async = function(_, _, on_done)
        on_done({ "/live/deep/x.lua" })
      end,
    }
    for name, ask in pairs(ways({})) do
      local asked = 0
      H.with_field(vim.uv, "fs_stat", function(_, cb)
        asked = asked + 1
        assert(cb, "the editor would stand still")
      end, function()
        H.eq((answer(hits, ask, live) or {}).path, "/live/deep/x.lua", name)
      end)
      H.eq(asked, 3, name .. ": questions under way")

      asked = 0
      H.with_field(vim.uv, "fs_stat", function(_, cb)
        asked = asked + 1
        vim.schedule(cb)
      end, function()
        H.eq((answer(hits, ask, live) or {}).path, "/live/deep/x.lua", name)
      end)
      H.eq(asked, 32, name .. ": questions in all")
    end
  end)
end
