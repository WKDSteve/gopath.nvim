---@module 'gopath.resolvers.common.tailsearch'
---@brief Resolve path tokens by suffix-searching the filesystem.
--- Works for partial, relative, and truncated paths (with or without "..." prefix)
--- by matching path tails against multiple search roots via vim.fs.find.
---
--- Modes:
---   resolve_cached(tail, opts) → GopathResult|nil  -- pipeline fast path, cache only (never blocks)
---   resolve_async(tail, opts, on_done, on_live_start) -- cache → async live walk (non-blocking)
---   resolve_sync(tail, opts) → GopathResult|nil    -- cache → blocking vim.fs.find (direct callers)
---   probe(raw, opts, on_done)                       -- for commands (async, with vim.ui.select)

local M = {}
local uv = vim.uv or vim.loop

-- ── Internal helpers ─────────────────────────────────────────────────────────

---Normalize a path via `vim.fs.normalize`, falling back to the raw input on error.
---
---`vim.fs.normalize` only rewrites backslash separators to "/" on Windows
---itself -- on Linux it leaves them as literal characters, so a
---backslash-spelled and a forward-slash-spelled cache entry for the same
---file would otherwise survive deduplication as two distinct strings.
---@internal
---@param p any
---@return string
local function normalize(p)
  if type(p) ~= "string" then return "" end
  local ok, r = pcall(vim.fs.normalize, (p:gsub("\\", "/")), { expand_env = false })
  return (ok and r) or p
end

---Return true when `p` exists and is a directory.
---@internal
---@param p any
---@return boolean
local function is_dir(p)
  if type(p) ~= "string" or p == "" then return false end
  local st = uv.fs_stat(p)
  return st ~= nil and st.type == "directory"
end

---Join two path segments, preferring `vim.fs.joinpath` when available.
---@internal
---@param a string
---@param b string
---@return string
local function join(a, b)
  if vim.fs.joinpath then return vim.fs.joinpath(a, b) end
  return a:gsub("/+$", "") .. "/" .. b:gsub("^/+", "")
end

---Resolve the git repository root for `dir` by walking up for a `.git`
---marker (`lib.nvim.fs.find_root`), NOT by shelling out to `git rev-parse`.
---
---The old call was a synchronous subprocess spawn on the main loop, up to
---twice per `guess_roots()`, with no timeout -- a stalled git (network
---drive, lock contention) froze Neovim with no way out. `truncated/cache.lua`
---made the same swap first, for the same reason; see its comment there.
---@internal
---@param dir string
---@return string|nil
local function git_root(dir)
  if not is_dir(dir) then return nil end
  local ok, find_root = pcall(require, "lib.nvim.fs.find_root")
  if not ok then return nil end
  local ok_find, root = pcall(function()
    return find_root({ markers = { ".git" } }).find(dir)
  end)
  return (ok_find and root) or nil
end

---Return true when `abs` ends with `tail` on a path-separator boundary.
---@internal
---@param abs string
---@param tail string
---@return boolean
local function path_ends_with(abs, tail)
  if type(abs) ~= "string" or type(tail) ~= "string" then return false end
  abs = abs:gsub("\\", "/")
  tail = tail:gsub("\\", "/")
  if #tail > #abs then return false end
  if abs:sub(-#tail) ~= tail then return false end
  if #abs == #tail then return true end
  return abs:sub(#abs - #tail, #abs - #tail) == "/"
end

---False when `truncated.live_search_fallback = false`: then only the index answers, a miss walks no folder.
---@internal
---@return boolean
local function live_search_enabled()
  local truncated = require("gopath.config").get().truncated
  return not (truncated and truncated.live_search_fallback == false)
end

-- ── Public utilities ─────────────────────────────────────────────────────────

---Collect sensible search roots in priority order.
---bufdir → cwd → git root → stdpath config/data/cache → extra
---@param extra string[]|nil  additional roots from config
---@return string[]
function M.guess_roots(extra)
  local seen, out = {}, {}
  local function add(p)
    if type(p) ~= "string" or p == "" then return end
    local k = normalize(p)
    if not seen[k] and is_dir(p) then
      seen[k] = true
      out[#out + 1] = p
    end
  end

  local cwd = (uv.cwd and uv.cwd()) or vim.fn.getcwd()
  local bufname = vim.api.nvim_buf_get_name(0)
  if bufname and bufname ~= "" then add(vim.fs.dirname(bufname)) end
  add(cwd)
  local g = (bufname ~= "" and git_root(vim.fs.dirname(bufname))) or git_root(cwd)
  if g then add(g) end
  for _, sp in ipairs({ "config", "data", "cache" }) do
    local p = vim.fn.stdpath(sp)
    if type(p) == "string" then add(p) end
  end
  if extra then
    for _, p in ipairs(extra) do
      add(p)
    end
  end
  return out
end

---Build suffix candidates from `tail`, longest-first.
--- e.g. "a/b/c.lua" → { "a/b/c.lua", "b/c.lua", "c.lua" }
---@param tail string
---@param max_components integer
---@return string[]
function M.suffix_candidates(tail, max_components)
  local segs = {}
  for s in tail:gmatch("[^/]+") do
    if s ~= "" then segs[#segs + 1] = s end
  end
  local n = #segs
  if n == 0 then return {} end
  local maxc = math.max(1, math.min(max_components or 6, n))
  local out = {}
  for k = maxc, 1, -1 do
    out[#out + 1] = table.concat(segs, "/", n - k + 1, n)
  end
  return out
end

---Search `roots` for files whose path ends with `tail`.
---@param tail   string
---@param roots  string[]
---@param limit  integer
---@return string[]  normalized absolute paths
function M.find_by_tail(tail, roots, limit)
  local results, total = {}, 0
  local max = math.max(1, limit or 100)
  for _, r in ipairs(roots) do
    local ok, hits = pcall(vim.fs.find, function(name, path)
      return path_ends_with(join(path, name), tail)
    end, { path = r, type = "file", limit = max })
    if ok and type(hits) == "table" then
      for _, p in ipairs(hits) do
        results[#results + 1] = normalize(p)
        total = total + 1
        if total >= max then return results end
      end
    end
  end
  return results
end

---Pick the shortest (= most specific) path.
---@param matches string[]
---@return string|nil
function M.pick_best(matches)
  local best, blen = nil, math.huge
  for _, m in ipairs(matches) do
    if #m < blen then
      best, blen = m, #m
    end
  end
  return best
end

---@internal
---@param hits any  what the index answered
---@return string[]  normalized absolute paths
local function normalize_hits(hits)
  local out = {}
  for _, p in ipairs(type(hits) == "table" and hits or {}) do
    out[#out + 1] = normalize(p)
  end
  return require("lib.lua.tables").dedup_list(out)
end

---The index hits of the first of `suffixes` that has any: the longest (most specific) comes first, so an over-broad
---single-filename match is only taken when nothing else is there.
---@internal
---@param suffixes string[]  longest first
---@return string[]  normalized absolute paths
local function first_in_cache(suffixes)
  local ok, cache = pcall(require, "gopath.truncated.cache")
  if not ok or #suffixes == 0 then return {} end
  local ok_search, hits = pcall(cache.search_first, suffixes)
  return ok_search and normalize_hits(hits) or {}
end

---`first_in_cache` without holding up the editor.
---@internal
---@param suffixes string[]  longest first
---@param on_done fun(hits: string[])  normalized absolute paths
local function first_in_cache_async(suffixes, on_done)
  local ok, cache = pcall(require, "gopath.truncated.cache")
  if not ok or #suffixes == 0 then return on_done({}) end
  cache.search_first_async(suffixes, function(hits)
    on_done(normalize_hits(hits))
  end)
end

---Look up `tail` in the in-memory truncated-path cache (instant, non-blocking).
---Tries path suffixes longest-first so a truncated leading segment (e.g. the
---"...a" fragment left of "AppData") is dropped until a match is found.
---Returns an empty list when the cache is disabled, empty, or still building.
---@param tail string
---@param max_components integer|nil  longest suffix to try (default 6)
---@return string[]  normalized absolute paths
function M.cache_lookup(tail, max_components)
  if type(tail) ~= "string" or tail == "" then return {} end
  return first_in_cache(M.suffix_candidates(tail, max_components or 6))
end

-- Limits for `existing`: a path on a dead network drive answers after many seconds, and holds one of libuv's four
-- threads until then. So few questions at once, few in all, and no waiting for the last of them.
local MAX_CHECKS = 32
local CHECKS_AT_ONCE = 3
local CHECK_TIMEOUT_MS = 1000

---The index hits that are files on disk; the index is up to one refresh old. The shortest `MAX_CHECKS` are asked for,
---without blocking. When one of them exists, the hits beyond that number are kept unasked; when none does (or none
---answers in time), nothing is.
---@internal
---@param hits string[]
---@param on_done fun(kept: string[])  called once, on the main loop
local function existing(hits, on_done)
  local order = {}
  for i = 1, #hits do
    order[i] = i
  end
  table.sort(order, function(a, b)
    if #hits[a] ~= #hits[b] then return #hits[a] < #hits[b] end
    return a < b
  end)

  local count = math.min(#order, MAX_CHECKS)
  local is_file = {} ---@type table<integer, boolean>
  local asked, answered, done = 0, 0, false
  local timer = uv.new_timer()

  local function finish()
    if done then return end
    done = true
    if timer then
      timer:stop()
      timer:close()
    end
    local unasked = {}
    for i = count + 1, #order do
      unasked[order[i]] = true
    end
    local kept = {}
    if next(is_file) then
      for i, path in ipairs(hits) do
        if is_file[i] or unasked[i] then kept[#kept + 1] = path end
      end
    end
    vim.schedule(function()
      on_done(kept)
    end)
  end

  local function ask()
    if done or asked >= count then return end
    asked = asked + 1
    local i = order[asked]
    uv.fs_stat(hits[i], function(_, st)
      if done then return end
      if st and st.type == "file" then is_file[i] = true end
      answered = answered + 1
      if answered == count then return finish() end
      ask()
    end)
  end

  if count == 0 then return finish() end
  if timer then
    -- The timer counts from the loop's own clock, which stands still while Lua runs: after a second of work the limit
    -- would be over at once, and every hit gone.
    uv.update_time()
    timer:start(CHECK_TIMEOUT_MS, 0, finish)
  end
  for _ = 1, CHECKS_AT_ONCE do
    ask()
  end
end

---Build a GopathResult for a resolved path.
---@internal
---@param path string|nil  nil short-circuits: `pick_best` answers nil for an
---  empty list, and a result carrying no path but `exists = true` would be a
---  lie the callers all have a nil branch for anyway
---@param conf number
---@param rng  GopathRange|nil
---@param bufnr integer|nil  buffer to read `filetype` from (captured before any
---  async work started); nil means "read from the current buffer now" (safe
---  only when called synchronously)
---@return table|nil
local function make_result(path, conf, rng, bufnr)
  if not path then return nil end
  local filetype
  if bufnr == nil then
    filetype = vim.bo.filetype
  elseif vim.api.nvim_buf_is_valid(bufnr) then
    filetype = vim.bo[bufnr].filetype
  end
  return {
    language = filetype or "text",
    kind = "file",
    path = path,
    range = rng,
    chain = nil,
    source = "tailsearch",
    confidence = conf,
    exists = true,
  }
end

-- ── Token sanitization ───────────────────────────────────────────────────────

---Strip `:line:col` suffix and clean up a raw token into a path tail.
---@param raw string
---@return string tail, integer|nil line, integer|nil col
function M.sanitize(raw)
  if type(raw) ~= "string" then return "", nil, nil end
  -- trimmed: the `…` in front of a cut path is a blank now
  raw = vim.trim(require("gopath.util.path").blank_signs(raw))
  raw = raw:gsub("[%)%]%.,;:]+$", "") -- trailing punctuation

  local base, l, c = raw:match("^(.-):(%d+):(%d+)$")
  if base then
    base = base
      :gsub("\\", "/")
      :gsub("[\"'" .. "`]+", "")
      :gsub("^%.%.+/*", "")
      :gsub("^%./+", "")
      :gsub("^/+", "")
    return base, tonumber(l), tonumber(c)
  end

  base, l = raw:match("^(.-):(%d+)$")
  if base then
    base = base
      :gsub("\\", "/")
      :gsub("[\"'" .. "`]+", "")
      :gsub("^%.%.+/*", "")
      :gsub("^%./+", "")
      :gsub("^/+", "")
    return base, tonumber(l), nil
  end

  base = raw
    :gsub("^%u:/", "") -- drop Windows drive letter
    :gsub("\\", "/")
    :gsub("[\"'" .. "`]+", "")
    :gsub("^%.%.+/*", "")
    :gsub("^%./+", "")
    :gsub("^/+", "") -- strip leading ellipsis / ./
    :gsub("[^%w%._%-%/%+@$\128-\255]+", "/")
    :gsub("/+", "/")
  return base, nil, nil
end

---The tail of `raw` with every blank and sign kept, for a name like `my notes.md`: `sanitize` cuts there, which is
---right for a path inside a sentence. nil when that is the same tail (nothing to cut, or a `:line` behind the path).
---@internal
---@param raw string
---@param tail string  what `sanitize` made of `raw`
---@return string|nil
local function whole_name(raw, tail)
  local whole = vim
    .trim(require("gopath.util.path").blank_signs(raw))
    :gsub("[%)%]%.,;:]+$", "")
    :gsub("^%u:/", "")
    :gsub("\\", "/")
    :gsub("[\"'`]+", "")
    :gsub("^%.%.+/*", "")
    :gsub("^%./+", "")
    :gsub("^/+", "")
  if whole == "" or whole == tail or whole:find(":%d+$") then return nil end
  return whole
end

---The tail of a path as it is written in a text that holds nothing else: `../a b/c.md` -> `a b/c.md`. Unlike `sanitize`
---it cuts nowhere inside the name.
---@param text string
---@return string
function M.written_tail(text)
  local tail = text:gsub("\\", "/"):gsub("[%)%]%.,;:]+$", "")
  local cut
  repeat
    tail, cut = tail:gsub("^%.%.*/+", "")
  until cut == 0
  return (tail:gsub("^%.%.+", ""):gsub("^/+", ""))
end

---The suffixes of `tail` to ask the index for. With `opts.literal` only those that still hold its blank or `$`: the
---rest of `my docs/plain.md` is any plain.md.
---@internal
---@param tail string
---@param opts { max_components?: integer, literal?: boolean }
---@return string[]
local function index_suffixes(tail, opts)
  local suffixes = M.suffix_candidates(tail, opts.max_components or 6)
  if not opts.literal then return suffixes end
  return vim.tbl_filter(function(suffix)
    return suffix:find("[%s$]") ~= nil
  end, suffixes)
end

-- ── Sync resolution (pipeline) ───────────────────────────────────────────────

---Resolve `tail` without UI. Best-match is returned; ambiguous matches pick shortest.
---A cache miss walks the roots, unless `truncated.live_search_fallback` is false.
---@param tail string  already sanitized path tail
---@param opts { roots?: string[], max_components?: integer, limit?: integer, line?: integer, col?: integer }
---@return table|nil  GopathResult
function M.resolve_sync(tail, opts)
  if not tail or tail == "" then return nil end
  opts = opts or {}
  local roots = opts.roots or M.guess_roots()
  local max_comp = opts.max_components or 6
  local limit = opts.limit or 100
  local rng = (opts.line and opts.line > 0) and { line = opts.line, col = opts.col or 1 } or nil

  -- Cache fast path (instant, in-memory). Avoids the blocking vim.fs.find walk
  -- whenever the truncated-path cache already indexed the target.
  local cached = M.cache_lookup(tail, max_comp)
  if #cached > 0 then
    return make_result(M.pick_best(cached), #cached == 1 and 0.85 or 0.72, rng)
  end
  if not live_search_enabled() then return nil end

  local candidates = M.suffix_candidates(tail, max_comp)
  local all = {}

  for _, suf in ipairs(candidates) do
    local hits = M.find_by_tail(suf, roots, limit)
    for _, p in ipairs(hits) do
      all[#all + 1] = p
    end
    if #hits == 1 then
      -- unambiguous hit on this suffix → high confidence
      return make_result(hits[1], 0.85, rng)
    end
  end

  all = require("lib.lua.tables").dedup_list(all)
  if #all == 0 then return nil end
  return make_result(M.pick_best(all), 0.72, rng)
end

-- ── Cache-only resolution (pipeline fast path) ────────────────────────────────

---Resolve `tail` using ONLY the in-memory cache. Never touches the filesystem,
---so it is safe to call synchronously inside the resolve pipeline without the
---multi-second freeze that a live `vim.fs.find` walk would cause. Returns nil on
---a cache miss so the caller can fall back to `resolve_async`.
---@param tail string  already sanitized path tail
---@param opts { line?: integer, col?: integer, max_components?: integer, literal?: boolean }|nil
---@return table|nil  GopathResult
function M.resolve_cached(tail, opts)
  if not tail or tail == "" then return nil end
  opts = opts or {}
  local rng = (opts.line and opts.line > 0) and { line = opts.line, col = opts.col or 1 } or nil
  local cached = first_in_cache(index_suffixes(tail, opts))
  if #cached == 0 then return nil end
  return make_result(M.pick_best(cached), #cached == 1 and 0.85 or 0.72, rng)
end

-- ── Async resolution (non-blocking live search) ───────────────────────────────

---Resolve `tail` without blocking the UI. Tries the cache first; on a miss, or
---when none of its hits is on disk any more, runs the async libuv filesystem
---walk, unless `truncated.live_search_fallback` is false. `on_live_start` (if given) fires exactly when the slow
---live search begins, so callers can show a progress message only when it is actually needed.
---@param tail string  already sanitized path tail
---@param opts { roots?: string[], limit?: integer, line?: integer, col?: integer, max_components?: integer, literal?: boolean }|nil
---@param on_done fun(result: table|nil)
---@param on_live_start fun()|nil
function M.resolve_async(tail, opts, on_done, on_live_start)
  if not tail or tail == "" then
    on_done(nil)
    return
  end
  opts = opts or {}
  local rng = (opts.line and opts.line > 0) and { line = opts.line, col = opts.col or 1 } or nil
  local bufnr = vim.api.nvim_get_current_buf()

  ---The live filesystem search.
  local function live()
    if not live_search_enabled() then return on_done(nil) end
    local ok, finder = pcall(require, "gopath.truncated.finder")
    if not ok then
      on_done(nil)
      return
    end
    if on_live_start then on_live_start() end

    finder.find_async(tail, { roots = opts.roots, limit = opts.limit or 100 }, function(hits)
      if not hits or #hits == 0 then
        on_done(nil)
        return
      end
      on_done(make_result(M.pick_best(hits), #hits == 1 and 0.9 or 0.8, rng, bufnr))
    end)
  end

  -- The index first; what it names may be gone by now.
  first_in_cache_async(index_suffixes(tail, opts), function(cached)
    if #cached == 0 then return live() end
    existing(cached, function(kept)
      if #kept == 0 then return live() end
      on_done(make_result(M.pick_best(kept), #kept == 1 and 0.9 or 0.8, rng, bufnr))
    end)
  end)
end

-- ── Async probe (for commands) ───────────────────────────────────────────────

---Full probe flow: sanitize → search → disambiguate (vim.ui.select on ambiguity).
---Calls `on_done(GopathResult|nil, reason?)` when finished (may be async if user
---sees picker). `reason` is `"cancelled"` when the user dismissed the
---disambiguation picker, so a caller can tell that apart from "nothing found"
---(nil result, no reason).
---@param raw     string  raw token from visual selection or <cfile>
---`opts.wanted` is asked once with what was found (`walked`: by the live search), before the picker: false drops the
---search, `on_done` is not called.
---@param opts    { roots?: string[], max_components?: integer, limit?: integer, ask?: boolean, wanted?: fun(matches: string[], walked: boolean): boolean }
---@param on_done fun(result: table|nil, reason: "cancelled"|nil)
function M.probe(raw, opts, on_done)
  if not raw or raw == "" then
    on_done(nil)
    return
  end
  opts = opts or {}

  local tail, line_nr, col_nr = M.sanitize(raw)
  if tail == "" then
    on_done(nil)
    return
  end

  local roots = opts.roots or M.guess_roots()
  local max_comp = opts.max_components or 6
  local limit = opts.limit or 100
  local ask = opts.ask ~= false
  local rng = (line_nr and line_nr > 0) and { line = line_nr, col = col_nr or 1 } or nil

  local bufnr = vim.api.nvim_get_current_buf()

  ---Build a probe GopathResult for `path` at the given confidence, reusing
  ---the range/bufnr captured at the start of this probe call.
  ---@internal
  ---@param path string|nil
  ---@param conf number
  ---@return table|nil
  local function probe_result(path, conf)
    return make_result(path, conf, rng, bufnr)
  end

  ---Disambiguate `matches` and report the chosen result.
  ---@internal
  ---@param matches string[]
  ---@param base_conf number
  ---@param walked boolean|nil  found by the live search
  local function finish(matches, base_conf, walked)
    if opts.wanted and not opts.wanted(matches, walked == true) then return end
    if #matches == 0 then
      on_done(nil)
      return
    end
    if #matches == 1 or not ask then
      on_done(probe_result(M.pick_best(matches), base_conf))
      return
    end
    ---@param item string
    ---@return string
    local function format_item(item)
      local r0 = roots[1]
      if type(r0) == "string" and #r0 > 1 and item:sub(1, #r0) == r0 then
        return "./" .. item:sub(#r0 + 2)
      end
      return item
    end

    -- M.probe's contract promises on_done fires exactly once "when
    -- finished", including when the user dismisses the picker -- hence
    -- on_cancel/the vim.ui.select nil-choice branch below, which both fire
    -- exactly once for a dismissal, an empty list, or a float that could not
    -- open.
    local ok_kit, kit = pcall(require, "ui.kit")
    if ok_kit and type(kit.select) == "function" then
      kit.select({
        items = matches,
        title = "gopath: multiple matches — pick one",
        format_item = format_item,
        on_select = function(choice)
          on_done(probe_result(choice, 0.85))
        end,
        on_cancel = function()
          on_done(nil, "cancelled")
        end,
      })
      return
    end

    vim.ui.select(matches, {
      prompt = "gopath: multiple matches — pick one",
      format_item = format_item,
    }, function(choice)
      if choice == nil then
        on_done(nil, "cancelled")
        return
      end
      on_done(probe_result(choice, 0.85))
    end)
  end

  -- 1) Cache fast path (instant). The name as it is written comes first; of its suffixes only those the cut tail does
  --    not have, so that `see lua/x.lua` still looks for lua/x.lua before any x.lua.
  local whole = whole_name(raw, tail)
  local cut = M.suffix_candidates(tail, max_comp)
  local only_whole = whole
      and vim.tbl_filter(function(suffix)
        return not vim.list_contains(cut, suffix)
      end, M.suffix_candidates(whole, max_comp))
    or {}
  ---The live search: the whole name, then the cut one.
  local function live()
    if not live_search_enabled() then return finish({}, 0.85) end
    local ok, finder = pcall(require, "gopath.truncated.finder")
    if not ok then
      on_done(nil)
      return
    end
    local search = { roots = roots, limit = limit }
    finder.find_async(whole or tail, search, function(hits)
      if whole and #(hits or {}) == 0 then
        finder.find_async(tail, search, function(cut_hits)
          finish(cut_hits or {}, 0.85, true)
        end)
        return
      end
      finish(hits or {}, 0.85, true)
    end)
  end

  -- 2) Async live search, also when the hits of the index are gone.
  ---@param cached string[]
  local function answer(cached)
    if #cached == 0 then return live() end
    existing(cached, function(kept)
      if #kept == 0 then return live() end
      finish(kept, 0.85)
    end)
  end
  first_in_cache_async(only_whole, function(cached)
    if #cached > 0 then return answer(cached) end
    first_in_cache_async(cut, answer)
  end)
end

return M
