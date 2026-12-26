-- Bindings checklist: gM and gT. gM runs the real reveal of lib.nvim against stand-ins for the programs it starts
-- (`fakes`: PowerShell on Windows, a file manager on Linux, `open` on macOS), so the call itself is checked: the full
-- path of exactly this file or folder (names with a blank, $, #, % and ' too), with the option that selects a file.
-- That the file manager shows it is the `manual` part. gT with the real filetree.nvim: gopath-filetree.sheet.lua.
return {
  id = "gopath.reveal",
  feature = "gopath.reveal",
  title = "gopath.nvim: gM and gT hand the resolved file over and open no buffer",
  task = "gopath.nvim/gm-gt-echt-pruefen",
  -- what lib.nvim's reveal_in_fm starts: powershell/pwsh (win_reveal.ps1), nautilus (the first manager that selects a
  -- file on Linux), xdg-open (a folder on Linux), open -R (macOS), and under WSL powershell.exe/pwsh.exe through Windows interop (explorer.exe is its
  -- fallback there). On Windows explorer.exe is only the fallback when PowerShell fails, and a stand-in answers 0.
  fakes = {
    "powershell",
    "pwsh",
    "nautilus",
    "xdg-open",
    "open",
    "powershell.exe",
    "pwsh.exe",
    "explorer.exe",
  },
  manual = {
    "The file manager of the system comes to the front, with the file of gM selected or the folder open",
  },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
      _G.setup()
      _G.write("src/target.lua")
      _G.write("src/pic.png")
      vim.env.SHEET = "expanded" -- set on purpose: a $ in a name is no variable
      -- each name, and a neighbour it would turn into when it is cut or expanded
      for _, name in ipairs({ "two words.md", "a$SHEET.md", "a#1.md", "100%20.md", "it's.md" }) do
        _G.write("src/" .. name)
        _G.write("dir " .. name .. "/x.txt")
      end
      for _, name in ipairs({ "two", "aexpanded.md", "a", "100", "it", "dir/x.txt" }) do
        _G.write("src/" .. name)
      end
      -- An image viewer: vim.ui.open must not be reached by gM.
      vim.ui.open = function(path)
        _G.LAUNCHED = path
        return nil, "not in a test"
      end
      -- the calls of the stand-ins since the last look
      local fakes = require("testing.fake_programs")
      _G.seen = 0
      _G.revealed = function()
        local all = fakes.read(vim.env.TESTING_FAKES)
        local new = vim.list_slice(all, _G.seen + 1)
        _G.seen = #all
        return new
      end
      -- gT: the adapter got the file
      _G.in_tree = function(tail)
        local path = _G.REVEALED
        _G.REVEALED = nil
        return path ~= nil and vim.endswith(vim.fs.normalize(path), tail) and vim.bo.buftype == "nofile"
      end
      -- gM: one program was started, for exactly this path; `file` says that it has to select it
      _G.handed = function(rel, file)
        local new = _G.revealed()
        if #new ~= 1 or vim.bo.buftype ~= "nofile" then return false end
        local program, argv = new[1].program, new[1].argv
        if program:find("^p[ow]") then
          -- ... -File <win_reveal.ps1> -Path <path> [-Select]: the path is one argument, nothing doubled or escaped
          local at = 0
          for i = 1, #argv do
            if argv[i] == "-File" then at = i break end
          end
          local script = ((argv[at + 1] or ""):gsub("\\", "/"))
          if at == 0 or not vim.endswith(script, "/win_reveal.ps1") or argv[at + 2] ~= "-Path" then return false end
          if argv[at + 4] ~= (file and "-Select" or nil) or #argv ~= at + (file and 4 or 3) then return false end
          return _G.names({ argv[at + 3] }, rel)
        end
        if vim.fn.has("mac") == 1 then return program == "open" and _G.names(argv, rel, file and { "-R" } or {}) end
        return program == (file and "nautilus" or "xdg-open") and _G.names(argv, rel)
      end]],
    },
    {
      expect = [[type(require("lib.nvim.cross.reveal_in_fm")) == "function"]],
      note = "lib.nvim's reveal is there: without it gopath would start explorer.exe itself, which no stand-in covers",
    },

    { lua = [[_G.on("src/target.lua")]] },
    { keys = "gM", note = "gM: the file goes to the file manager, no buffer" },
    { wait = [[_G.handed("src/target.lua", true)]] },
    { keys = ":Gopath open explorer<CR>" },
    { wait = [[_G.handed("src/target.lua", true)]] },

    { lua = [[_G.on("src/pic.png")]] },
    { keys = "gM", note = "gM goes before the image heuristic: revealed, not launched" },
    { wait = [[_G.handed("src/pic.png", true) and _G.LAUNCHED == nil]] },

    { lua = [[_G.on("./src/", 3)]] },
    {
      keys = "gM",
      note = "gM on a folder: the file manager gets the folder itself, nothing is selected",
    },
    { wait = [[_G.handed("src", false)]] },
    { lua = [[_G.on('see "src/two words.md" here', 11)]] },
    { keys = "gM", note = "a name with a blank, in quotes" },
    { wait = [[_G.handed("src/two words.md", true)]] },
    { lua = [[_G.on('see "dir two words.md/" here', 11)]] },
    { keys = "gM", note = "and a folder with a blank and that name" },
    { wait = [[_G.handed("dir two words.md", false)]] },
    { lua = [[_G.on('see "src/a$SHEET.md" here', 11)]] },
    { keys = "gM", note = "a name with a $ that reads like a set variable" },
    { wait = [[_G.handed("src/a$SHEET.md", true)]] },
    { lua = [[_G.on('see "dir a$SHEET.md/" here', 11)]] },
    { keys = "gM", note = "and a folder with a blank and that name" },
    { wait = [[_G.handed("dir a$SHEET.md", false)]] },
    { lua = [[_G.on('see "src/a#1.md" here', 11)]] },
    { keys = "gM", note = "a name with a #" },
    { wait = [[_G.handed("src/a#1.md", true)]] },
    { lua = [[_G.on('see "dir a#1.md/" here', 11)]] },
    { keys = "gM", note = "and a folder with a blank and that name" },
    { wait = [[_G.handed("dir a#1.md", false)]] },
    { lua = [[_G.on('see "src/100%20.md" here', 11)]] },
    { keys = "gM", note = "a name with a %" },
    { wait = [[_G.handed("src/100%20.md", true)]] },
    { lua = [[_G.on('see "dir 100%20.md/" here', 11)]] },
    { keys = "gM", note = "and a folder with a blank and that name" },
    { wait = [[_G.handed("dir 100%20.md", false)]] },
    { lua = [[_G.on("see \"src/it's.md\" here", 11)]] },
    { keys = "gM", note = "a name with a '" },
    { wait = [[_G.handed("src/it's.md", true)]] },
    { lua = [[_G.on("see \"dir it's.md/\" here", 11)]] },
    { keys = "gM", note = "and a folder with a blank and that name" },
    { wait = [[_G.handed("dir it's.md", false)]] },

    { lua = [[_G.on("src/no-such-thing.txt")]] },
    { keys = "gM", note = "gM on a missing path warns and offers nothing" },
    { wait = [[_G.noted("cannot reveal")]], timeout = 8000 },
    { expect = [[not _G.dialog() and #_G.revealed() == 0]], note = "nothing was started" },

    { lua = [[_G.on("src/target.lua")]] },
    { keys = "gT", note = "gT without filetree.nvim: a warning" },
    { wait = [[_G.noted("filetree.nvim not available")]] },
    {
      lua = [[package.loaded["filetree"] = {
        is_initialized = function()
          return true
        end,
        adapter = function()
          return {
            open_reveal = function(path)
              _G.REVEALED = path
              return true
            end,
          }
        end,
      }]],
      note = "a stand-in for filetree.nvim's adapter, which is not on the runtimepath",
    },
    { keys = "gT", note = "gT: the file goes to the tree, no buffer" },
    { wait = [[_G.in_tree("src/target.lua")]] },
    { lua = [[_G.on('see "dir two words.md/" here', 11)]] },
    { keys = "gT", note = "gT on a folder: the tree gets the folder" },
    { wait = [[_G.in_tree("/dir two words.md")]] },
    { lua = [[_G.on("src/target.lua")]] },
    { keys = ":Gopath open filetree<CR>" },
    { wait = [[_G.in_tree("src/target.lua")]] },
  },
}
