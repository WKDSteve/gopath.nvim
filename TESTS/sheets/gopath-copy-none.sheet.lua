-- gY on a machine without a clipboard provider (a bare Linux, an SSH session): with no clipboard program at all it
-- says that nothing was copied; with one, that program gets exactly the text, and it is named when it fails. The PATH of the child is one folder of
-- this sheet, so no program of the machine and no real clipboard is within reach; the stand-in there writes its
-- standard input to a file (`fakes` record the arguments only). gopath-copy-system.sheet.lua: the tool per platform.
-- No `feature`: on Windows and under WSL the sheet is a skip, on CI too, and no mistake of the provision there.
return {
  id = "gopath.copy-none",
  title = "gopath.nvim: gY without a clipboard program says so, and with one hands it the whole text",
  requires = {
    {
      lua = [[vim.fn.has("win32") == 0]],
      reason = "Windows always has a clipboard: Neovim's own provider and PowerShell, both by the system folder",
    },
    {
      lua = [[not require("lib.nvim.cross.platform.is_wsl")()]],
      reason = "WSL always has clip.exe: lib.nvim starts it by its full path, that is the real clipboard",
    },
  },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
      _G.BIN = _G.DIR .. "/bin"
      vim.fn.mkdir(_G.BIN, "p")
      vim.env.PATH = _G.BIN
      for _, name in ipairs({ "TMUX", "DISPLAY", "WAYLAND_DISPLAY", "SSH_TTY" }) do
        vim.env[name] = nil
      end
      -- Neovim looks for its provider again, in this environment. On macOS it takes pbcopy without a look at the PATH,
      -- so has("clipboard") stays 1 there; a name it does not know leaves it without a provider.
      vim.g.clipboard = vim.fn.has("mac") == 1 and "none" or nil
      vim.g.termfeatures = { osc52 = false }
      vim.g.loaded_clipboard_provider = nil
      vim.cmd("runtime autoload/provider/clipboard.vim")
      _G.setup()
      vim.env.SHEET = "expanded"
      _G.write("src/target.lua")
      for _, name in ipairs({ "two words.md", "a$SHEET.md", "a#1.md", "100%20.md", "it's.md" }) do
        _G.write("src/" .. name)
      end
      _G.TEXT = _G.DIR .. "/clipboard.txt"
      -- what the clipboard program was given since the last look
      _G.pasted = function()
        local f = io.open(_G.TEXT, "rb")
        if not f then return nil end
        local text = f:read("*a")
        f:close()
        return text
      end
      _G.copied = function(want)
        if not _G.noted("copied to clipboard") then return false end
        local text = _G.pasted()
        os.remove(_G.TEXT)
        return text == _G.DIR .. "/" .. want
      end]],
      note = "no clipboard provider and an empty PATH",
    },
    {
      expect = [[vim.fn.has("clipboard") == 0 and vim.fn.executable("xclip") == 0 and vim.fn.executable("pbcopy") == 0]],
      note = "there is no way to any clipboard",
    },

    { lua = [[_G.on("see src/target.lua:3:2 here", 6)]] },
    { keys = "gY", note = "gY: nothing can take the text, and gopath says so" },
    {
      wait = [[_G.NOTES[1] ~= nil]],
      timeout = 8000,
    },
    {
      expect = [[#_G.NOTES == 1 and not _G.NOTES[1]:find("copied to clipboard", 1, true)
        and _G.noted("could not copy to clipboard (no clipboard program)")]],
      note = "one message, the honest one",
    },

    {
      lua = [[for _, name in ipairs({ "xclip", "pbcopy" }) do
        local path = _G.BIN .. "/" .. name
        vim.fn.writefile({ "#!/bin/sh", "/bin/cat > '" .. _G.TEXT .. ".part' && /bin/mv '" .. _G.TEXT .. ".part' '" .. _G.TEXT .. "'" }, path)
        assert(vim.uv.fs_chmod(path, 493))
        require("lib.nvim.core").forget_exec(name) -- "not found" is remembered for the session
      end]],
      note = "now there is a clipboard program (xclip, pbcopy on macOS), still no provider",
    },
    { lua = [[_G.on("see src/target.lua:3:2 here", 6)]] },
    { keys = "gY", note = "gY: the program gets the path with line and column" },
    { wait = [[_G.copied("src/target.lua:3:2")]], timeout = 8000 },
    {
      lua = [[for _, name in ipairs({ "xclip", "pbcopy" }) do
        local path = _G.BIN .. "/" .. name
        vim.uv.fs_rename(path, path .. ".ok")
        vim.fn.writefile({ "#!/bin/sh", "exit 1" }, path)
        assert(vim.uv.fs_chmod(path, 493))
      end]],
      note = "the program is there and fails",
    },
    { keys = "gY", note = "gY: it names the program that failed" },
    {
      wait = [[_G.noted(vim.fn.has("mac") == 1 and "clipboard (failed: pbcopy)" or "clipboard (failed: xclip)")]],
      timeout = 8000,
    },
    {
      lua = [[for _, name in ipairs({ "xclip", "pbcopy" }) do
        assert(vim.uv.fs_rename(_G.BIN .. "/" .. name .. ".ok", _G.BIN .. "/" .. name))
      end]],
      note = "it works again",
    },
    { lua = [[_G.on('see "src/two words.md" here', 11)]] },
    { keys = "gY", note = "a name with a blank" },
    { wait = [[_G.copied("src/two words.md:1:1")]], timeout = 8000 },
    { lua = [[_G.on("src/a$SHEET.md")]] },
    { keys = "gY", note = "a name with a $ that reads like a set variable" },
    { wait = [[_G.copied("src/a$SHEET.md:1:1")]], timeout = 8000 },
    { lua = [[_G.on("src/a#1.md")]] },
    { keys = "gY", note = "a name with a #" },
    { wait = [[_G.copied("src/a#1.md:1:1")]], timeout = 8000 },
    { lua = [[_G.on("src/100%20.md")]] },
    { keys = "gY", note = "a name with a %" },
    { wait = [[_G.copied("src/100%20.md:1:1")]], timeout = 8000 },
    { lua = [[_G.on("src/it's.md")]] },
    { keys = "gY", note = "a name with a '" },
    { wait = [[_G.copied("src/it's.md:1:1")]], timeout = 8000 },
  },
}
