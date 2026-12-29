---@module 'gopath.resolvers.common.filetoken'
---@brief Resolve the token under the cursor as a plain file path.
---@description
--- Language-agnostic resolver that operates on vim's `<cfile>` expansion.
--- It is intentionally conservative: it only hands back a result when the
--- raw token looks like an actual path on disk (has path separators, a known
--- file extension, a location suffix, etc.). Dotted identifiers without
--- separators — such as Lua module names like "a.b.c.d" — are rejected here
--- so that language-specific resolvers (require_path, …) can handle them.

local P = require("gopath.providers.builtin")
local U = require("gopath.util.path")
local LOC = require("gopath.util.location")
local CROSS = require("gopath.util.cross")

local M = {}

---Heuristic: decide whether `str` is plausibly a file path rather than a
---language construct (a Lua module name, a method chain, …).
---
--- REJECT rules (applied first, short-circuit):
---   • Dotted identifiers with no path separator → treated as module/symbol
---     names UNLESS the final segment is a well-known file extension.
---
--- ACCEPT rules (any one is sufficient):
---   • Has a file extension   → "foo/bar.lua", "README.md"
---   • Has a path separator   → "src/utils", "C:\foo\bar"
---   • Starts with ~/ or ./   → home-relative or CWD-relative
---   • Has a location suffix  → "file:42" or "file(10)"
---   • Starts with ...        → truncated path from error output
---
---@internal
---@param str string
---@return boolean
local function looks_like_path(str)
  if not str or str == "" then return false end

  -- REJECT: dotted identifier without path separators (covers both two-segment
  -- "a.b" and multi-segment "a.b.c.d" module names).
  -- Exception: the last segment is a recognised file extension, which means
  -- something like "README.md" should still be accepted.
  if str:match("^[%w_][%w_%.]+") and not str:match("[/\\]") then
    local common_exts = {
      lua = 1,
      txt = 1,
      md = 1,
      vim = 1,
      json = 1,
      toml = 1,
      yaml = 1,
      py = 1,
      js = 1,
      ts = 1,
      html = 1,
      css = 1,
    }
    local ext = str:match("%.([^%.]+)$")
    if not (ext and common_exts[ext]) then
      return false -- looks like a module/symbol, not a path
    end
  end

  -- ACCEPT: has any common file extension at the end
  if str:match("%.[a-zA-Z][a-zA-Z0-9]*$") then return true end

  -- ACCEPT: contains a path separator
  if str:match("[/\\]") then return true end

  -- ACCEPT: home-relative or CWD-relative prefix
  if str:match("^[~%.][\\/]") then return true end

  -- ACCEPT: carries a location suffix (:42, (10), …)
  if str:match(":%d+") or str:match("%(%d+%)") then return true end

  -- ACCEPT: truncated path from error output / terminal
  if str:match("^%.%.%.") then return true end

  return false
end

---Strip noise prefixes and parse an optional :line[:col] suffix.
---@internal
---@param raw string
---@return { path:string, line:integer|nil, col:integer|nil }|nil
local function parse_token(raw)
  if not raw or raw == "" then return nil end

  local cleaned = raw
  for _, prefix in ipairs({ "^Error%s+in%s+", "^%s*at%s+", "^%s*in%s+", "^%s*from%s+" }) do
    cleaned = cleaned:gsub(prefix, "")
  end

  local parsed = LOC.parse_location(cleaned)
  if not parsed.path or parsed.path == "" then return nil end

  local path = parsed.path
  path = path:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1") -- strip quotes
  path = CROSS.to_forward(path) -- normalize separators to "/"
  path = path:gsub("^%.%.%./", "") -- strip leading .../ (truncated)
  path = path:gsub("^%./", "") -- strip leading ./ (relative)
  path = path:gsub("^%s+", ""):gsub("%s+$", "") -- trim

  if not looks_like_path(path) then return nil end

  return { path = path, line = parsed.line, col = parsed.col }
end

---The token at the cursor, parsed, without the sign behind it that belongs to the text: `a.lua:3:2: message`,
---`see a.lua.`, and the `(3,2)` of a compiler message, at whose comma the token ends.
---@internal
---@param raw string
---@return { path:string, line:integer|nil, col:integer|nil }|nil
local function parse_cursor_token(raw)
  local token = raw:gsub("[,;:]+$", ""):gsub("([^%./\\])%.$", "%1")
  local head, lnum = token:match("^(.-)%((%d+)$")
  if head and head ~= "" then
    local col = vim.api.nvim_get_current_line():match(vim.pesc(token) .. ",%s*(%d+)%)")
    if col then
      local parsed = parse_token(head)
      if parsed then
        parsed.line, parsed.col = tonumber(lnum), tonumber(col)
      end
      return parsed
    end
  end
  local parsed = parse_token(token)
  -- `File "a.py", line 3`, as Python writes it
  if parsed and not parsed.line then
    local named = vim.api.nvim_get_current_line():match(vim.pesc(token) .. "[\"'], line (%d+)")
    if named then
      parsed.line, parsed.col = tonumber(named), 1
    end
  end
  return parsed
end

---The file under the cursor whose name holds a `#` (`a#b.md`): the token stops there, since `#b` is an anchor
---in most links. Taken only when a file has that very name.
---@internal
---@return table|nil
local function name_with_hash()
  local name = vim.fn.expand("<cfile>")
  if type(name) ~= "string" or not name:find("#", 1, true) then return nil end
  local path = U.exists(name) and name or (vim.fn.expand("%:p:h") .. "/" .. name)
  if not U.exists(path) then return nil end
  local lnum = vim.api.nvim_get_current_line():match(vim.pesc(name) .. ":(%d+)")
  return { path = path, line = tonumber(lnum) }
end

---The file under the cursor whose name holds a `%` or a `'` (`100%.md`, `it's.md`): the token stops there, so the
---file `it` beside it would be opened instead. A `'` is mostly a quote and a `%` can be anything in a text, so the
---name is taken only when a file has that very name.
---@internal
---@return table|nil
local function name_with_sign()
  local TOKEN = require("gopath.providers.token")
  -- `a%b#c.md` is a name first, then `a%b` with an anchor
  for _, signs in ipairs({ "#$%%'", "$%%'" }) do
    local token = TOKEN.extract_at_cursor(signs)
    if token and token:find("[%%']") then
      local bare = token:gsub("^'(.*)'(:[%d:]+)$", "%1%2"):gsub("^'(.*)'$", "%1")
      local loc = LOC.parse_location((bare:gsub("[%.,;:]+$", "")))
      local name = CROSS.to_forward(loc.path or "")
      if name:find("[%%']") then
        for _, path in ipairs({ name, vim.fn.expand("%:p:h") .. "/" .. name }) do
          if U.exists(path) then return { path = path, line = loc.line, col = loc.col } end
        end
      end
    end
  end
  return nil
end

---The pairs that enclose a whole path in a text, as Lua patterns.
local ENCLOSED =
  { '()"([^"]+)"()', "()'([^']+)'()", "()`([^`]+)`()", "()(%b())()", "()<([^<>]+)>()" }

---Whether `path`, a text with a blank, is one name also when no such file exists, and not a word in front of a path
---(`see docs/a.md`, `nvim docs/a.md`). `before` is what stands in front of it.
---@internal
---@param path string
---@param before string
---@return boolean
local function is_one_name(path, before)
  if before:find("%]%($") or before:find("%]%(<$") then return true end -- the target of a Markdown link
  if before:sub(-1) == "(" then return false end
  if path:find("%.%a%w*%s") then return false end -- `a.md b.md`, two names
  if path:match("^%S*"):find("/", 1, true) then return true end -- `docs/my notes.md`
  if path:find("/", 1, true) then
    -- `my docs/a.md` when there is such a folder
    return U.is_dir(vim.fn.expand("%:p:h") .. "/" .. vim.fs.dirname(path))
  end
  return before:sub(-1) ~= "`" -- code is more often `nvim a.md`
end

---The texts that enclose the cursor, without the signs around them.
---@internal
---@return { text: string, from: integer, to: integer }[]  `from` is where the opening sign stands, `to` is behind the closing one
local function enclosed_at_cursor()
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2] + 1
  local out = {}
  for _, pattern in ipairs(ENCLOSED) do
    for from, text, to in line:gmatch(pattern) do
      if col >= from and col < to then
        out[#out + 1] = { text = vim.trim((text:gsub("^%((.*)%)$", "%1"))), from = from, to = to }
      end
    end
  end
  return out
end

---`path` as it is when it is absolute, else from the working folder and from the buffer's folder, the first that
---`is` accepts. A path on another computer is not among them: a host that does not answer blocks the editor.
---@internal
---@param path string  with forward slashes
---@param is fun(p: string): boolean
---@return string|nil
local function on_disk(path, is)
  if path == "" or path:match("^//") or path:find("://", 1, true) then return nil end
  if path:match("^~/") then path = vim.fs.normalize(path, { expand_env = false }) end
  local bases = { "" }
  if not (path:match("^/") or CROSS.has_drive(path)) then
    bases = {
      CROSS.to_forward(vim.fn.getcwd()) .. "/",
      CROSS.to_forward(vim.fn.expand("%:p:h")) .. "/",
    }
  end
  for _, base in ipairs(bases) do
    if is(base .. path) then return vim.fs.normalize(base .. path, { expand_env = false }) end
  end
  return nil
end

---The answer for a folder whose name is marked as one: like every folder it is no file (`exists = false`), and `folder`
---says that it is there.
---@internal
---@param path string
---@return GopathResult
local function folder_result(path)
  return {
    language = vim.bo.filetype or "text",
    kind = "file",
    path = path,
    range = nil,
    chain = nil,
    source = "builtin",
    confidence = 0.75,
    exists = false,
    folder = true,
  }
end

---The target of the Markdown link under the cursor that is percent-encoded (`my%20notes.md`), decoded and without its
---anchor. nil for an address, and for a target without such a sign.
---@internal
---@return string|nil
local function encoded_target()
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2] + 1
  for from, inner, to in line:gmatch("()%b[](%b())()") do
    if col >= from and col < to then
      local target = vim.trim(inner:sub(2, -2))
      target = target:match("^<([^>]*)>") or target:match("^%S+") or ""
      target = target:gsub("#.*$", "")
      if not target:find("%%%x%x") or target:find("^%a[%w+.-]*:") then return nil end
      return (
        target:gsub("%%(%x%x)", function(hex)
          return string.char(tonumber(hex, 16))
        end)
      )
    end
  end
  return nil
end

---The answer for such a link: the file of the decoded name, or that name as one that is not there. A file that is
---called like the encoded text is found before this is asked.
---@internal
---@return GopathResult|nil
local function decoded_link()
  local name = encoded_target()
  if not name or name:find("%c") then return nil end
  name = CROSS.to_forward(name)
  local file = on_disk(name, U.exists)
  if not file then
    local dir = on_disk(name, U.is_dir)
    if dir then return folder_result(dir) end
  end
  local abs = file
  if not abs then
    abs = name
    if not (abs:match("^[/~]") or CROSS.has_drive(abs)) then
      abs = CROSS.to_forward(vim.fn.expand("%:p:h")) .. "/" .. abs
    end
    abs = vim.fs.normalize(abs, { expand_env = false })
  end
  return {
    language = vim.bo.filetype or "text",
    kind = "file",
    path = abs,
    range = nil,
    chain = nil,
    source = "builtin",
    confidence = file and 0.75 or 0.3,
    exists = file ~= nil,
    written = not file and { { path = name, literal = true, whole = true } } or nil,
  }
end

---`My\ Folder/a.md:2`: a blank written with a backslash is part of the name. Only when something has that name, and
---nothing has the name that the backslash read as a separator gives (`My/ Folder/a.md`).
---@internal
---@return GopathResult|nil
local function escaped_name()
  local line = vim.api.nvim_get_current_line()
  if not line:find("\\ ") then return nil end
  local col = vim.api.nvim_win_get_cursor(0)[2] + 1
  local chars = "^[%w/\\%.%-%_:%(%)%+~@#%$%%\128-\255]"
  local blanked = U.blank_signs(line)
  local from, i = nil, 1
  local text ---@type string|nil
  while i <= #blanked + 1 do
    local width = blanked:sub(i, i + 1) == "\\ " and 2 or blanked:find(chars, i) and 1 or 0
    if width > 0 then
      from = from or i
      i = i + width
    else
      if from and col >= from and col < i then
        text = line:sub(from, i - 1)
        break
      end
      from, i = nil, i + 1
    end
  end
  if not text or not text:find("\\ ") then return nil end

  if text:sub(1, 1) == "(" then text = text:sub(2):gsub("%)$", "") end
  text = text:gsub("[%.,;:]+$", "")
  local written = LOC.parse_location(text)
  if on_disk(CROSS.to_forward(written.path), U.exists) then return nil end
  if on_disk(CROSS.to_forward(written.path), U.is_dir) then return nil end

  local loc = LOC.parse_location((text:gsub("\\ ", " ")))
  local name = CROSS.to_forward(loc.path)
  local file = on_disk(name, U.exists)
  if not file then
    local dir = on_disk(name, U.is_dir)
    return dir and folder_result(dir)
  end
  return {
    language = vim.bo.filetype or "text",
    kind = "file",
    path = file,
    range = LOC.create_range(loc.line, loc.col),
    chain = nil,
    source = "builtin",
    confidence = 0.75,
    exists = true,
  }
end

---The folder with a blank in its name that quotes, brackets or a link enclose.
---@internal
---@return GopathResult|nil
local function enclosed_folder()
  for _, found in ipairs(enclosed_at_cursor()) do
    if found.text:find("%s") then
      local dir = on_disk(CROSS.to_forward(found.text), U.is_dir)
      if dir then return folder_result(dir) end
    end
  end
  return nil
end

---The path at the cursor that begins with `${NAME}/` or `%NAME%/` for a variable that is not set, or nil. Written so,
---it is a variable and no folder alias (`$lib/x.ts` may be one), so what stands behind it is not the file meant.
---@internal
---@return string|nil
local function unset_variable_path()
  local token = require("gopath.providers.token").extract_at_cursor("%$%{%}%%")
  if not token then return nil end
  token = token:gsub("^.-([%$%%])", "%1", 1):gsub("[%.,;:]+$", "")
  local name = token:match("^%${([%w_]+)}[/\\]") or token:match("^%%([%a_][%w_]*)%%[/\\]")
  if not name then return nil end
  local value = vim.env[name]
  if value and value ~= "" then return nil end
  return token
end

---The file names under the cursor that the token cuts, whole:
---  * with a blank, `"docs/my notes.md"`, `[text](docs/my notes.md)`: only what encloses the name says where it begins.
---    An extension at its end is asked for, unless a file has that very name (`"my docs/LICENSE"`).
---  * with a `$`, `$types.ts`, `src/$gen/x.lua`. The token leaves it out, since `$lib/x.ts` is often an alias for
---    `lib/x.ts`: the name with the `$` comes first, the token after it.
---@internal
---@return GopathWrittenPath[] names  `whole` marks one that a new file may be called
local function literal_names()
  local line = vim.api.nvim_get_current_line()
  local out = {}
  ---@param loc { path: string, line: integer|nil, col: integer|nil }
  ---@param before string|nil  what stands in front of a name with a blank
  local function add(loc, before)
    if loc.path:find("://", 1, true) then return end
    local path = CROSS.to_forward(loc.path)
    out[#out + 1] = {
      path = path,
      whole = not before or is_one_name(path, before),
      line = loc.line,
      col = loc.col,
      literal = true,
    }
  end

  for _, found in ipairs(enclosed_at_cursor()) do
    local loc = LOC.parse_location(found.text)
    if not loc.line then
      loc.line = tonumber(line:match("^, line (%d+)", found.to)) -- `File "my dir/a.py", line 3`
    end
    if
      loc.path:find("%s")
      and (loc.path:find("%.%w+$") or on_disk(CROSS.to_forward(loc.path), U.exists))
    then
      add(loc, line:sub(1, found.from))
    end
  end

  local token = require("gopath.providers.token").extract_at_cursor("$")
  if token and token:find("$", 1, true) then
    local loc = LOC.parse_location((token:gsub("[%.,;:]+$", "")))
    -- `$obj.field` is as little a path as `obj.field`
    if looks_like_path((loc.path:gsub("%$", ""))) then add(loc) end
  end
  local bracketed = require("gopath.providers.token").bracketed_at_cursor("$")
  if bracketed then
    local loc = LOC.parse_location(bracketed)
    add(loc)
    out[#out].atomic = true
  end

  local unset = unset_variable_path()
  if unset then
    add(LOC.parse_location(unset))
    out[#out].atomic = true
  end
  return out
end

---The first of `names` that is a file: from the working folder, from the buffer's folder, or in the index.
---@internal
---@param names GopathWrittenPath[]
---@return GopathWrittenPath|nil
local function find_literal(names)
  local ts_cfg = require("gopath.config").get().tailsearch or {}
  local text = vim.api.nvim_get_current_line()
  for _, name in ipairs(names) do
    for _, path in ipairs({ name.path, vim.fn.expand("%:p:h") .. "/" .. name.path }) do
      if U.exists(path) then return { path = path, line = name.line, col = name.col } end
    end
    if ts_cfg.enable ~= false then
      local TS = require("gopath.resolvers.common.tailsearch")
      local tail = TS.written_tail(name.path)
      local hit = TS.resolve_cached(tail, {
        max_components = ts_cfg.max_components or 6,
        literal = true,
        cut = U.cut_before(name.path, tail) or U.cut_before(text, tail),
      })
      if hit and U.exists(hit.path) then
        return { path = hit.path, line = name.line, col = name.col }
      end
    end
  end
  return nil
end

---The paths under the cursor as the text has them, for a search: the names the token cuts, then the token. An absolute
---path is not among them, it is where it says or nowhere.
---@return GopathWrittenPath[]
function M.written()
  local out = literal_names()
  local atomic = vim.tbl_filter(function(name)
    return name.atomic
  end, out)
  -- what the token cuts out of such a path (`/page.tsx`, `id`) is another file
  local raw = #atomic == 0 and P.expand_cfile() or nil
  local token = raw and parse_cursor_token(raw)
  if token then out[#out + 1] = token end
  return vim.tbl_filter(function(name)
    return not (name.path:match("^[/\\~]") or CROSS.has_drive(name.path))
  end, out)
end

---The folder under the cursor, for the file manager and filetree.nvim: every other target is a file, so `resolve`
---answers "not there" for a folder. Looked up like a file: from the working folder, then from the buffer's folder.
---@return GopathResult|nil
---@return boolean whole  the name holds a blank or a sign at which the token ends: a file found by the token is another
function M.folder()
  local TOKEN = require("gopath.providers.token")
  local names = {} ---@type { path: string, whole: boolean }[]
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2] + 1
  for _, pattern in ipairs(ENCLOSED) do
    for from, text, to in line:gmatch(pattern) do
      if col >= from and col < to then
        local name = vim.trim((text:gsub("^%((.*)%)$", "%1")))
        if name:find("[%s#%$%%']") then names[#names + 1] = { path = name, whole = true } end
      end
    end
  end
  local bracketed = TOKEN.bracketed_at_cursor("$")
  if bracketed then names[#names + 1] = { path = bracketed, whole = true } end
  for _, signs in ipairs({ "#$%%'", "$%%'", "" }) do
    local token = TOKEN.extract_at_cursor(signs)
    -- a bare word is a word: a folder is written with a separator
    if token and token:find("[/\\]") then
      token = token:gsub("^'(.*)'$", "%1")
      names[#names + 1] = { path = token, whole = token:find("[#%$%%']") ~= nil }
      names[#names + 1] = { path = (token:gsub("[%.,;:]+$", "")), whole = names[#names].whole }
    end
  end

  for _, name in ipairs(names) do
    local path = CROSS.to_forward(name.path)
    -- no look at a share: a host that does not answer blocks the editor
    if path ~= "" and not path:match("^//") and not path:find("://", 1, true) then
      if path:match("^~/") then path = vim.fs.normalize(path, { expand_env = false }) end
      local bases = { "" }
      if not (path:match("^/") or CROSS.has_drive(path)) then
        bases = {
          CROSS.to_forward(vim.fn.getcwd()) .. "/",
          CROSS.to_forward(vim.fn.expand("%:p:h")) .. "/",
        }
      end
      for _, base in ipairs(bases) do
        if U.is_dir(base .. path) then
          return {
            language = vim.bo.filetype or "text",
            kind = "file",
            path = vim.fs.normalize(base .. path, { expand_env = false }),
            range = nil,
            chain = nil,
            source = "builtin",
            confidence = 0.75,
            exists = true,
          },
            name.whole
        end
      end
    end
  end
  return nil, false
end

---The answer for a name with a blank or a `$` that no file has: the file beside the buffer that would have it.
---@internal
---@param names GopathWrittenPath[]
---@return GopathResult|nil  nil when none of `names` is surely one name
local function missing_literal(names)
  for _, name in ipairs(names) do
    if name.whole then
      local abs = name.path
      if not (abs:match("^[/~]") or CROSS.has_drive(abs)) then
        abs = CROSS.to_forward(vim.fn.expand("%:p:h")) .. "/" .. abs
      end
      abs = vim.fs.normalize(abs, { expand_env = false })
      local exists = U.exists(abs)
      return {
        language = vim.bo.filetype or "text",
        kind = "file",
        path = abs,
        range = LOC.create_range(name.line, name.col),
        chain = nil,
        source = "builtin",
        confidence = exists and 0.75 or 0.3,
        exists = exists,
        written = not exists and M.written() or nil,
      }
    end
  end
  return nil
end

---@return GopathResult|nil
function M.resolve()
  local escaped = escaped_name()
  if escaped then return escaped end
  local literals = literal_names()
  local parsed = name_with_hash() or name_with_sign()
  if not parsed then
    local link = decoded_link()
    if link then return link end
  end
  parsed = parsed or find_literal(literals)
  if not parsed then
    for _, name in ipairs(literals) do
      -- not there: a part of it that the token cuts out is not what the text names
      if name.atomic then return missing_literal({ name }) end
    end
  end
  if not parsed then
    local folder = enclosed_folder()
    if folder then return folder end
  end
  if not parsed then
    local raw = P.expand_cfile()
    parsed = raw and parse_cursor_token(raw)
  end
  if not parsed then return missing_literal(literals) end

  local token = parsed.path

  -- URLs (http://, https://, ftp://, www., ...) are already a complete
  -- target. None of the searches below make sense for them, and the
  -- cwd-join fallback further down would corrupt them into a bogus local
  -- path like "docs/ROADMAP/personal/http://www.google.com". Hand them
  -- back verbatim so gopath.external can open them in the browser.
  --
  -- `gopath.resolve` already catches these one step earlier (and from the raw
  -- line, so query strings survive); this guard exists for the callers that
  -- invoke filetoken directly.
  local ok_url, URL = pcall(require, "gopath.util.url")
  if ok_url and URL.is_strict_url(token) then
    return {
      language = vim.bo.filetype or "text",
      kind = "url",
      path = token,
      range = nil,
      chain = nil,
      source = "url",
      confidence = 0.9,
      exists = true,
    }
  end

  -- Search 1: vim &path
  local abs = U.search_with_vim_path(token)

  -- Search 2: rtp tail strip (handles ".../lua/foo/bar.lua")
  if not abs then
    local tail = token:match("/lua/(.+)$")
    if tail then abs = U.search_in_rtp({ tail }) end
  end

  -- Search 3: partial rtp match on last 2-3 segments
  if not abs then
    local segs = vim.split(token, "/", { trimempty = true, plain = true })
    for k = math.max(1, #segs - 2), math.max(1, #segs - 1) do
      local t = table.concat(segs, "/", k)
      abs = U.search_in_rtp({ t })
      if abs then break end
    end
  end

  -- Tailsearch fast path: consult ONLY the in-memory cache here. The live
  -- filesystem walk is intentionally NOT run inside the synchronous pipeline —
  -- it would block the UI for seconds on large trees. When the cache misses,
  -- we hand back the speculative (exists=false) result below and the command
  -- layer performs the search asynchronously (see commands.goto_at_cursor).
  if not abs then
    local cfg = require("gopath.config").get()
    if cfg.tailsearch and cfg.tailsearch.enable ~= false then
      local ok, TS = pcall(require, "gopath.resolvers.common.tailsearch")
      if ok then
        local res = TS.resolve_cached(token, {
          line = parsed.line,
          col = parsed.col,
          max_components = cfg.tailsearch.max_components or 6,
          cut = U.cut_before(vim.api.nvim_get_current_line(), token),
        })
        -- the index is up to one refresh old: a file that is gone is left to the live search
        if res and U.exists(res.path) then return res end
      end
    end
  end

  -- Build absolute path even if not found (last resort).
  -- CROSS.has_drive handles "C:/" / "C:\" prefixes cross-platform.
  if not abs then
    if token:match("^[/\\]") or CROSS.has_drive(token) then
      abs = token
    else
      local cwd = vim.fn.expand("%:p:h")
      abs = vim.fn.fnamemodify(cwd .. "/" .. token, ":p")
    end
  end

  -- Canonicalize to forward slashes regardless of which search produced `abs`
  -- (search_with_vim_path / rtp return native "\" paths on Windows, and so does
  -- expand("%:p:h")). gopath stores forward-slash paths internally; the open
  -- layer converts back to OS-native via lib.nvim.
  abs = CROSS.to_forward(abs)

  local exists = U.exists(abs)
  local missing = not exists and missing_literal(literals)
  if missing then return missing end

  return {
    language = vim.bo.filetype or "text",
    -- A plain path is a "file", found or not (GopathKind): "module" is a language module that a
    -- require/import resolver found. The context menu reveals only kind == "file".
    kind = "file",
    path = abs,
    range = LOC.create_range(parsed.line, parsed.col),
    chain = nil,
    source = "builtin",
    confidence = exists and 0.75 or 0.3,
    exists = exists,
    written = not exists and M.written() or nil,
  }
end

return M
