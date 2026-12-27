---@module 'gopath.resolvers.common.env_path'
--- Resolves paths prefixed with environment variable references.
--- Supports $VAR/rest, ${VAR}/rest, $VAR\rest and ${VAR}\rest syntax.
---
--- IMPORTANT: This resolver deliberately bypasses vim.fn.expand("<cfile>")
--- and reads the raw line text directly. expand() would corrupt tokens like
--- $REPOS_DIR\foo by prepending cwd before env_path ever runs.
---
--- A name is looked up in this order: a root of lib.nvim's registry
--- (`lib.nvim.fs.roots`: the user's `setup` roots, roots other plugins
--- registered, `$REPOS_DIR`, and `$NVIM_CONFIG_DIR` = `stdpath("config")`),
--- then the real environment (any variable, `$HOME`, `$TEMP`, ...), then
--- `env_variable_resolution.shorten_known_dirs` -- see gopath.util.known_dirs.
--- A real environment variable wins over a known dir of the same name.
---
--- `M.resolve_text(text)` resolves already-known text directly (no cursor
--- involved) -- used for a visual selection that covers only part of a
--- $VAR/rest reference; see gopath.commands.probe_selection.

local U = require("gopath.util.path")
local LOC = require("gopath.util.location")
local LOG = require("gopath.util.log")
local KNOWN_DIRS = require("gopath.util.known_dirs")
local roots = require("lib.nvim.fs.roots")

local M = {}

-- ---------------------------------------------------------------------------
-- Token extraction (raw, no expand())
-- ---------------------------------------------------------------------------

--- Extract the raw token at the cursor from the current line without calling
--- vim.fn.expand(), which would corrupt $ prefixes.
--- Accepts $, {, } as valid token characters in addition to path characters.
--- NOTE: Parentheses are intentionally excluded from path_chars so that
--- Markdown link syntax  [text]($VAR/path)  does not include the surrounding
--- parentheses in the token.
---@internal
---@return string|nil
local function raw_token_at_cursor()
  local line = U.blank_signs(vim.api.nvim_get_current_line())
  local col = vim.api.nvim_win_get_cursor(0)[2] + 1 -- convert to 1-based

  -- Characters valid inside a path token including env-var syntax.
  -- Backslash included for Windows paths.
  -- Parentheses are deliberately excluded: they delimit Markdown link URLs
  -- like [text]($VAR/path) and must not become part of the token.
  -- \128-\255: the bytes of a non-ASCII letter (`$HOME/Übersicht.md`).
  local path_chars = "[%w/\\%.%-%_:~@%+%$%{%}\128-\255]"

  local start_col = col
  while start_col > 1 do
    if not line:sub(start_col - 1, start_col - 1):match(path_chars) then break end
    start_col = start_col - 1
  end

  local end_col = col
  while end_col <= #line do
    if not line:sub(end_col, end_col):match(path_chars) then break end
    end_col = end_col + 1
  end
  end_col = end_col - 1

  if start_col > end_col then return nil end

  local tok = line:sub(start_col, end_col):gsub("^%s+", ""):gsub("%s+$", "")
  return tok ~= "" and tok or nil
end

-- ---------------------------------------------------------------------------
-- Parsing helpers
-- ---------------------------------------------------------------------------

--- Try to match a $VAR or ${VAR} prefix in raw token.
--- Both forward-slash and backslash separators are accepted.
---@internal
---@param raw string
---@return string|nil var_name
---@return string|nil remainder  -- path after the variable reference and separator
local function parse_env_token(raw)
  if not raw or raw == "" then return nil, nil end

  -- ${VAR}/rest  or  ${VAR}\rest  or  ${VAR} (no separator)
  local var, rest = raw:match("^%$%{([%w_]+)%}[/\\]?(.*)")
  if var then return var, rest or "" end

  -- $VAR/rest  or  $VAR\rest  or  $VAR (no separator)
  -- Use [/\\] as the required separator to avoid matching $VAR.field chains.
  -- Also accept end-of-string so bare "$VAR" resolves to the directory.
  var, rest = raw:match("^%$([%w_]+)[/\\](.*)")
  if var then return var, rest or "" end

  -- Bare "$VAR" with nothing after it
  var = raw:match("^%$([%w_]+)$")
  if var then return var, "" end

  return nil, nil
end

--- Resolve a name against `env_variable_resolution.shorten_known_dirs`
--- (a "well-known" directory gopath can compute on its own, e.g.
--- NVIM_CONFIG_DIR -> vim.fn.stdpath("config")) -- the fallback for a name
--- that is not set as a real environment variable.
---@internal
---@param name string
---@return string|nil
local function resolve_known_dir(name)
  local cfg = require("gopath.config").get()
  local opt = cfg.env_variable_resolution
  return KNOWN_DIRS.lookup(opt and opt.shorten_known_dirs, name)
end

--- Resolve an environment variable name to its string value.
--- A root of lib.nvim's registry comes first: it knows roots that have no
--- environment variable at all (a user's `extra` root), and takes
--- `$NVIM_CONFIG_DIR` from `stdpath("config")` rather than from a variable a
--- parent Neovim may have left behind. vim.env is checked next (reflects
--- runtime vim.env assignments); os.getenv after it, for variables inherited
--- from the shell; a configured "well-known" directory (see
--- `resolve_known_dir`) is the last resort, so a real environment variable
--- of the same name wins over it.
---@internal
---@param name string
---@return string|nil
local function resolve_var(name)
  local _, root = roots.match("$" .. name)
  if root then return root end

  -- vim.env can be nil in some minimal Neovim builds; guard it.
  if type(vim.env) == "table" then
    local v = vim.env[name]
    if type(v) == "string" and v ~= "" then return v end
  end

  local v = os.getenv(name)
  if type(v) == "string" and v ~= "" then return v end

  return resolve_known_dir(name)
end

--- Join a resolved variable value with the path remainder.
--- Normalizes all separators to forward slashes, then strips duplicate
--- slashes introduced by trailing separators in the variable value.
---@internal
---@param base string  resolved variable value, e.g. "E:\repos\" or "/home/user/repos"
---@param rest string  remainder after the variable, e.g. "myproject/foo.md"
---@return string      absolute path with forward slashes, no trailing slash
local function join_env_path(base, rest)
  -- Normalize both parts: backslash -> forward slash, strip trailing slash.
  base = base:gsub("\\", "/"):gsub("/$", "")
  rest = rest:gsub("\\", "/"):gsub("^/+", "")

  if rest == "" then return base end

  return base .. "/" .. rest
end

-- ---------------------------------------------------------------------------
-- Public resolver
-- ---------------------------------------------------------------------------

--- Resolve an already-known raw token (`$VAR/rest` etc.) -- the shared tail
--- of `M.resolve()` (cursor-based) and `M.resolve_text()` (a caller already
--- holds the text, e.g. a visual selection). Does NOT re-check the
--- `enable` flag; both public entry points do that themselves first.
---@internal
---@param raw string
---@return GopathResult|nil
local function resolve_raw(raw)
  local var_name, remainder = parse_env_token(raw)
  if not var_name then
    return nil -- Token does not start with an env-var reference.
  end

  local var_value = resolve_var(var_name)
  if not var_value then
    LOG.debug(string.format("env_path: variable not set: $%s", var_name))
    return nil
  end

  -- Separate an optional :line or :line:col suffix from the path component.
  -- LOC.parse_location handles all known formats (:N, :N:M, (N), +N).
  local parsed_loc = LOC.parse_location(remainder or "")
  local clean_path = parsed_loc.path or (remainder or "")

  -- Build the absolute path and let Neovim canonicalize it.
  local joined = join_env_path(var_value, clean_path)
  local abs = vim.fn.fnamemodify(joined, ":p")

  -- fnamemodify(":p") may re-introduce a trailing separator on directories;
  -- strip it so downstream exists() works correctly.
  abs = abs:gsub("[/\\]$", "")

  local exists = U.exists(abs)

  LOG.debug(
    string.format(
      "env_path: $%s=%s  ->  %s  (exists=%s)",
      var_name,
      var_value,
      abs,
      tostring(exists)
    )
  )

  return {
    language = vim.bo.filetype or "text",
    kind = "file",
    path = abs,
    range = LOC.create_range(parsed_loc.line, parsed_loc.col),
    chain = nil,
    source = "env-path",
    confidence = exists and 0.95 or 0.4,
    exists = exists,
  }
end

--- Main resolver entry point required by the GopathResult contract.
--- Returns a GopathResult when the token under the cursor starts with
--- a resolvable environment variable reference, nil otherwise.
---@return GopathResult|nil
function M.resolve()
  -- Guard: respect the user's opt-in/opt-out flag.
  local cfg = require("gopath.config").get()
  local opt = cfg.env_variable_resolution
  if not (opt and opt.enable) then return nil end

  -- Read the raw token directly from the line buffer.
  -- Do NOT use P.expand_cfile() here: vim.fn.expand() would resolve $VAR
  -- relative to cwd before we can intercept it.
  local raw = raw_token_at_cursor()
  -- `$VAR/app/[id]/page.tsx`: brackets delimit a link, unless they are a folder's name
  local bracketed = require("gopath.providers.token").bracketed_at_cursor("%$%{%}")
  if bracketed and bracketed:find("^%$") then raw = bracketed end
  if not raw then return nil end

  return resolve_raw(raw)
end

--- Resolve `text` directly, e.g. a visual selection that may cover only
--- PART of a recognized `$VAR/rest` reference (a caller like
--- `gopath.commands.probe_selection` already knows the exact substring, so
--- there is no cursor/token to extract it from). Same rules as `M.resolve()`
--- otherwise, including the `enable` flag.
---@param text string
---@return GopathResult|nil
function M.resolve_text(text)
  local cfg = require("gopath.config").get()
  local opt = cfg.env_variable_resolution
  if not (opt and opt.enable) then return nil end
  if type(text) ~= "string" or text == "" then return nil end

  return resolve_raw(text)
end

return M
