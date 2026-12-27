---@module 'gopath.commands'
---@brief User-facing commands: resolve & open / copy / debug / probe.
---Handles routing to appropriate opener based on user's chosen mode (edit/split/vsplit/tab).

local RESOLVE = require("gopath.resolve")
local CONFIG = require("gopath.config")
local OPEN = require("gopath.open")
local HELP = require("gopath.open.help")
local PLACE = require("gopath.open.place")
local LOG = require("gopath.util.log")

---These functions run on a key or a command: the path is looked up on another computer too.
---@type GopathResolveOpts
local ASKED = { shares = true }

local M = {}

---@private
---@param res GopathResult
---@param kind string
local function open_for_kind(res, kind)
  if res.kind == "help" then
    local target = (kind == "tab" and "tab")
      or ((kind == "window" or kind == "vsplit") and "window")
      or "edit"
    return HELP.open(res, { target = target })
  end
  return OPEN.open(res, kind or "edit")
end

---Open a result a caller already resolved itself (bypasses cursor
---re-resolution) -- for a caller like `gopath.integrations.menu` that
---resolved a right-click's context (cursor OR a live visual selection, via
---`gopath.resolve_selection`) once, up front, and needs to open exactly
---that same result once an action is chosen from the menu.
---
---A result that names several targets (a task id in two vaults) is picked from
---first, as gF does; a dismissed picker opens nothing.
---@param res GopathResult
---@param kind string|nil  "edit"|"window"|"vsplit"|"tab"|"explorer"|"filetree"
function M.open_result(res, kind)
  kind = kind or "edit"
  if res and res.unchecked then
    -- the user chose it: now it is looked up
    local st = vim.uv.fs_stat(res.path)
    res =
      vim.tbl_extend("force", res, { exists = st ~= nil and st.type == "file", unchecked = false })
  end
  if res and res.alternatives and #res.alternatives > 1 then
    local back = PLACE.for_result()
    require("gopath.resolvers.common.task_id").pick(res, function(choice)
      if choice and back(choice, kind) then open_for_kind(choice, kind) end
    end)
    return
  end
  open_for_kind(res, kind)
end

---Open a resolved result, applying the fuzzy-alternate fallback when the
---file does not exist. A missing file that fuzzy-alternate can't resolve
---either falls through to `gopath.open`, which offers to create it (see
---`gopath.create`) — a directory can't be "opened" in a buffer the way a
---file can, so there is no more silent "open nearest folder" fallback here.
---@private
---@param res GopathResult
---@param kind string
local function finish_open(res, kind)
  local cfg = CONFIG.get()

  if res.exists == false and cfg.alternate and cfg.alternate.enable then
    -- Try fuzzy alternate resolution (Levenshtein similarity in same dir).
    -- Callback-based: the picker can be asynchronous, so we may only fall
    -- through once it has actually reported back — otherwise the create-offer
    -- below opens on top of a picker that is still on screen.
    local alternate = require("gopath.alternate")
    local back = PLACE.for_result()
    alternate.try_resolve(res.path, {
      similarity_threshold = cfg.alternate.similarity_threshold or 75,
      mode = kind or "edit",
      range = res.range,
    }, function(handled)
      if handled then return end
      -- a list was dismissed: the offer to create the file is about this window, too
      if not back(res, kind) then return end
      open_for_kind(res, kind or "edit")
    end)
    return
  end

  open_for_kind(res, kind or "edit")
end

---Number of the latest jump (`goto_at_cursor`, `probe_selection`); an older one that is still searching opens nothing.
local search_seq = 0

---Number of the latest question to `resolve_here`.
local ask_seq = 0

---Where the user is now.
---@return fun(): boolean still_here Whether they are there when it is called
local function mark_place()
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local pos, tick = vim.api.nvim_win_get_cursor(win), vim.api.nvim_buf_get_changedtick(buf)
  return function()
    return vim.api.nvim_get_current_win() == win
      and vim.api.nvim_get_current_buf() == buf
      and vim.api.nvim_buf_get_changedtick(buf) == tick
      and vim.deep_equal(vim.api.nvim_win_get_cursor(win), pos)
  end
end

---Resolve what is under the cursor, and call `fn` with it: at once, unless the path index is needed and not in memory
---yet, or so large that asking it takes more than a moment. Then the index is asked first while the editor stays usable,
---and what is under the cursor is resolved again with its answers. A newer question, or a cursor that has moved on
---meanwhile, ends it: the answer would be about another place.
---@param fn fun(res: GopathResult|nil, err: string|nil)
local function resolve_here(fn)
  ask_seq = ask_seq + 1
  local seq = ask_seq
  local cache = require("gopath.truncated.cache")
  local answers = {}
  local still_here ---@type (fun(): boolean)|nil

  local function attempt()
    local left, res, err = cache.deferred(answers, function()
      return RESOLVE.resolve_at_cursor(ASKED)
    end)
    if not left then return fn(res, err) end

    still_here = still_here or mark_place()
    cache.answer(left, answers, function()
      if seq ~= ask_seq then return end
      if not still_here() then
        LOG.info("the cursor moved while the path index was asked: nothing done")
        return
      end
      attempt()
    end, function()
      return seq == ask_seq
    end)
  end
  attempt()
end

---Open what `goto_at_cursor` resolved, or search for it.
---@param res GopathResult|nil
---@param err string|nil
---@param kind string
---@param seq integer  number of the jump
local function goto_result(res, err, kind, seq)
  -- A folder that the text names as one: it is there, so nothing is searched for. The file manager and the tree show it,
  -- every other mode asks what to do with a folder.
  if res and res.folder then
    if kind == "explorer" or kind == "filetree" then
      res = vim.tbl_extend("force", res, { exists = true })
    end
    return open_for_kind(res, kind)
  end

  -- A folder is a target of the file manager and the tree only, and it is there: no search for a file of that name, and
  -- no file that the index has somewhere below it.
  if kind == "explorer" or kind == "filetree" then
    local folder, whole = require("gopath.resolvers.common.filetoken").folder()
    local guess = not res
      or res.exists == false
      or res.source == "tailsearch"
      or res.source == "linepath-tail"
    if folder and (whole or guess) then return open_for_kind(folder, kind) end
  end

  -- A task id that names several tasks (open and finished, or in two vaults):
  -- ask, and open the one picked. A dismissed picker opens nothing.
  if res and res.alternatives and #res.alternatives > 1 then
    local back = PLACE.for_result()
    require("gopath.resolvers.common.task_id").pick(res, function(choice)
      if choice and back(choice, kind) then finish_open(choice, kind) end
    end)
    return
  end

  -- Fast path: an existing file was resolved instantly (help, env, rtp, cache…).
  if res and res.exists ~= false then return finish_open(res, kind) end

  -- Nothing concrete yet → try an async live filesystem search before giving up.
  local cfg = CONFIG.get()
  local ts_cfg = cfg.tailsearch or {}
  if ts_cfg.enable == false then
    if res then return finish_open(res, kind) end
    LOG.warn("no match: " .. (err or "unknown"))
    return
  end

  local TS = require("gopath.resolvers.common.tailsearch")

  -- What to search for: the path as the text has it. `res.path` stands below the buffer's folder already, where the
  -- file is not; it is the source only for a result without the text (an absolute path, <cfile>).
  local tails = {} ---@type GopathWrittenPath[]
  local written = res and res.written
  if not res or res.source == "builtin-fallback" then
    written = require("gopath.resolvers.common.filetoken").written()
  end
  -- a `…` or `...` in front of a path: its first name may be cut, `…ssia.md`
  local U = require("gopath.util.path")
  local text = vim.api.nvim_get_current_line()
  for _, name in ipairs(written or {}) do
    local tail = TS.written_tail(name.path)
    if tail ~= "" then
      local cut = U.cut_before(name.path, tail) or U.cut_before(text, tail)
      tails[#tails + 1] =
        { path = tail, line = name.line, col = name.col, literal = name.literal, cut = cut }
    end
  end
  if #tails == 0 then
    local tail, line, col, cut
    if res and res.path and res.path ~= "" then
      tail = TS.sanitize(res.path)
      cut = U.cut_before(res.path, tail) or U.cut_before(text, tail)
      line = res.range and res.range.line
      col = res.range and res.range.col
    else
      local cfile = vim.fn.expand("<cfile>")
      if type(cfile) == "string" and cfile ~= "" then
        tail, line, col = TS.sanitize(cfile)
        cut = U.cut_before(cfile, tail) or U.cut_before(text, tail)
      end
    end
    if tail and tail ~= "" then tails[1] = { path = tail, line = line, col = col, cut = cut } end
  end

  if #tails == 0 then
    if res then return finish_open(res, kind) end
    LOG.warn("no match: " .. (err or "unknown"))
    return
  end

  -- The walk can take seconds: its answer belongs to this window and buffer, and to the latest question.
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()

  local function answer(found)
    vim.schedule(function()
      if seq ~= search_seq then return end
      if vim.api.nvim_get_current_win() ~= win or vim.api.nvim_get_current_buf() ~= buf then
        if found then LOG.info("found, but not opened here: " .. tostring(found.path)) end
        return
      end
      if found then return finish_open(found, kind) end
      -- Live search missed → fall back to whatever the sync pass produced
      -- (drives the alternate / nearest-folder fallbacks on the original path).
      if res then return finish_open(res, kind) end
      LOG.warn("no match for '" .. tails[#tails].path .. "'")
    end)
  end

  local announced = false
  ---Search for the `i`-th tail, and for the next one when it is not found.
  ---@param i integer
  local function search(i)
    local tail = tails[i]
    TS.resolve_async(tail.path, {
      roots = ts_cfg.roots,
      limit = ts_cfg.limit or 100,
      max_components = ts_cfg.max_components or 6,
      line = tail.line,
      col = tail.col,
      literal = tail.literal,
      cut = tail.cut,
    }, function(found)
      if not found and tails[i + 1] and seq == search_seq then return search(i + 1) end
      answer(found)
    end, function()
      -- on_live_start: only fires when the slow filesystem walk actually begins.
      if not announced then LOG.info("Dateisuche läuft…") end
      announced = true
    end)
  end
  search(1)
end

---Resolve and open with the specified window mode.
---
---The synchronous pipeline only consults instant sources (help, env, rtp, and
---the in-memory truncated-path cache). When it cannot find an existing file,
---the expensive filesystem search runs ASYNCHRONOUSLY so the UI never freezes:
---a "Dateisuche läuft…" message is shown and the buffer opens once a match is
---found.
---@param kind string  "edit"|"window"|"vsplit"|"tab"|"explorer"|"filetree"
---@see M.probe_selection
function M.goto_at_cursor(kind)
  search_seq = search_seq + 1
  local seq = search_seq
  resolve_here(function(res, err)
    if seq == search_seq then goto_result(res, err, kind or "edit", seq) end
  end)
end

---Open the commit hash under the cursor, asking where (web, float, split, vsplit, tab, current).
---@param target GopathCommitTarget|nil  skip the question
function M.ask_commit(target)
  resolve_here(function(res)
    if not res or res.kind ~= "commit" then
      LOG.warn("no commit hash under the cursor")
      return
    end
    local OC = require("gopath.open.commit")
    if target then
      OC.open(res, target)
    else
      OC.ask(res)
    end
  end)
end

---Check whether the path under cursor exists, without opening it.
---Reports existence; when missing, offers to create it (always offers, even
---if `create_on_missing.enable = false` — this is an explicit user action)
---and jumps into the freshly created file on confirmation.
function M.check_under_cursor()
  resolve_here(function(res, err)
    if not res or not res.path then
      LOG.warn("no match to check: " .. (err or "unknown"))
      return
    end

    if res.kind == "help" then
      LOG.info("help target — nothing to check: " .. tostring(res.subject))
      return
    end

    if res.kind == "url" then
      LOG.info("URL — nothing to check on disk: " .. res.path)
      return
    end

    if res.exists ~= false then
      LOG.info("exists: " .. res.path)
      return
    end

    local CREATE = require("gopath.create")
    local back = PLACE.for_result()
    CREATE.offer(res, function(created_res)
      if back(created_res, "edit") then OPEN.open(created_res, "edit") end
    end, { force = true })
  end)
end

---Why a copy failed, from what lib.nvim answers: the programs that failed, or that there is none. Short on purpose: a
---message wider than the command line asks for a key press. An older lib.nvim gives no reason.
---@param err string|nil
---@return string
local function copy_failure(err)
  if err then
    local failed = err:match("failed: .+$")
    if failed then return failed end
    if not err:find("no clipboard program found", 1, true) then return err end
  end
  if vim.fn.has("clipboard") == 0 then return "no clipboard program" end
  return "it did not take the text"
end

---Copy the resolved location to the system clipboard as "path:line:col".
function M.copy_location()
  resolve_here(function(res, err)
    if not res then
      LOG.warn("no match to copy: " .. (err or "unknown"))
      return
    end

    local l = res.range and res.range.line or 1
    local c = res.range and res.range.col or 1

    -- A URL has no line/col to append -- copy it verbatim so the clipboard
    -- content stays pasteable into a browser.
    --
    -- Both branches go through lib.nvim's verified writer rather than a bare
    -- vim.fn.setreg("+", ...): that call does not raise when there is no
    -- clipboard provider (or the build itself reports has("clipboard") == 0)
    -- -- it silently does nothing -- so a bare call was never proof anything
    -- actually reached the clipboard. Its own return value is checked here
    -- for the same reason: claiming "copied to clipboard" regardless of it
    -- would just move the same lie up one level.
    local copy = require("lib.nvim.cross.copy_to_clipboard")
    local text
    if res.kind == "url" or res.kind == "commit" then
      text = tostring(res.path or "?")
    else
      local left
      if res.kind == "help" then
        left = ("<help:%s>"):format(res.subject or "?")
      else
        left = tostring(res.path or "?")
      end
      text = ("%s:%d:%d"):format(left, l, c)
    end

    -- The callback form returns at once: without a provider the system tool
    -- (PowerShell Set-Clipboard, ...) runs in the background instead of
    -- freezing the editor for up to 700 ms. The verdict arrives on a later tick.
    copy(text, function(ok, why)
      if ok then
        LOG.info("copied to clipboard")
      else
        LOG.warn(("could not copy to clipboard (%s)"):format(copy_failure(why)))
      end
    end)
  end)
end

-- ── Visual selection helpers ─────────────────────────────────────────────────

---Read the text of the `'<`/`'>` visual selection (single line), or nil when
---the marks hold nothing usable.
---
---Deliberately does NOT gate on `nvim_get_mode()`. It used to, and that made
---the whole function dead code: by the time either caller runs, Visual mode is
---already over — a `:'<,'>Gopath probe` executes in command mode, and the
---visual keymap feeds `<Esc>` before its scheduled callback. `mode` was
---therefore never one of v/V/CTRL-V, the function always returned nil, and the
---visual probe silently degraded to `<cfile>`/`<cword>` in every case.
---
---Whether the marks are meaningful is the caller's knowledge, not something
---derivable here (they persist from any earlier selection), so callers only
---invoke this when they know a selection was actually given.
---@internal
---@return string|nil
local function get_visual_selection()
  ---@diagnostic disable-next-line: deprecated
  local srow, scol = unpack(vim.api.nvim_buf_get_mark(0, "<"))
  ---@diagnostic disable-next-line: deprecated
  local erow, ecol = unpack(vim.api.nvim_buf_get_mark(0, ">"))
  if srow == 0 or erow == 0 then return nil end
  local line = vim.api.nvim_buf_get_lines(0, srow - 1, srow, false)[1] or ""
  if srow ~= erow then return line:match("%S") and line or nil end
  local i = math.min(scol + 1, #line + 1)
  -- ecol is MAXCOL for a linewise selection; clamping keeps sub() in range.
  local j = math.min(ecol + 1, #line + 1)
  -- the mark is on the first byte of the last character
  if j <= #line then j = j + vim.str_utf_end(line, j) end
  if j < i then
    i, j = j, i
  end
  local slice = line:sub(i, j):gsub("^%s+", ""):gsub("%s+$", "")
  return slice ~= "" and slice or nil
end

---Get a path-ish token in normal mode (<cfile>, then <cword>).
---@internal
---@return string|nil
local function get_normal_token()
  local tok = vim.fn.expand("<cfile>")
  if type(tok) == "string" and tok ~= "" then return tok end
  tok = vim.fn.expand("<cword>")
  return (type(tok) == "string" and tok ~= "") and tok or nil
end

-- ── Probe command (pathprobe strategy) ───────────────────────────────────────

---Probe: resolve the path under cursor / in visual selection.
---
---Tries direct recognizers first (`gopath.resolve_selection`: a `$VAR/rest`
---reference or a URL, which tailsearch's filesystem suffix search has no way
---to recognize on its own) -- this is what lets a PARTIAL selection of one of
---those resolve, not just a partial selection of a plain file path. Falls
---back to tailsearch (suffix-based filesystem search, with vim.ui.select
---when multiple matches are found) for everything else.
---
---`opts.selection` is how a caller states that the `'<`/`'>` marks describe a
---selection made for THIS invocation — the marks alone can't say so, since they
---outlive whatever set them. Without it, the cursor token is used.
---
---`open_cmd = "filetree"`/`"explorer"` reveal the resolved result instead of
---opening a buffer for it — the same modes `gopath.open` already supports for
---the cursor-based `gT`/`gM` keymaps, now reachable for a (possibly partial)
---selection too. See `gopath.open.M.open` for what each mode does per result
---kind (e.g. a URL is never "revealed", it opens externally regardless).
---@param opts { open_cmd?: string, ask?: boolean, roots?: string[], max_components?: integer, selection?: boolean }|nil
function M.probe_selection(opts)
  opts = opts or {}
  local open_cmd = opts.open_cmd or "edit"
  local open_mode = open_cmd == "vsplit" and "vsplit"
    or open_cmd == "split" and "window"
    or open_cmd == "tab" and "tab"
    or open_cmd == "explorer" and "explorer"
    or open_cmd == "filetree" and "filetree"
    or "edit"

  local raw = (opts.selection and get_visual_selection()) or get_normal_token()
  if not raw then
    LOG.warn("No path-like token under cursor / in selection")
    return
  end

  local direct = require("gopath.resolve_selection").resolve_text(raw)
  if direct then
    -- A reveal takes a folder too, and `exists` answers for files only.
    local reveals = open_mode == "explorer" or open_mode == "filetree"
    if
      reveals
      and direct.kind == "file"
      and direct.exists == false
      and require("gopath.util.path").is_dir(direct.path)
    then
      direct = vim.tbl_extend("force", direct, { exists = true })
    end
    open_for_kind(direct, open_mode)
    return
  end

  local cfg = CONFIG.get()
  local ts_cfg = cfg.tailsearch or {}
  local TS = require("gopath.resolvers.common.tailsearch")

  search_seq = search_seq + 1
  local seq = search_seq
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local still_here = mark_place()
  local back = PLACE.for_result()

  TS.probe(raw, {
    text = vim.api.nvim_get_current_line(),
    roots = opts.roots or ts_cfg.roots,
    max_components = opts.max_components or ts_cfg.max_components or 6,
    limit = ts_cfg.limit or 100,
    ask = opts.ask ~= false and ts_cfg.ask_on_ambiguous ~= false,
    -- Asked before the picker opens: that one takes the focus itself.
    wanted = function(matches, walked)
      if seq ~= search_seq then return false end
      -- The walk can take seconds: there, as in `goto_at_cursor`, the cursor may have moved on.
      local here
      if walked then
        here = vim.api.nvim_get_current_win() == win and vim.api.nvim_get_current_buf() == buf
      else
        here = still_here()
      end
      if here or #matches == 0 then return true end
      LOG.info("found, but not opened here: " .. matches[1])
      return false
    end,
  }, function(res, reason)
    if reason == "cancelled" then
      -- The user dismissed the disambiguation picker: not a failed search.
      return
    end
    if not res then
      LOG.warn("probe: no match found for '" .. raw .. "'")
      return
    end
    if back(res, open_mode) then open_for_kind(res, open_mode) end
  end)
end

-- ─── Debug command ────────────────────────────────────────────────────────────

---@class GopathDebugInfo
---@field filetype   string
---@field cfile      string
---@field chain      LuaChainInfo|nil
---@field bind_sz    integer
---@field bind_map   LuaBindingMap
---@field identifier string|nil
---@field cache_info { files:integer, last_built:integer|nil, needs_refresh:boolean }|nil
---@field result     GopathResult|nil
---@field error      string|nil

---@private
---@return GopathDebugInfo
local function collect_debug_info()
  local info = {
    filetype = vim.bo.filetype or "?",
    cfile = vim.fn.expand("<cfile>"),
    chain = nil,
    bind_sz = 0,
    bind_map = {},
    identifier = nil,
    cache_info = nil,
    result = nil,
    error = nil,
  }

  pcall(function()
    info.chain = require("gopath.resolvers.lua.chain").get_chain_at_cursor()
  end)

  pcall(function()
    info.bind_map = require("gopath.resolvers.lua.binding_index").get_map()
    for _ in pairs(info.bind_map) do
      info.bind_sz = info.bind_sz + 1
    end
  end)

  pcall(function()
    local TS = require("gopath.providers.treesitter")
    local node = TS.node_at_cursor()
    if node and node:type() == "identifier" then
      info.identifier = vim.treesitter.get_node_text(node, 0)
    end
  end)

  pcall(function()
    local cache = require("gopath.truncated.cache")
    cache.load_from_disk()
    local state = cache._get_state()
    info.cache_info = {
      files = #(state.paths or {}),
      last_built = state.last_built,
      needs_refresh = cache.needs_refresh(),
    }
  end)

  info.result, info.error = RESOLVE.resolve_at_cursor(ASKED)
  return info
end

---@private
---@param info GopathDebugInfo
---@return string[]
local function format_debug_lines(info)
  local t = {
    "=== Gopath Debug ===",
    "  Filetype:   " .. info.filetype,
    "  <cfile>:    " .. info.cfile,
    "  Identifier: " .. (info.identifier or "nil"),
  }

  if info.chain then
    t[#t + 1] = "  Chain: " .. info.chain.base .. " -> " .. table.concat(info.chain.chain, ".")
  else
    t[#t + 1] = "  Chain: nil"
  end

  t[#t + 1] = "  Binding map size: " .. info.bind_sz
  if info.bind_sz > 0 then
    t[#t + 1] = "  Bindings (sample):"
    local n = 0
    for id, mod in pairs(info.bind_map) do
      t[#t + 1] = string.format("    %s -> %s", id, mod)
      n = n + 1
      if n >= 3 then break end
    end
  end

  -- The local first, then the check on the local: narrowing a *field* does not
  -- carry into a fresh read of it, so every `ci.x` below read as maybe-nil.
  local ci = info.cache_info
  if ci then
    t[#t + 1] = "  Cache:"
    t[#t + 1] = "    Files indexed:  " .. ci.files
    t[#t + 1] = "    Last built:     "
      .. (ci.last_built and os.date("%Y-%m-%d %H:%M:%S", ci.last_built) or "never")
    t[#t + 1] = "    Needs refresh:  " .. (ci.needs_refresh and "yes" or "no")
  end

  local res = info.result
  if res then
    t[#t + 1] = "  Result:"
    t[#t + 1] = "    language:   " .. (res.language or "?")
    t[#t + 1] = "    kind:       " .. (res.kind or "?")
    t[#t + 1] = "    path:       " .. tostring(res.path)
    t[#t + 1] = "    source:     " .. (res.source or "?")
    t[#t + 1] = "    confidence: " .. tostring(res.confidence)
    t[#t + 1] = "    exists:     " .. tostring(res.exists)
    if res.range then
      t[#t + 1] = "    range:      line="
        .. tostring(res.range.line)
        .. "  col="
        .. tostring(res.range.col)
    else
      t[#t + 1] = "    range:      nil"
    end
  else
    t[#t + 1] = "  Result: nil"
    t[#t + 1] = "  Error:  " .. (info.error or "unknown")
  end

  t[#t + 1] = "===================="
  return t
end

---Show detailed resolution information via vim.notify.
function M.debug_under_cursor()
  local info = collect_debug_info()
  local lines = format_debug_lines(info)
  LOG.info(table.concat(lines, "\n"))
end

---Rewrite an absolute path on the current line (or, with `opts.selection`,
---just the visually selected span of it) whose root segment is a configured
---directory name (e.g. "repos") back into `$VAR` form -- any drive letter,
---any OS. Also recognises a relative Markdown-link path that resolves under
---that root once joined to the buffer's own directory.
---@param opts { selection?: boolean }|nil
---@see gopath.env_shorten
function M.shorten_to_env(opts)
  require("gopath.env_shorten").shorten_current_line(opts)
end

---Rewrite literal occurrences of a configured "well-known" directory (e.g.
---vim.fn.stdpath("config")) on the current line (or, with `opts.selection`,
---just the visually selected span) back into `$VAR` form. Also recognises a
---relative Markdown-link path that resolves under that directory once
---joined to the buffer's own directory.
---@param opts { selection?: boolean }|nil
---@see gopath.env_shorten
function M.shorten_to_known_dir(opts)
  require("gopath.env_shorten").shorten_current_line_known(opts)
end

return M
