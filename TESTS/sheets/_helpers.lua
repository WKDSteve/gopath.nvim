-- TESTS/sheets/_helpers.lua -- what the gopath.nvim test sheets need in their child editor. Not a sheet
-- (`testing.sheet` only reads *.sheet.lua); a sheet's first step runs it with `dofile`, the child's cwd is the
-- project root. The directory is in the spec's @cache-inputs, so a change here re-runs the sheets.

vim.opt.shortmess:append("I")
vim.o.swapfile = false
vim.o.hidden = true

-- Everything a sheet resolves lives in a temp directory, and that directory is the working directory.
_G.DIR = vim.fs.normalize(vim.fn.resolve(vim.fn.tempname()))
vim.fn.mkdir(_G.DIR, "p")
vim.cmd.cd(vim.fn.fnameescape(_G.DIR))

---What the plugin said so far (a long message would otherwise wait at a hit-enter prompt).
---@type string[]
_G.NOTES = {}
vim.notify = function(msg)
  _G.NOTES[#_G.NOTES + 1] = tostring(msg)
end

---Whether the plugin said `text` (plain), and forget what it said so far when it did.
---@param text string
---@return boolean
function _G.noted(text)
  local hit = table.concat(_G.NOTES, "\n"):find(text, 1, true) ~= nil
  if hit then _G.NOTES = {} end
  return hit
end

---Set the plugin up with the key names of the real config (lua/plugins/personal of the nvim config),
---with its caches and searches limited to the temp directory.
---@param opts table|nil
function _G.setup(opts)
  require("gopath").setup(vim.tbl_deep_extend("force", {
    deps_popup = false,
    mappings = {
      open_here = "gF",
      open_split = "g|",
      open_vsplit = "g\\",
      open_tab = "g}",
      copy_location = "gY",
      debug = "g?",
    },
    truncated = { cache_roots = { _G.DIR } },
    tailsearch = { roots = { _G.DIR } },
  }, opts or {}))
end

---Write a file below the temp directory.
---@param rel string
---@param lines string[]|nil
---@return string abs
function _G.write(rel, lines)
  local abs = _G.DIR .. "/" .. rel
  vim.fn.mkdir(vim.fs.dirname(abs), "p")
  vim.fn.writefile(lines or { "1", "2", "3", "4", "5", "6" }, abs)
  return abs
end

---One window, one tab, a scratch buffer holding `line`, the cursor on `col` (1-based, default the first column).
---@param line string
---@param col integer|nil
function _G.on(line, col)
  vim.cmd("silent! tabonly!")
  vim.cmd("silent! only!")
  vim.cmd("enew!")
  vim.bo.buftype = "nofile"
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { line })
  vim.api.nvim_win_set_cursor(0, { 1, (col or 1) - 1 })
end

---Whether the current buffer is the file `rel` of the temp directory, the cursor on `line` when given.
---@param rel string
---@param line integer|nil
---@return boolean
function _G.at(rel, line)
  local name = vim.fs.normalize(vim.fn.resolve(vim.api.nvim_buf_get_name(0)))
  local want = _G.DIR .. "/" .. rel
  local same = name == want
  if vim.fn.has("win32") == 1 then same = name:lower() == want:lower() end
  return same and (line == nil or vim.api.nvim_win_get_cursor(0)[1] == line)
end

---The shape of the current tab: "leaf" (one window), "col" (split) or "row" (vsplit).
---@return string
function _G.layout()
  return vim.fn.winlayout()[1]
end

---Whether a float is focused (the dialog of `create_on_missing`).
---@return boolean
function _G.dialog()
  return vim.api.nvim_win_get_config(0).relative ~= ""
end

---The current line.
---@return string
function _G.line()
  return vim.api.nvim_get_current_line()
end

---Run git in `dir` (relative to the temp directory) for a throwaway history; a failure raises. Identity, signing and
---line endings are fixed here so the history is the same on every machine.
---@param dir string
---@param args string[]
---@return string stdout without the trailing newline
function _G.git(dir, args)
  local cmd = {
    "git",
    "-c",
    "user.name=sheet",
    "-c",
    "user.email=sheet@example.invalid",
    "-c",
    "commit.gpgsign=false",
    "-c",
    "core.autocrlf=false",
    "-c",
    "init.defaultBranch=main",
  }
  vim.list_extend(cmd, args)
  -- A failure keeps git's own words (the hosted CI once failed here and only a stacktrace survived). One retry
  -- covers a transient failure (a lock, a busy temp directory); a second failure raises with both attempts.
  local failures = {}
  for _ = 1, 2 do
    local res = vim.system(cmd, { text = true, cwd = _G.DIR .. "/" .. dir }):wait()
    if res.code == 0 then return vim.trim(res.stdout or "") end
    failures[#failures + 1] = ("git %s (in %q): exit %s, stdout %q, stderr %q"):format(
      table.concat(args, " "),
      dir,
      tostring(res.code),
      vim.trim(res.stdout or ""),
      vim.trim(res.stderr or "")
    )
  end
  error(table.concat(failures, " | retry: "), 0)
end

---The system's openers as recorders, for a sheet with `fakes = { "xdg-open", "open", "explorer.exe", "rundll32.exe" }`.
---Defines `_G.handed()`: the argument lists handed over since the last call. Windows starts its openers by their full
---path, which a stand-in on the PATH does not catch: there lib.nvim's opener itself is replaced by a recording one.
---Under WSL the folder is stripped, and a path arrives as a Windows path. Call it before `_G.setup()`.
function _G.record_opener()
  local names = { "xdg-open", "open", "explorer.exe", "rundll32.exe" }
  local recorded, seen = {}, 0
  local windows = vim.fn.has("win32") == 1
  if windows then
    package.loaded["lib.nvim.cross.open_default"] = function(target)
      recorded[#recorded + 1] = { target }
      return true
    end
  elseif require("lib.nvim.cross.platform.is_wsl")() then
    local run = require("lib.nvim.cross.run")
    local detached = run.run_detached
    run.run_detached = function(argv, opts)
      argv[1] = argv[1]:match("[^/]*$")
      return detached(argv, opts)
    end
  end
  function _G.handed()
    local all = vim.deepcopy(recorded)
    if not windows then
      for _, call in ipairs(require("testing.fake_programs").read(vim.env.TESTING_FAKES)) do
        if vim.tbl_contains(names, call.program) then all[#all + 1] = call.argv end
      end
    end
    local new = vim.list_slice(all, seen + 1)
    seen = #all
    return new
  end
end

---Whether `argv`, what a program was started with, names exactly the file `rel` of the temp directory: the whole path
---as its last argument, on Linux and macOS with nothing before it but `flags`. Windows and WSL spell the path their own
---way (backslashes, a drive or `\\wsl...`), so there the end of it is compared.
---@param argv string[]
---@param rel string
---@param flags string[]|nil
---@return boolean
function _G.names(argv, rel, flags)
  local last = argv[#argv] or ""
  if vim.fn.has("win32") == 1 or require("lib.nvim.cross.platform.is_wsl")() then
    return vim.endswith((last:gsub("\\", "/")), "/" .. rel)
  end
  local want = vim.list_extend(vim.deepcopy(flags or {}), { _G.DIR .. "/" .. rel })
  return vim.deep_equal(argv, want)
end
