---@module 'gopath.truncated.finder'
---@brief Live filesystem search for truncated path tails.
--- Called by `gopath.resolvers.common.tailsearch` when the in-memory cache misses.
--- Tries fd/fdfind first, falls back to rg.

local LOG = require("gopath.util.log")
local PATH = require("gopath.util.path")

local M = {}
local uv = vim.uv or vim.loop

---Detect which external search tool is available on `$PATH`.
---@internal
---@return string|nil  "fd" | "fdfind" | "rg" | nil
local function detect_tool()
  for _, bin in ipairs({ "fd", "fdfind" }) do
    if vim.fn.executable(bin) == 1 then return bin end
  end
  if vim.fn.executable("rg") == 1 then return "rg" end
  return nil
end

---Whether `abs` ends with `tail` on a segment boundary.
---@internal
---@param abs string
---@param tail string
---@return boolean
local function path_ends_with(abs, tail)
  abs = (abs or ""):gsub("\\", "/")
  tail = (tail or ""):gsub("\\", "/")
  if #tail > #abs then return false end
  if abs:sub(-#tail) ~= tail then return false end
  if #abs == #tail then return true end
  return abs:sub(#abs - #tail, #abs - #tail) == "/"
end

---Pull excluded-dir / max-depth settings from the truncated config (with
---sensible fallbacks) so the async walk matches the cache's scan behaviour.
---@internal
---@return table<string, boolean> excluded, integer max_depth
local function walk_settings()
  local excluded = {
    [".git"] = true,
    [".github"] = true,
    [".svn"] = true,
    [".hg"] = true,
    ["node_modules"] = true,
    ["target"] = true,
    ["build"] = true,
    ["dist"] = true,
    [".cache"] = true,
    [".venv"] = true,
    ["venv"] = true,
    ["__pycache__"] = true,
    [".nuxt"] = true,
    [".next"] = true,
    [".turbo"] = true,
    ["tmp"] = true,
    ["temp"] = true,
    ["vendor"] = true,
  }
  local max_depth = 8
  local ok, cfg = pcall(function()
    return require("gopath.config").get()
  end)
  if ok and cfg and cfg.truncated then
    if type(cfg.truncated.excluded_dirs) == "table" then
      excluded = {}
      for _, d in ipairs(cfg.truncated.excluded_dirs) do
        excluded[d] = true
      end
    end
    if type(cfg.truncated.max_depth) == "number" then
      -- allow a couple of extra levels for tail matches that sit deeper than
      -- the cache index would normally reach
      max_depth = cfg.truncated.max_depth + 2
    end
  end
  return excluded, max_depth
end

---Search one root directory for files whose basename matches the tail's filename.
---All results are filtered by path_ends_with. The tools follow links and read what git ignores, so the folders of
---`truncated.excluded_dirs` (`.git`, `node_modules`, ...) are left out, as in the async walk.
---@internal
---@param tail string  e.g. "neo-tree/ui/renderer.lua"
---@param root string  directory to search
---@param tool string  "fd" | "fdfind" | "rg"
---@return string[]
local function search_root(tail, root, tool)
  local basename = tail:match("([^/]+)$") or tail
  local excluded = vim.tbl_keys((walk_settings()))
  table.sort(excluded)
  ---@param name string
  ---@return string
  local function literal(name)
    return (name:gsub("[%*%?%[%]{}!\\]", "\\%0"))
  end

  local cmd
  if tool == "fd" or tool == "fdfind" then
    -- the name is text, not a pattern (`a+b.md`), and may start with a dash
    cmd = { tool, "--type", "f", "--hidden", "--follow", "--no-ignore-vcs", "--fixed-strings" }
    for _, name in ipairs(excluded) do
      cmd[#cmd + 1] = "--exclude=" .. literal(name)
    end
    vim.list_extend(cmd, { "--", basename, root })
  else
    cmd = { "rg", "--files", "--hidden", "--follow", "--no-ignore-vcs" }
    cmd[#cmd + 1] = "--glob=**/" .. literal(basename)
    -- behind the name: the last glob that matches wins. Without a slash: a root may itself lie below `build`.
    for _, name in ipairs(excluded) do
      cmd[#cmd + 1] = "--glob=!" .. literal(name)
    end
    vim.list_extend(cmd, { "--", root })
  end

  local ok, proc = pcall(vim.system, cmd, { text = true })
  if not ok or not proc then return {} end
  local res = proc:wait()
  -- the exit code is not the answer: rg reports 2 for one unreadable folder and still lists the rest
  if not res or not res.stdout or res.stdout == "" then return {} end

  local out = {}
  for line in res.stdout:gmatch("[^\r\n]+") do
    if line ~= "" then
      local norm = vim.fs.normalize(line, { expand_env = false })
      if path_ends_with(norm, tail) then out[#out + 1] = norm end
    end
  end
  return out
end

---Default roots when none are supplied: cwd + nvim config/data/cache.
---@internal
---@return string[]
local function default_roots()
  local cwd = (uv.cwd and uv.cwd()) or vim.fn.getcwd()
  local roots = {}
  if cwd and cwd ~= "" then roots[#roots + 1] = cwd end
  for _, sp in ipairs({ "config", "data", "cache" }) do
    local p = vim.fn.stdpath(sp)
    if type(p) == "string" and p ~= "" then roots[#roots + 1] = p end
  end
  return roots
end

---Find files whose absolute path ends with `tail`.
---@param tail string  cleaned tail (no :line:col, normalized slashes)
---@param opts table|nil  { roots?: string[], limit?: integer }
---@return string[]  absolute paths, sorted by root priority
function M.find(tail, opts)
  if not tail or tail == "" then return {} end
  opts = opts or {}

  local roots = opts.roots
  if not roots or #roots == 0 then roots = default_roots() end

  local tool = detect_tool()
  if not tool then
    LOG.warn("truncated.finder: no external search tool (install fd or rg)")
    return {}
  end

  local limit = opts.limit or 100
  local seen = {}
  local results = {}

  for _, root in ipairs(roots) do
    for _, p in ipairs(search_root(tail, root, tool)) do
      if not seen[p] then
        seen[p] = true
        results[#results + 1] = p
        if #results >= limit then return results end
      end
    end
  end

  return results
end

-- ── Async live search (non-blocking) ─────────────────────────────────────────

---Non-blocking variant of `find`. Walks `roots` with bounded concurrency via
---libuv `fs_scandir` (no external tool required) and collects files whose path
---ends with `tail`. Stops early once `limit` matches are found. A linked file counts as a file; a linked folder is
---walked when it leads out of the roots (dotfiles), once, and never when it holds a root or the home folder.
---@param tail string  cleaned tail (no :line:col, normalized slashes)
---@param opts table|nil  { roots?: string[], limit?: integer, max_concurrency?: integer }
---@param on_done fun(matches: string[])  called once with all matches (may be async)
function M.find_async(tail, opts, on_done)
  if not tail or tail == "" then
    on_done({})
    return
  end
  opts = opts or {}

  local roots = opts.roots
  if not roots or #roots == 0 then roots = default_roots() end

  local limit = opts.limit or 100
  local concurrency = opts.max_concurrency or 16
  local excluded, max_depth = walk_settings()

  local queue = {} -- pending { dir, depth }
  local walked = {} -- real paths of the roots and of the linked folders that were followed
  local seen = {} -- de-dupe matches
  local results = {}
  local active = 0
  local qhead = 1
  local done = false

  -- one spelling to compare real paths: Windows answers with backslashes and folds case
  local windows = vim.fn.has("win32") == 1
  ---@param p string|nil
  ---@return string|nil
  local function real_path(p)
    local real = p and uv.fs_realpath(p)
    if not real then return nil end
    real = real:gsub("\\", windows and "/" or "\\"):gsub("/+$", "")
    return windows and real:lower() or real
  end

  for i = 1, #roots do
    if type(roots[i]) == "string" and roots[i] ~= "" then
      queue[#queue + 1] = { dir = roots[i], depth = 0 }
      walked[#walked + 1] = real_path(roots[i])
    end
  end
  local home = real_path(uv.os_homedir()) or ""

  ---@param dir string
  ---@return boolean
  local function follow(dir)
    local real = real_path(dir)
    if not real then return false end
    for _, w in ipairs(walked) do
      if real == w or vim.startswith(real, w .. "/") or vim.startswith(w, real .. "/") then
        return false
      end
    end
    -- the home folder or what holds it, the root of the disk included
    if real == home or vim.startswith(home .. "/", real .. "/") then return false end
    walked[#walked + 1] = real
    return true
  end

  ---Signal completion exactly once, handing control back to the main loop.
  ---@internal
  local function finish()
    if done then return end
    done = true
    -- Always hand control back on the main loop: callers touch vim.* APIs
    -- (vim.bo, vim.cmd, …) that are unsafe in a libuv fast-event context.
    vim.schedule(function()
      on_done(results)
    end)
  end

  local pump -- forward declaration

  ---Scan one directory; push child dirs back onto the queue, collect matches.
  ---@internal
  ---@param item { dir:string, depth:integer }
  local function scan_one(item)
    uv.fs_scandir(item.dir, function(err, handle)
      if done then return end
      if err or not handle then
        active = active - 1
        pump()
        return
      end

      while true do
        local name, typ = uv.fs_scandir_next(handle)
        if not name then break end

        local full = item.dir .. "/" .. name
        local linked = typ == "link"
        typ = PATH.entry_type(full, typ)
        if typ == "file" then
          local norm = vim.fs.normalize(full, { expand_env = false })
          if path_ends_with(norm, tail) and not seen[norm] then
            seen[norm] = true
            results[#results + 1] = norm
            if #results >= limit then
              active = active - 1
              finish()
              return
            end
          end
        elseif
          typ == "directory"
          and not excluded[name]
          and item.depth < max_depth
          and (not linked or follow(full))
        then
          queue[#queue + 1] = { dir = full, depth = item.depth + 1 }
        end
      end

      active = active - 1
      pump()
    end)
  end

  ---Fill available concurrency slots from the queue; finish when fully drained.
  ---@internal
  pump = function()
    if done then return end
    while active < concurrency and qhead <= #queue do
      local item = queue[qhead]
      qhead = qhead + 1
      active = active + 1
      scan_one(item)
    end
    if active == 0 and qhead > #queue then finish() end
  end

  if #queue == 0 then
    vim.schedule(finish)
  else
    pump()
  end
end

return M
