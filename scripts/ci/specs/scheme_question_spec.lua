---@diagnostic disable: duplicate-set-field
-- scripts/ci/specs/scheme_question_spec.lua
-- An address of any scheme but http, https and mailto is opened only after a question. lib.nvim puts it; without
-- lib.nvim, and with one that does not ask about schemes (no `is_program.asks_schemes`), the address is refused.
-- Nothing is opened: the opener and lib.nvim's modules are stand-ins.

---@param H table
return function(H)
  local external = require("gopath.external")
  local ASK, IS_PROGRAM = "lib.nvim.fs.open.ask_program", "lib.nvim.fs.open.is_program"
  local OPENER = "gopath.external.helpers.opener"

  local FOREIGN = {
    "ssh://git@host/repo",
    "ftp://files.example.org/pub",
    "magnet:?xt=urn:btih:abc",
    "vscode://file/x",
    "ms-settings:display",
    "url:https://example.com",
    " https://example.com",
    '"ms-settings:display',
    "https:file:///C:/x.exe",
    "https://example.com/\nx",
    "www.a:b@example.com",
    "foo:x/../y.md",
  }
  local AT_ONCE = {
    "https://example.com/a.exe",
    "HTTP://example.com",
    "MailTo:a@example.com",
    "www.example.com",
    "www.example.com:8080/x",
    "/tmp/note:1.pdf",
    "C:/docs/a.pdf",
  }

  ---@param lib table<string, any>  what stands in for lib.nvim's two modules
  ---@param target string
  ---@return integer opened
  ---@return any result
  ---@return string said
  local function run(lib, target)
    local opened, result = 0, nil
    local stand_ins = vim.tbl_extend("force", {
      [OPENER] = {
        open_with_system = function()
          opened = opened + 1
          return true
        end,
      },
    }, lib)
    local notes
    H.with_modules(stand_ins, function()
      notes = H.capture_notify(function()
        result = external.open(target)
      end)
    end)
    return opened, result, H.notify_text(notes)
  end

  -- an older ask_program hands every address on
  local function passes(_, open)
    return open()
  end
  local LIBS = {
    ["no lib.nvim"] = { [ASK] = false, [IS_PROGRAM] = false },
    ["a lib.nvim without the mark"] = { [ASK] = passes, [IS_PROGRAM] = {} },
    ["the mark alone"] = { [ASK] = false, [IS_PROGRAM] = { asks_schemes = true } },
  }

  for name, lib in pairs(LIBS) do
    H.check("external.open: a foreign scheme is refused with " .. name, function()
      for _, target in ipairs(FOREIGN) do
        local opened, result, said = run(lib, target)
        local what = vim.inspect(target)
        H.eq(opened, 0, "not opened: " .. what)
        H.eq(result, false, "reported as not opened: " .. what)
        H.match(said, "needs a newer lib.nvim", "and it is said: " .. what)
      end
    end)
    H.check("external.open: web, mail and paths are opened with " .. name, function()
      for _, target in ipairs(AT_ONCE) do
        local opened, result = run(lib, target)
        H.eq(opened, 1, "opened: " .. target)
        H.eq(result, true, target)
      end
    end)
  end

  H.check("external.open: a lib.nvim that asks gets the address", function()
    local asked = {}
    local lib = {
      [ASK] = function(target)
        asked[#asked + 1] = target
      end,
      [IS_PROGRAM] = { asks_schemes = true },
    }
    for i, target in ipairs(FOREIGN) do
      local opened, result = run(lib, target)
      H.eq(asked[i], target, "asked")
      H.eq(opened, 0, "nothing is opened while the question is open")
      H.eq(result, nil, "no result yet")
    end
  end)

  H.check("external.open: a file with a colon in its name stays a file", function()
    if vim.fn.has("win32") == 1 then
      print("n/a  no file name has a colon on Windows")
      return
    end
    local dir = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile({ "x" }, dir .. "/note:1.pdf")
    local cwd = vim.uv.cwd()
    vim.uv.chdir(dir)
    local ok, err = pcall(function()
      local opened = run(LIBS["no lib.nvim"], "note:1.pdf")
      H.eq(opened, 1, "it is there")
      opened = run(LIBS["no lib.nvim"], "note:2.pdf")
      H.eq(opened, 0, "no such file: an address")
    end)
    vim.uv.chdir(cwd)
    vim.fn.delete(dir, "rf")
    if not ok then error(err, 0) end
  end)
end
