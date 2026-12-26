---@module 'gopath.truncated.cache'
---@description Async filesystem cache for fast truncated path resolution.
---
---Features:
---  - Async, non-blocking filesystem scanning
---  - In-memory storage for fast lookups
---  - Periodic background refresh
---  - Smart exclusions (.git, node_modules, etc.)
---  - Configurable scan roots (drives, directories)
---
---Cache lifecycle:
---  1. Load from disk on the first lookup that needs it (not in setup())
---  2. Build async if cache is old/missing/rejected (background); the age is
---     the file's mtime until the index is loaded (`needs_refresh`)
---  3. Refresh periodically (configurable interval)
---  4. Save to disk after each build (`gopath.truncated.index_file`: in pieces, the editor stays usable)

local M = {}

local safe = require("gopath.util.safe_notify")
local LOG = require("gopath.util.log")
local PATH = require("gopath.util.path")
local async = require("lib.nvim.async")
local uv = vim.loop

---Deterministic, filesystem-safe short key for `s`. Not cryptographic --
---only used to tell one project's scan-roots set apart from another's on
---disk (same convention as lib.nvim's store/project module, which cannot be
---required directly here since it is a private local there).
---@internal
---@param s string
---@return string
local function short_hash(s)
  local h = 5381
  for i = 1, #s do
    h = (h * 33 + s:byte(i)) % 4294967296
  end
  return string.format("%08x", h)
end

---Order-independent, separator/case-normalized fingerprint of a roots list.
---@internal
---@param roots string[]
---@return string
local function roots_fingerprint(roots)
  local normalized = {}
  for i, r in ipairs(roots) do
    local dir = r:gsub("\\", "/")
    -- on Linux `/src/App` and `/src/app` are two folders with an index each
    normalized[i] = vim.fn.has("win32") == 1 and dir:lower() or dir
  end
  table.sort(normalized)
  return table.concat(normalized, "\n")
end

local IS_WIN = vim.fn.has("win32") == 1

---A folder path in the form paths are compared in: forward slashes, no trailing slash, lowercased on Windows.
---Pure Lua (the scan calls it from a libuv fast context).
---@param p string
---@return string
local function norm_dir(p)
  p = p:gsub("\\", "/"):gsub("/+$", "")
  if IS_WIN then p = p:lower() end
  return p
end

---Whether the normalized folder `d` is `parent` or lies below it.
---@param d string
---@param parent string
---@return boolean
local function is_under(d, parent)
  return d == parent or d:sub(1, #parent + 1) == parent .. "/"
end

---@class CacheConfig
---@field excluded_paths? string[] Folders (full paths) never indexed, with everything below them
---@field excluded_set? table<string, true> `excluded_paths` normalized (`norm_dir`), for the scan
---@field max_depth? integer Maximum directory depth to scan
---@field max_concurrency? integer Max directories scanned concurrently (bounds open handles)
---@field excluded_dirs? string[] Directories to skip during scan
---@field cache_file? string Path to persistent cache file
---@field scan_roots? string[] Directories/drives to scan
---@field max_paths? integer Most file paths one build indexes (shallow levels first)

---Default cache configuration
---User can override via gopath.setup({ truncated = { cache_roots = {...} } })
---@type CacheConfig
local config = {
  max_depth = 6, -- Don't descend too deep (performance)

  -- Most file paths one build indexes. Without a bound, a scan root that
  -- happens to be huge (the cwd of a session started in %TEMP% or the profile
  -- directory) produced a 122 MB cache file of 727,000 paths whose load, decode
  -- and `reindex` blocked startup for ~3 s, and every rebuild again for ~2 s.
  -- The scan is breadth-first, so what survives the cap are the shallow levels
  -- of every root; the live search still covers a miss. Measured: a normal
  -- session indexes ~35,000 paths, a cwd of the profile directory ~207,000.
  max_paths = 300000,

  -- Maximum number of directories scanned concurrently. Bounding this prevents
  -- libuv threadpool / open-file-handle exhaustion (EMFILE) on huge trees.
  max_concurrency = 16,

  -- Smart exclusions: common directories that bloat cache
  excluded_dirs = {
    ".git",
    ".github",
    ".svn",
    ".hg", -- VCS
    "node_modules",
    "target",
    "build",
    "dist", -- Build artifacts
    ".cache",
    ".venv",
    "venv",
    "__pycache__", -- Python
    ".nuxt",
    ".next",
    ".turbo", -- JS frameworks
    "tmp",
    "temp",
    "vendor", -- Temp/deps
  },

  -- Persistent cache location. Recomputed in M.setup() once scan_roots is
  -- known -- see the PERF-46 comment there for why a fixed path is wrong.
  cache_file = vim.fn.stdpath("cache") .. "/gopath_fs_cache.json",

  -- Default scan roots (will be set in M.setup())
  scan_roots = {},

  -- `truncated.excluded_paths` (set in M.setup())
  excluded_paths = {},
  excluded_set = {},
}

---What the persisted index depends on besides its depth and name exclusions: the roots and the excluded folders
---(`!`-prefixed), order-independent. Names the cache file and is revalidated on load.
---@param roots string[]
---@param excluded string[]|nil
---@return string
local function cache_key(roots, excluded)
  local entries = {}
  for _, r in ipairs(roots) do
    entries[#entries + 1] = r
  end
  for _, e in ipairs(excluded or {}) do
    entries[#entries + 1] = "!" .. e
  end
  return roots_fingerprint(entries)
end

---Recompute `config.cache_file` from the current `config.scan_roots` (PERF-46).
---Must be called after ANY mutation of `config.scan_roots` -- not just from
---`M.setup()` -- otherwise the persisted file keeps living at the filename
---hashed from the stale roots set while its `scan_roots` field (written by
---`M._save_to_disk`) reflects the new one. `load_from_disk`'s revalidation
---then rejects that same file on every later session (persisted roots !=
---freshly-recomputed roots), forcing a full rescan forever even though the
---cache was a valid superset. See `M.add_root`.
---@internal
---@return nil
local function refresh_cache_file()
  config.cache_file = vim.fn.stdpath("cache")
    .. "/gopath_fs_cache_"
    .. short_hash(cache_key(config.scan_roots, config.excluded_paths))
    .. ".json"
end

---Cache state
---Stored in memory for fast access during Neovim session
---`norm[i]` is the lowercased, forward-slash form of `paths[i]`, precomputed
---once per index rather than per query. `M.search` used to derive it inline for
---every cached path on every lookup — two string allocations × 20k+ paths ×
---every keystroke-triggered resolve. Keep the two arrays index-aligned.
---@type { paths: string[], norm: string[], last_built: integer|nil, building: boolean, capped: boolean, unusable: boolean }
local state = {
  paths = {}, -- All indexed file paths
  norm = {}, -- paths[i] lowercased with "/" separators
  last_built = nil, -- Unix timestamp of last cache build
  building = false, -- Flag to prevent concurrent builds
  capped = false, -- The last build stopped at `config.max_paths`
  unusable = false, -- The file on disk was read and rejected (unparseable, other roots)
  rebuild_asked = false, -- `search` already started the one rebuild this `unusable` verdict gets
  saved = nil, -- { file, roots, paths, size } of the index last written to (or read from / confirmed on) disk
}

---Entries worked on before the editor gets the loop back, wherever a build walks its whole list (1-2 ms).
local SLICE = 1000

---Let the editor run, then go on. Only inside `async.run`. A timer and not `vim.schedule`: Neovim empties its queue
---before it looks at the keyboard, so work that schedules its next piece there still runs in one go.
---@return nil
local function pause()
  async.await(function(resume)
    local timer = assert(uv.new_timer())
    timer:start(1, 0, function()
      timer:close()
      resume()
    end)
  end)
end

---Whether the "path cache is capped" warning was already shown this session.
---@type boolean
local cap_warned = false

local normalized = require("gopath.truncated.index_file").normalized

---Rebuild the `norm` mirror of `state.paths`.
---@internal
---@return nil
local function reindex()
  local norm = {}
  local paths = state.paths
  for i = 1, #paths do
    norm[i] = normalized(paths[i])
  end
  state.norm = norm
end

---Whether `dir` is the home folder or a folder above it (a drive, `C:\Users`). A session started there took it as a
---default root and indexed the user profile up to `max_paths`: 300 000 paths, a 28 MB file written in the editor
---thread (~1 s) on every refresh, every 10 minutes (telemetry 2026-11-16).
---@param dir string
---@return boolean
local function holds_home(dir)
  local home = uv.os_homedir()
  if type(home) ~= "string" or home == "" then return false end
  return is_under(norm_dir(home), norm_dir(dir))
end

---Setup cache configuration from user options
---Called during gopath.setup()
---`opts.index_home = true` (`truncated.index_home`) lets the home folder and the folders above it be default roots
---again; it only matters without `opts.roots`. `opts.extra_roots` (`truncated.extra_roots`) are indexed on top of the
---roots, `opts.excluded_paths` (`truncated.excluded_paths`) never: neither as a root nor below one.
---@param opts table|nil User configuration for truncated.cache_roots
function M.setup(opts)
  opts = opts or {}

  -- === Configure Scan Roots ===
  if opts.roots and #opts.roots > 0 then
    -- User explicitly specified roots. Copied, not aliased: `opts.roots` is
    -- `config.get().truncated.cache_roots` (gopath.init._setup_cache), the
    -- live, shared config table documented as a "read-only reference" --
    -- M.add_root mutates `config.scan_roots` in place, and without this copy
    -- that mutation would leak into the user's own options table for the
    -- rest of the session (ERR-54).
    config.scan_roots = vim.deepcopy(opts.roots)
  else
    -- === Auto-detect Default Roots ===
    -- Deliberately conservative: indexing a whole drive (C:\) or the entire
    -- user profile to max_depth on startup produces a huge, slow cache. We
    -- stick to the directories that actually hold openable files for this
    -- editor. Users who need more can pass `truncated.cache_roots`.
    -- Git root is resolved by walking up for a `.git` marker (lib.nvim), NOT by
    -- shelling out to `git rev-parse`. The old call was a synchronous subprocess
    -- spawn on the main loop during setup() — expensive on Windows (AV scan on
    -- every spawn) — and its `2>/dev/null` redirect is POSIX shell syntax that
    -- cmd.exe does not understand, so on Windows it also polluted the result.
    local git_root
    do
      local ok, find_root = pcall(require, "lib.nvim.fs.find_root")
      if ok then
        local ok_find, root = pcall(function()
          return find_root({ markers = { ".git" } }).find(vim.fn.getcwd())
        end)
        if ok_find then git_root = root end
      end
    end

    local candidates = {
      vim.fn.getcwd(), -- project / working directory
      vim.fn.stdpath("config"), -- nvim config (init, lua/, …)
      vim.fn.stdpath("data"), -- plugins (lazy/, …)
      vim.fn.stdpath("cache"), -- runtime/cache files
      git_root, -- git repository root (if in one)
    }
    config.scan_roots = {}
    local index_home = opts.index_home == true
    for _, p in ipairs(candidates) do
      if
        type(p) == "string"
        and p ~= ""
        and vim.fn.isdirectory(p) == 1
        and (index_home or not holds_home(p))
      then
        table.insert(config.scan_roots, p)
      end
    end
    config.scan_roots = require("lib.lua.tables").dedup_list(config.scan_roots)
  end

  -- === Folders asked for by name (truncated.extra_roots / truncated.excluded_paths) ===
  -- Per call, not sticky: gopath.setup always passes both. `~` and `$VAR` are expanded, wildcards are not
  -- (`vim.fn.expand` globbed: `~/Down*` silently became whichever folder matched).
  local excluded, excluded_set = {}, {}
  for _, p in ipairs(type(opts.excluded_paths) == "table" and opts.excluded_paths or {}) do
    if type(p) == "string" and p ~= "" then
      local full = vim.fs.normalize(p)
      excluded[#excluded + 1] = full
      excluded_set[norm_dir(full)] = true
    end
  end
  config.excluded_paths, config.excluded_set = excluded, excluded_set
  for _, p in ipairs(type(opts.extra_roots) == "table" and opts.extra_roots or {}) do
    if type(p) == "string" and p ~= "" then
      local full = vim.fs.normalize(p)
      if vim.fn.isdirectory(full) == 1 then table.insert(config.scan_roots, full) end
    end
  end
  if #excluded > 0 then
    local kept = {}
    for _, r in ipairs(config.scan_roots) do
      local nr, out = norm_dir(r), false
      for e in pairs(excluded_set) do
        if is_under(nr, e) then
          out = true
          break
        end
      end
      if not out then kept[#kept + 1] = r end
    end
    config.scan_roots = kept
  end
  config.scan_roots = require("lib.lua.tables").dedup_list(config.scan_roots)

  -- The persisted cache file is keyed by the scan roots it indexes (PERF-46):
  -- a single fixed path shared by every project meant that project B's
  -- startup could silently load project A's file list (stale until the next
  -- refresh interval), and that every project's build overwrote every
  -- other's on disk. `load_from_disk` revalidates the `scan_roots` field
  -- against this too, as a second line of defense against a hash collision
  -- or a hand-copied file.
  local previous_file = config.cache_file
  refresh_cache_file()
  -- A verdict on the previous file says nothing about this one.
  state.unusable, state.rebuild_asked = false, false
  -- A second setup() with other roots (a `:cd` under default roots, then
  -- setup() again) must not keep answering from the old roots' index: drop it,
  -- so `search` loads the new file and `needs_refresh` reads its mtime. A
  -- build that is running scans the OLD roots; `_finalize_build` notices the
  -- file it started for is no longer the live one and throws its result away.
  if config.cache_file ~= previous_file and not state.building then
    state.paths, state.norm, state.last_built, state.capped = {}, {}, nil, false
  end

  -- === Apply Other Config Options ===
  if opts.max_depth then config.max_depth = opts.max_depth end

  if type(opts.max_paths) == "number" and opts.max_paths > 0 then
    config.max_paths = opts.max_paths
  end

  if opts.excluded_dirs then config.excluded_dirs = opts.excluded_dirs end
end

---Check if directory should be excluded from scan
---@internal
---@param name string Directory name (basename only)
---@return boolean should_exclude True if directory should be skipped
local function is_excluded(name)
  return vim.tbl_contains(config.excluded_dirs, name)
end

---@class Gopath.ScanChunk
---@field dir string
---@field files string[]

---The chunks of a scan sorted by directory: runs of `SLICE` sorted at once, then merged, with a pause after every
---`SLICE` steps. Only inside `async.run`.
---@param chunks Gopath.ScanChunk[]
---@return Gopath.ScanChunk[]
local function sort_chunks(chunks)
  local n = #chunks
  local from = {}
  for first = 1, n, SLICE do
    local run = {}
    for i = first, math.min(first + SLICE - 1, n) do
      run[#run + 1] = chunks[i]
    end
    table.sort(run, function(a, b)
      return a.dir < b.dir
    end)
    for i = 1, #run do
      from[first + i - 1] = run[i]
    end
    pause()
  end

  local width = SLICE
  while width < n do
    local to = {}
    for first = 1, n, 2 * width do
      local a, a_end = first, math.min(first + width - 1, n)
      local b, b_end = first + width, math.min(first + 2 * width - 1, n)
      for i = first, math.max(a_end, b_end) do
        if b > b_end or (a <= a_end and from[b].dir >= from[a].dir) then
          to[i], a = from[a], a + 1
        else
          to[i], b = from[b], b + 1
        end
        if i % SLICE == 0 then pause() end
      end
    end
    from, width = to, 2 * width
  end
  return from
end

---The index of a scan: every path, the directories in sorted order, and the mirror `search` compares with
---(`normalized`). Only inside `async.run`.
---@param chunks Gopath.ScanChunk[]
---@return string[] paths
---@return string[] norm
local function in_order(chunks)
  chunks = sort_chunks(chunks)
  local paths, norm, n = {}, {}, 0
  for c = 1, #chunks do
    local files = chunks[c].files
    for i = 1, #files do
      n = n + 1
      paths[n] = files[i]
      norm[n] = normalized(files[i])
      if n % SLICE == 0 then pause() end
    end
  end
  return paths, norm
end

---Scan a set of roots with bounded concurrency (async, non-blocking).
---
--- A work queue of `{ dir, depth }` items is processed by at most
--- `config.max_concurrency` in-flight `fs_scandir` operations. Subdirectories
--- are pushed back onto the queue instead of recursing immediately, so the
--- number of simultaneously open directory handles stays bounded regardless of
--- tree size. This avoids EMFILE / threadpool starvation on very large trees
--- while still keeping the whole scan off the main loop.
---
--- **The paths come in a fixed order: directory by directory, the directories sorted.** The callbacks
--- finish in whatever order the threadpool gets to them, so collecting files as they arrive gave every
--- build of the same tree another order -- and `_save_to_disk`, which skips an index that is the one on
--- disk, never saw the same index twice (every build wrote the whole file again). Sorting the
--- directories, not the files, keeps it cheap: there are about ten times fewer of them.
---
---@internal
---@param roots string[] Root directories to scan
---@param on_done fun(chunks: Gopath.ScanChunk[], capped: boolean) Called once with the files of every directory, in
---  completion order (`in_order` brings them into the fixed one);
---  `capped` is true when the scan stopped at `config.max_paths` before it had seen everything
local function scan_roots_bounded(roots, on_done)
  local queue = {} -- pending { dir=string, depth=integer } items
  local chunks = {} -- { dir=string, files=string[] } per scanned directory, in completion order
  local count = 0 -- files collected so far (all chunks)
  local active = 0 -- in-flight fs_scandir operations
  local qhead = 1 -- queue read cursor (avoids table.remove shifts)
  local capped = false -- `config.max_paths` reached: collect and descend no further
  local max_paths = config.max_paths
  local excluded_set = config.excluded_set or {}
  local has_excluded = next(excluded_set) ~= nil

  for i = 1, #roots do
    queue[#queue + 1] = { dir = roots[i], depth = 0 }
  end

  local pump -- forward declaration

  ---Scan one directory; push child dirs back onto the queue, collect files.
  ---@internal
  ---@param item { dir:string, depth:integer }
  local function scan_one(item)
    uv.fs_scandir(item.dir, function(err, handle)
      if err or not handle then
        active = active - 1
        pump()
        return
      end

      local files = {}
      while true do
        local name, typ = uv.fs_scandir_next(handle)
        if not name then break end

        local full_path = item.dir .. "/" .. name
        -- a linked file (dotfiles) is a file; linked folders are left to the live search
        if typ ~= "directory" and PATH.entry_type(full_path, typ) == "file" then
          if count < max_paths then
            count = count + 1
            files[#files + 1] = full_path
          else
            capped = true
          end
        elseif
          typ == "directory"
          and not is_excluded(name)
          and item.depth < config.max_depth
          and not (has_excluded and excluded_set[norm_dir(full_path)])
        then
          queue[#queue + 1] = { dir = full_path, depth = item.depth + 1 }
        end
      end

      if #files > 0 then chunks[#chunks + 1] = { dir = item.dir, files = files } end
      active = active - 1
      pump()
    end)
  end

  ---Fill available concurrency slots from the queue; finish when fully drained.
  ---@internal
  pump = function()
    -- At the cap nothing queued can add a path any more: drop the rest of the
    -- queue instead of listing every remaining directory for nothing.
    if capped then qhead = #queue + 1 end

    while active < config.max_concurrency and qhead <= #queue do
      local item = queue[qhead]
      qhead = qhead + 1
      active = active + 1
      scan_one(item)
    end

    if active == 0 and qhead > #queue then on_done(chunks, capped) end
  end

  -- Empty input → complete immediately on next tick.
  if #queue == 0 then
    vim.schedule(function()
      on_done({}, false)
    end)
  else
    pump()
  end
end

---Build cache from configured scan roots.
---Non-blocking: runs entirely in the background with bounded concurrency.
---@param callback fun(success: boolean) Called when build completes
function M.build_async(callback)
  if state.building then
    callback(false)
    return
  end

  -- === Initialize Build ===
  state.building = true
  state.paths = {} -- Clear existing paths
  state.norm = {}
  -- The file this build is for. A setup() or add_root() with other roots while
  -- it runs moves `config.cache_file` on; see `_finalize_build`.
  local built_for = config.cache_file

  safe.safe_notify_defer(
    string.format("[gopath] Building cache from %d roots...", #config.scan_roots),
    vim.log.levels.INFO,
    nil,
    50
  )

  -- Keep only roots that actually exist on disk.
  local roots = {}
  for _, root in ipairs(config.scan_roots) do
    if vim.fn.isdirectory(root) == 1 then roots[#roots + 1] = root end
  end

  -- === Single bounded-concurrency scan across all roots ===
  scan_roots_bounded(roots, function(chunks, capped)
    async.run(function()
      return in_order(chunks)
    end, function(paths, norm)
      state.paths, state.norm = paths, norm
      state.capped = capped
      M._finalize_build(callback, built_for)
    end, { tag = "gopath.truncated.cache" })
  end)
end

---Whether a build is running. For `gopath.init`'s deferred start build, which
---would otherwise report a refused second build as a failure.
---@return boolean
function M.building()
  return state.building == true
end

---Finalize cache build (save to disk, update state)
---
---Everything below runs on the main loop via `vim.schedule`, whatever context
---the scan ended in: a libuv callback forbids most Vimscript functions
---(`vim.fn.mkdir` raises E5560).
---
---`callback` is called once the index is on disk (or could not be written); lookups have it before.
---
---**A build for roots that are no longer the configured ones is discarded.**
---It scanned the roots it started with, and saving that under the new roots'
---file (with the new `scan_roots` and a fresh mtime) would make the next
---session trust an index that misses the new root. The index is dropped and
---a build for the current roots starts instead.
---@param callback fun(success: boolean)
---@param built_for? string `config.cache_file` when the build started
---@private
function M._finalize_build(callback, built_for)
  vim.schedule(function()
    if built_for and built_for ~= config.cache_file then
      state.building = false
      state.paths, state.norm, state.last_built, state.capped = {}, {}, nil, false
      -- The caller's callback goes with the replacement build: it asked for "a
      -- build", and that build's result is the correct answer -- not a "failed"
      -- (`:Gopath cache build` and the deferred start build would log one).
      M.build_async(callback)
      return
    end
    state.last_built = os.time()
    state.building = false
    state.unusable = false

    -- Said once per session, not per build: the periodic refresh would repeat it
    -- every few minutes for as long as the roots stay too big.
    if state.capped and not cap_warned then
      cap_warned = true
      LOG.warn(
        string.format(
          "the path cache stopped at %d files (truncated.max_paths) -- deeper levels are left "
            .. "to the live search; narrow truncated.cache_roots to index the project itself",
          config.max_paths
        )
      )
    end

    -- The verdict is settled only by an index that holds something or a file
    -- that was written: a build of nothing (every root gone) that also cannot
    -- write would otherwise leave the unusable file in place, and every later
    -- lookup would read it, reject it and ask for the same useless build again.
    local found = #state.paths
    if found > 0 then state.rebuild_asked = false end

    -- Build completion is reported by the caller (setup / :GopathCacheBuild);
    -- keep this as a dev-only trace to avoid duplicate notifications.
    LOG.debug(string.format("Cache built: %d files indexed", found))

    M._save_to_disk(function(written)
      if written then state.rebuild_asked = false end
      callback(true)
    end)
  end)
end

---How long an idle roots set's cache file may sit untouched before it is
---deleted. Every distinct scan-roots set owns its own file (PERF-46), so every
---new working directory, agent worktree or scratch folder used to leave one
---behind for good: 131 files and 564 MB had piled up. A root set that is used
---again just rescans once.
local PRUNE_AFTER_SECONDS = 14 * 24 * 3600

---Delete the per-roots cache files next to the live one that nothing has
---rewritten for `PRUNE_AFTER_SECONDS`. Does nothing unless the live file really
---is on disk, so a faked or failed write never reaches into the directory.
---
---Asynchronous (`uv.fs_scandir` with a callback) and free of Vimscript, since
---the callback runs in a libuv fast context. Only names of the exact shape this
---module writes (`gopath_fs_cache.json`, `gopath_fs_cache_<hex>.json`, and the
---temp file of a save that a killed editor left behind,
---`gopath_fs_cache_<hex>.<pid>-<n>-<time>.json.tmp`) are candidates, so foreign
---files are never touched.
---@internal
---@return nil
local function prune_stale_cache_files()
  local live = config.cache_file
  local dir, keep = live:match("^(.*)[/\\]([^/\\]+)$")
  if not dir or not uv.fs_stat(live) then return end

  uv.fs_scandir(dir, function(err, handle)
    if err or not handle then return end
    local now = os.time()
    while true do
      local name = uv.fs_scandir_next(handle)
      if not name then break end
      if
        name ~= keep
        and (
          name:match("^gopath_fs_cache_?%x*%.json$")
          or name:match("^gopath_fs_cache_?%x*%.%d+%-%d+%-%d+%.json%.tmp$")
        )
      then
        local full = dir .. "/" .. name
        local st = uv.fs_stat(full)
        if st and st.type == "file" and now - st.mtime.sec > PRUNE_AFTER_SECONDS then
          uv.fs_unlink(full)
        end
      end
    end
  end)
end

---One index to be saved, as it was when the save was asked for. `paths` is the list itself, not a copy: a build and a
---load put a new list into `state.paths`, neither changes the one that is there.
---@class Gopath.IndexSave
---@field file string
---@field roots string `cache_key` of the configured roots and excluded folders
---@field data Gopath.IndexFile.Data
---@field callbacks (fun(written: boolean))[]

---Whether the index of `save` is the one `state.saved` says is in its file, and that file's age was moved to
---now (the index is confirmed, not rewritten). The file must still have the size it had then: every editor with the
---same roots shares it, and one that wrote another list in between must not have its list confirmed as ours.
---@param save Gopath.IndexSave
---@return boolean
local function unchanged_on_disk(save)
  local saved = state.saved
  if not (saved and saved.file == save.file and saved.roots == save.roots) then return false end
  local a, b = save.data.paths, saved.paths
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  local st = uv.fs_stat(save.file)
  if not (st and st.type == "file" and st.size == saved.size) then return false end
  local now = os.time()
  return uv.fs_utime(save.file, now, now) == true
end

---The running write, if any: gives up when called.
---@type fun()|nil
local cancel_write = nil

---Whether a save is running.
---@type boolean
local saving = false

---Saves asked for while another one runs, at most one per file (the newest).
---@type Gopath.IndexSave[]
local queued = {}

---@param save Gopath.IndexSave
---@return nil
local function start_save(save)
  saving = true

  ---@param written boolean
  local function finish(written)
    saving, cancel_write = false, nil
    local following = table.remove(queued, 1)
    if following then start_save(following) end
    for _, callback in ipairs(save.callbacks) do
      callback(written)
    end
  end

  -- An index that is the one already on disk is not written again: only the age moves, as the mtime of the file
  -- (`needs_refresh` and `load_from_disk` read it). Compared path by path with the list last written or read, not
  -- by a digest: Lua strings are interned, so an unchanged list costs a pointer comparison per path (under 1 ms at
  -- 300k), where a sha256 over the joined list cost 10 ms at 22k paths and 115 ms at 300k on every save.
  if unchanged_on_disk(save) then
    state.saved.paths = save.data.paths
    return finish(true)
  end

  local done = false
  local cancel = require("gopath.truncated.index_file").write(
    save.file,
    save.data,
    function(ok, err, size)
      done = true
      if ok then
        -- Only for the file in use: after a setup() with other roots, `saved` may already describe theirs.
        if save.file == config.cache_file then
          -- The size of what was written, not of what is there now: that may be another editor's list already.
          state.saved =
            { file = save.file, roots = save.roots, paths = save.data.paths, size = size }
        end
        prune_stale_cache_files()
      else
        LOG.error("Failed to write cache file: " .. tostring(err))
      end
      finish(ok == true)
    end
  )
  if not done then cancel_write = cancel end
end

---Save cache to disk for persistence across sessions
---
---Returns at once. The index is saved as it is now: a build that changes it meanwhile asks for a save of its own,
---which starts when this one is done, and saves of the same file that wait are one save, of the newest index.
---@param callback? fun(written: boolean) Called when the index is on disk, or could not be written
---@return nil
---@private
function M._save_to_disk(callback)
  local excluded = config.excluded_paths or {}
  ---@type Gopath.IndexSave
  local save = {
    file = config.cache_file,
    roots = cache_key(config.scan_roots or {}, excluded),
    data = {
      paths = state.paths,
      last_built = state.last_built,
      -- copied: `add_root` changes the list in place
      scan_roots = vim.list_extend({}, config.scan_roots or {}),
      excluded_paths = #excluded > 0 and vim.list_extend({}, excluded) or nil,
      version = 1,
    },
    callbacks = { callback },
  }
  if not saving then return start_save(save) end

  for i, waiting in ipairs(queued) do
    if waiting.file == save.file then
      save.callbacks = vim.list_extend(waiting.callbacks, save.callbacks)
      queued[i] = save
      return
    end
  end
  queued[#queued + 1] = save
end

---Give up a save that is not done, for an editor that quits: nothing half-written stays behind, and quitting does not
---wait for the disk.
---
---The index is not lost, it is late: the file of the save before stays, with its age. The next session rebuilds once
---that is older than `max_cache_age`; until then a file only the newer index knew is a miss like any file created
---since the last build, which the live search finds. A build that is still scanning at that moment is lost as well.
---The callbacks of the saves given up are not called.
---@return nil
function M.abort_save()
  queued = {}
  if cancel_write then cancel_write() end
  saving, cancel_write = false, nil
end

---What is in `list` of an index file that is a string; the file is not trusted.
---@param list any
---@return string[]
local function strings(list)
  local out = {}
  for _, v in ipairs(type(list) == "table" and list or {}) do
    if type(v) == "string" then out[#out + 1] = v end
  end
  return out
end

---Take the index that was read from `config.cache_file` into use.
---
---PERF-46: the cache key must include every parameter that changes the result. `config.cache_file`'s name already
---encodes a hash of scan_roots, but a hash collision or a hand-copied/corrupted file could still land here with a
---mismatching set -- reject it rather than populate `state` with another project's file list.
---@param data table The fields of the file; possibly stale, or of an incompatible version, so each one is checked
---@param paths string[]
---@param norm string[]
---@param size integer|nil
---@param mtime integer|nil
---@return boolean ok false when it is the index of other roots
local function adopt(data, paths, norm, size, mtime)
  local roots = cache_key(config.scan_roots or {}, config.excluded_paths)
  if cache_key(strings(data.scan_roots), strings(data.excluded_paths)) ~= roots then
    state.unusable = true
    return false
  end
  state.paths, state.norm = paths, norm
  state.last_built = (type(data.last_built) == "number") and data.last_built or nil
  -- an unchanged index is not rewritten (`_save_to_disk`): the age of the file says when it was last confirmed
  if mtime and (not state.last_built or mtime > state.last_built) then state.last_built = mtime end
  state.unusable, state.rebuild_asked = false, false
  -- what is on disk now: a build that finds the same tree only touches the file (`_save_to_disk`)
  state.saved = { file = config.cache_file, roots = roots, paths = paths, size = size }
  return true
end

---Load cache from disk
---Called by the first `search` of a session (and by the info/health views) to
---restore the previous session's cache; `setup()` does not call it. The editor
---waits for it (40 ms at 22,000 paths); whoever can go on later uses `ready`.
---@return boolean success True if cache was loaded
function M.load_from_disk()
  if not require("lib.nvim.fs.is_readable_file")(config.cache_file) then
    return false -- Cache file doesn't exist (first run)
  end

  local data, err = require("lib.nvim.fs.json").read(config.cache_file)
  if not data then
    LOG.warn("Failed to parse cache file: " .. tostring(err))
    -- The file is there, so its mtime would read as a fresh cache in
    -- `needs_refresh`; it has to say "rebuild" instead.
    state.unusable = true
    return false
  end

  local paths = strings(data.paths)
  local norm = {}
  for i = 1, #paths do
    norm[i] = normalized(paths[i])
  end
  local st = uv.fs_stat(config.cache_file)
  return adopt(data, paths, norm, st and st.size, st and st.mtime and st.mtime.sec)
end

---Whether a lookup now would have to read the index from disk first.
---@return boolean
local function needs_load()
  return #state.paths == 0
    and not state.building
    and not state.unusable
    and uv.fs_stat(config.cache_file) ~= nil
end

---Who waits for the load that runs, if any.
---@type (fun())[]|nil
local waiting = nil

---Read the index in pieces, the editor stays usable, then call `callback`; one read at a time.
---@param callback fun()
---@return nil
local function load_async(callback)
  if waiting then
    waiting[#waiting + 1] = callback
    return
  end
  waiting = { callback }
  local file, before = config.cache_file, state.paths
  require("gopath.truncated.index_file").read(file, function(index, err)
    -- Other roots since (setup, add_root), or a list from elsewhere (a finished build, `load_from_disk`): both newer.
    if config.cache_file == file and state.paths == before then
      if index then
        adopt(index.data, index.paths, index.norm, index.size, index.mtime)
      elseif err then
        LOG.warn("Failed to parse cache file: " .. err)
        state.unusable = true
      end
    end
    local callbacks = waiting or {}
    waiting = nil
    for _, cb in ipairs(callbacks) do
      cb()
    end
  end)
end

---Whether the cache is switched on in the configuration. `tailsearch` asks
---`search` whatever `truncated.enable` says, and a cache set up once and
---switched off by a later `setup()` keeps its roots: only the option tells.
---@return boolean
local function cache_enabled()
  local ok, C = pcall(require, "gopath.config")
  if not ok then return true end
  local t = C.get().truncated
  return not (type(t) == "table" and t.enable == false)
end

---Start the one rebuild that a rejected cache file asks for.
---
---Whoever read it first may have rejected it (`:checkhealth`, `:Gopath cache
---info`): since `setup()` never read it, nothing else has noticed it is
---useless -- its fresh mtime told `needs_refresh` it was fine. One rebuild per
---verdict, and only for a cache that has roots to scan
---(`truncated.enable = false` never configured any).
---@return nil
local function rebuild_unusable()
  if
    #state.paths == 0
    and state.unusable
    and not state.building
    and not state.rebuild_asked
    and #config.scan_roots > 0
    and cache_enabled()
  then
    state.rebuild_asked = true
    vim.schedule(function()
      if not state.building then M.build_async(function() end) end
    end)
  end
end

---Call `callback` when `search` can answer without reading the index from disk: at once, or after a load that leaves
---the editor usable.
---@param callback fun()
---@return nil
function M.ready(callback)
  local file = config.cache_file
  if not needs_load() then
    rebuild_unusable()
    return callback()
  end
  load_async(function()
    rebuild_unusable()
    -- setup() with other roots meanwhile: theirs is a file of its own
    if config.cache_file ~= file then return M.ready(callback) end
    callback()
  end)
end

---Work of a lookup before the editor gets the loop back: one unit is a path looked at, `SPLIT_COST` one that has the
---searched name in it and is taken apart. An index that needs less is answered on the spot.
local LOOKUP_BUDGET = 40000
local SPLIT_COST = 20

---One tail of a lookup, and what was found for it so far.
---@class Gopath.TailQuery
---@field tail string As it is compared: forward slashes, lower case
---@field raw string With the case it was asked in
---@field parts string[]
---@field whole_name boolean One bare word is a whole name: `a` is not the end of `.testing.lua`
---@field cut boolean Cut off at its left in the text: it may begin inside a name, else only at a `/`
---@field matches string[]
---@field other_case table<integer, true> The indexes in `matches` of a tail match that differs in case only
---@field exact boolean

---A lookup: the paths of the first of several tails that has any, found in one pass over the index. It keeps the
---lists it started with, a build that ends meanwhile changes nothing.
---@class Gopath.Lookup
---@field queries Gopath.TailQuery[] Only the ones that can still be the answer
---@field needle string In every path that can match one of them
---@field paths string[]
---@field norm string[]
---@field at integer The next path to look at

---@param tails string[]
---@param cut string|nil The one of `tails` that may begin inside a name
---@return Gopath.Lookup
local function new_lookup(tails, cut)
  -- Self-heal if the mirror ever drifts out of sync with `paths`.
  if #state.norm ~= #state.paths then reindex() end

  local queries, needle = {}, nil
  for i, raw in ipairs(tails) do
    local tail = normalized(raw)
    local parts = vim.split(tail, "/", { trimempty = true })
    queries[i] = {
      tail = tail,
      raw = raw:gsub("\\", "/"),
      parts = parts,
      whole_name = not tail:find("[/.]"),
      cut = raw == cut,
      matches = {},
      other_case = {},
      exact = false,
    }
    -- Both kinds of match need the last name of the tail in the path. The tails of a lookup are the ends of one path,
    -- so that name is the same in all of them.
    local last = parts[#parts] or ""
    if needle == nil or needle == last then
      needle = last
    else
      needle = ""
    end
  end
  return { queries = queries, needle = needle or "", paths = state.paths, norm = state.norm, at = 1 }
end

---Whether `query` matches a path, and how.
---@param query Gopath.TailQuery
---@param path string
---@param norm string
---@param split fun(): string[] The names in `norm`
---@return boolean
local function match(query, path, norm, split)
  local tail, len = query.tail, #query.tail
  -- Strategy 1: the path ends with the tail, from the start of a name on: `a.md` is not the end of `Russia.md`
  if
    #norm >= len
    and norm:sub(-len) == tail
    and (
      (query.cut and not query.whole_name)
      or #norm == len
      or norm:sub(-len - 1, -len - 1) == "/"
      or tail:sub(1, 1) == "/"
    )
  then
    local n = #query.matches + 1
    query.matches[n] = path
    if path:gsub("\\", "/"):sub(-len) == query.raw then
      query.exact = true
    else
      query.other_case[n] = true
    end
    return true
  end

  -- Strategy 2: all parts of the tail are in the path, in order
  local parts = query.parts
  if #parts < 2 or not norm:find(parts[#parts], 1, true) then return false end
  local want = 1
  for _, name in ipairs(split()) do
    if name == parts[want] then
      want = want + 1
      if want > #parts then
        query.matches[#query.matches + 1] = path
        return true
      end
    end
  end
  return false
end

---Go on with a lookup.
---@param lookup Gopath.Lookup
---@param budget number
---@return boolean done
---@return number budget What is left of it
local function continue_lookup(lookup, budget)
  local queries, needle = lookup.queries, lookup.needle
  local paths, norm = lookup.paths, lookup.norm
  if #queries == 0 then return true, budget end

  local text, names
  local function split()
    if not names then names = vim.split(text, "/", { plain = true, trimempty = true }) end
    return names
  end

  for i = lookup.at, #paths do
    if budget <= 0 then
      lookup.at = i
      return false, 0
    end
    budget = budget - 1
    if norm[i]:find(needle, 1, true) then
      text, names = norm[i], nil
      for q = 1, #queries do
        if match(queries[q], paths[i], text, split) then
          -- a later tail is no longer asked for
          for later = #queries, q + 1, -1 do
            queries[later] = nil
          end
          break
        end
      end
      if names then budget = budget - SPLIT_COST end
    end
  end
  lookup.at = #paths + 1
  return true, budget
end

---What a lookup that is done has found.
---@param lookup Gopath.Lookup
---@return string[]
local function lookup_result(lookup)
  local query = lookup.queries[#lookup.queries]
  if not query then return {} end
  -- `Makefile` and `makefile` are two files on Linux: the spelling that was asked for wins
  if query.exact and next(query.other_case) then
    local kept = {}
    for i, p in ipairs(query.matches) do
      if not query.other_case[i] then kept[#kept + 1] = p end
    end
    return kept
  end
  return query.matches
end

---A lookup that a `deferred` run could not answer on the spot.
---@class Gopath.LookupLeft
---@field key string
---@field tails string[]
---@field cut string|nil
---@field lookup Gopath.Lookup|nil Where it stopped; nil when the index is not in memory

---A running `deferred`.
---@class Gopath.Deferred
---@field answers table<string, string[]>
---@field left Gopath.LookupLeft[]
---@field budget number For all its lookups together

---@type Gopath.Deferred|nil
local deferring = nil

---Note a lookup that the running `deferred` leaves for later. It finds nothing for now.
---@param run Gopath.Deferred
---@param key string
---@param tails string[]
---@param lookup Gopath.Lookup|nil
---@param cut string|nil
---@return string[]
local function leave(run, key, tails, lookup, cut)
  for _, one in ipairs(run.left) do
    if one.key == key then return {} end
  end
  run.left[#run.left + 1] = { key = key, tails = tails, cut = cut, lookup = lookup }
  return {}
end

---Run `fn` without holding up the editor: a lookup that needs the index from disk, or more than a moment, finds
---nothing and is noted in `left`. The caller then has them answered (`answer`), and runs `fn` again with the answers.
---Without this, a lookup is done to its end while the editor waits, which is what a caller needs that has to answer at
---once.
---@generic T
---@param answers table<string, string[]> Filled by `answer`; empty for the first run
---@param fn fun(): T, any
---@return Gopath.LookupLeft[]|nil left Not nil: the answer of `fn` is not to be trusted
---@return T|nil result
---@return any err
function M.deferred(answers, fn)
  local outer = deferring
  local mine = { answers = answers, left = {}, budget = LOOKUP_BUDGET }
  deferring = mine
  local ok, result, err = pcall(fn)
  deferring = outer
  if not ok then error(result, 0) end
  return #mine.left > 0 and mine.left or nil, result, err
end

---Whether a lookup of the running `deferred` is left: what comes after it need not run.
---@return boolean
function M.missed()
  return deferring ~= nil and #deferring.left > 0
end

---Do the lookups `left` by a `deferred` run in pieces, put what they find into `answers`, and call `callback`.
---@param left Gopath.LookupLeft[]
---@param answers table<string, string[]>
---@param callback fun()
---@param wanted? fun(): boolean Asked between two pieces; false ends the work, `callback` is called all the same
---@return nil
function M.answer(left, answers, callback, wanted)
  M.ready(function()
    async.run(function()
      for _, one in ipairs(left) do
        local lookup = one.lookup or new_lookup(one.tails, one.cut)
        repeat
          pause() -- first: whoever left the lookup has just used up a budget
          if wanted and not wanted() then return end
        until continue_lookup(lookup, LOOKUP_BUDGET)
        answers[one.key] = lookup_result(lookup)
      end
    end, callback, { tag = "gopath.truncated.cache" })
  end)
end

---The paths in the index that the first of `tails` matches that matches any, without holding up the editor.
---@param tails string[]
---@param callback fun(matches: string[])
---@param cut string|nil As for `search_first`
---@return nil
function M.search_first_async(tails, callback, cut)
  M.ready(function()
    local lookup = new_lookup(tails, cut)
    if continue_lookup(lookup, LOOKUP_BUDGET) then return callback(lookup_result(lookup)) end
    local answers = {}
    M.answer({ { key = "", tails = tails, cut = cut, lookup = lookup } }, answers, function()
      callback(answers[""])
    end)
  end)
end

---The paths in the index that the first of `tails` matches that matches any: `search` for one after the other, in one
---pass.
---
---Matching strategy:
---  1. Exact tail match (path ends with tail, which begins at the start of a name; `cut` may begin inside one)
---  2. Sequential part match (all tail parts appear in order)
---
---@param tails string[] The ends of one path, the longest first
---@param cut string|nil The one of `tails` that the text shows cut off at its left (`…ssia/a.md`)
---@return string[] matches List of matching absolute paths
function M.search_first(tails, cut)
  local run, key = deferring, table.concat(tails, "\0") .. "\0\0" .. (cut or "")
  if run and run.answers[key] then return run.answers[key] end

  if #state.paths == 0 and not state.building then
    if run and needs_load() then return leave(run, key, tails, nil, cut) end
    -- Try to load from disk (might be from previous session). A file already
    -- rejected is not read again on every lookup.
    if not state.unusable then M.load_from_disk() end
    rebuild_unusable()
  end
  if #state.paths == 0 then return {} end -- Cache is empty

  local lookup = new_lookup(tails, cut)
  local done, budget = continue_lookup(lookup, run and run.budget or math.huge)
  if run then
    run.budget = budget
    if not done then return leave(run, key, tails, lookup, cut) end
  end
  return lookup_result(lookup)
end

---Search in-memory cache for matching paths, as `search_first` does for one tail.
---@param tail string Tail of truncated path to search for
---@return string[] matches List of matching absolute paths
function M.search(tail)
  return M.search_first({ tail })
end

---Check if cache needs refresh
---
---**Answers without the index loaded.** `setup()` no longer reads the cache
---file (about 30 ms of the `VeryLazy` wave, for an index the first `search()`
---loads anyway), so `state.last_built` is unknown until something loads or
---builds. Until then the age is the cache file's mtime: `_save_to_disk` writes
---it right after every build, so the two agree. No file means never built; a
---file that was read and rejected (`state.unusable`) means rebuild, whatever
---its mtime says.
---@param max_age_seconds integer|nil Maximum age before refresh (default: 3600)
---@return boolean needs_refresh True if cache is stale
function M.needs_refresh(max_age_seconds)
  max_age_seconds = max_age_seconds or 3600 -- Default: 1 hour

  local built = state.last_built
  if not built then
    if state.unusable then return true end
    local st = uv.fs_stat(config.cache_file)
    if not (st and st.type == "file" and st.mtime) then
      return true -- Never built
    end
    built = st.mtime.sec
  end

  local age = os.time() - built
  return age > max_age_seconds
end

---Background refresh timer, tracked at module scope so a second call to
---`M.start_periodic_refresh` (gopath.setup() runs again -- a config reload,
---`:Lazy reload`, or any repeated `require("gopath").setup()`) can stop the
---previous handle instead of orphaning it. Without this, `timer` used to be
---a plain local that vanished the moment the function returned, discarding
---the only reference able to stop it: every reload left the old timer
---running forever alongside the new one, compounding one more background
---rebuild-check (and, once the interval elapsed, one more full filesystem
---scan) per reload for the rest of the session.
---@type uv.uv_timer_t|nil
local refresh_timer = nil

---Start periodic cache refresh in background
---This ensures cache stays reasonably up-to-date during long Neovim sessions
---
---@param interval_seconds integer Refresh interval (default: 600 = 10 minutes)
function M.start_periodic_refresh(interval_seconds)
  interval_seconds = interval_seconds or 600

  if refresh_timer then
    pcall(refresh_timer.stop, refresh_timer)
    pcall(refresh_timer.close, refresh_timer)
    refresh_timer = nil
  end

  local timer = assert(uv.new_timer())
  refresh_timer = timer

  -- Start timer: check every interval, refresh if needed.
  -- The timer callback is a fast event context, but `build_async` calls
  -- Vimscript functions (`vim.fn.isdirectory`, notifications), so hop onto the
  -- main loop first.
  -- Initial delay = one full interval, NOT 0. With a 0 delay the timer fired
  -- immediately on setup() and — since `needs_refresh(interval)` is true for any
  -- cache older than the interval, which at startup it almost always is —
  -- kicked off a full rebuild right away, on top of the deferred build that
  -- `gopath.init._setup_cache` already schedules. That meant two scans (and two
  -- 2 MB cache writes) during startup.
  timer:start(interval_seconds * 1000, interval_seconds * 1000, function()
    if M.needs_refresh(interval_seconds) and not state.building then
      -- Rebuild cache in background
      vim.schedule(function()
        if state.building then return end
        M.build_async(function() end)
      end)
    end
  end)
end

---Add a directory to scan roots and rebuild cache
---Useful for adding project-specific directories on the fly
---
---@param dir string Directory path to add
---@param rebuild boolean|nil Whether to rebuild cache immediately (default: true)
function M.add_root(dir, rebuild)
  rebuild = rebuild ~= false -- Default: true

  -- Validate directory exists
  if vim.fn.isdirectory(dir) ~= 1 then
    LOG.error("Directory does not exist: " .. dir)
    return
  end

  -- Check if already in roots
  if vim.tbl_contains(config.scan_roots, dir) then
    LOG.warn("Directory already in cache roots: " .. dir)
    return
  end

  table.insert(config.scan_roots, dir)

  -- Re-key the persisted filename to the new roots set (PERF-46). Without
  -- this, `_save_to_disk` below would write the augmented `scan_roots` under
  -- the OLD (still hashed-from-the-old-roots) `config.cache_file`, and the
  -- very next `load_from_disk` -- next session or even this one, if a
  -- non-rebuild caller reads before rebuilding -- would reject that file:
  -- its persisted `scan_roots` no longer fingerprint-matches a freshly
  -- recomputed `config.scan_roots` (see `M.setup`'s revalidation), forcing a
  -- full rescan forever even though the cache is a valid superset.
  refresh_cache_file()
  -- As in `setup`: a verdict on the old file says nothing about the new one.
  state.unusable, state.rebuild_asked = false, false

  LOG.info("Added to cache roots: " .. dir)

  -- Rebuild cache to include new directory
  if rebuild then M.build_async(function() end) end
end

---Get cache state (for debugging)
---@return table state Current cache state
---@private
function M._get_state()
  return state
end

---Get cache config (for debugging/tests).
---@return CacheConfig config Current cache config
---@private
function M._get_config()
  return config
end

return M
