-- gF hands a URL to the real default browser of the machine (task gopath.nvim/abnahme-runde-gopath-nvim-im-echten-
-- editor, point "gF auf einer URL"; the image: gopath-external-real-image). gopath.external checks the hand-over against
-- stand-ins; this sheet lets lib.nvim's opener start the real program and waits for its window: new in the run, of one
-- of the programs below, with the URL's host in the title; then it is closed as its close button does (never a kill).
-- Which program is the default depends on the machine, so the sheet allows several; on CI and off Windows it is a
-- reported skip (testing.nvim, `window` step).
-- URL and image are a sheet each: every `window` and `close` step starts PowerShell (about ten starts for both), and
-- on a slow machine that alone reaches the 30 s limit of a case.
-- A browser that already runs takes the URL as a tab of the user's own window, which the sheet must not close: then it
-- is a reported skip (run it with every browser closed).

local BROWSERS = { "chrome", "msedge", "firefox", "brave", "opera" }

return {
  id = "gopath.external-real",
  feature = "gopath.external",
  title = "gopath.nvim: gF on a URL opens the browser of the machine",
  task = "gopath.nvim/abnahme-runde-gopath-nvim-im-echten-editor",
  requires = {
    {
      -- Off Windows the `window` steps skip anyway.
      lua = [[vim.fn.has("win32") == 0 or vim.trim(vim.fn.system({ "powershell", "-NoProfile", "-NonInteractive", "-Command",
        "@(Get-Process chrome,msedge,firefox,brave,opera -ErrorAction SilentlyContinue | Where-Object MainWindowTitle).Count" })) == "0"]],
      reason = "a browser is running: the URL would open as a tab of the user's window",
    },
  },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
      _G.setup()]],
    },
    {
      lua = [[_G.on("read https://gopath-sheet.example.test/a?b=1&c=2#top please", 8)]],
    },
    { keys = "gF", note = "gF on a URL with a query and a fragment" },
    {
      window = "gopath-sheet.example.test",
      process = BROWSERS,
      timeout = 30000,
      note = "the browser comes up with the page of that host",
    },
    { close = "gopath-sheet.example.test", timeout = 10000, note = "and closes again" },
  },
  manual = {
    "The browser has the whole URL in its address bar (that it is handed the whole URL: gopath-external)",
  },
}
