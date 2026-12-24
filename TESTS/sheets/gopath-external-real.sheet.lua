-- gF hands a URL and an image to the real default programs of the machine (task gopath.nvim/abnahme-runde-gopath-
-- nvim-im-echten-editor, points "gF auf einer URL" and "gF auf einem Bild ohne images.nvim"). gopath.external checks
-- the hand-over against stand-ins; this sheet lets lib.nvim's opener start the real programs and waits for their
-- windows: new in the run, of one of the programs below, with the URL's host or the file's name in the title; then
-- each is closed as its close button does (never a kill). Which program is the default depends on the machine, so the
-- sheet allows several; on CI and off Windows it is a reported skip (testing.nvim, `window` step).
-- A browser that already runs takes the URL as a tab of the user's own window, which the sheet must not close: then it
-- is a reported skip (run it with every browser closed).
-- The PDF point is not here: on the machine this was written on, .pdf is bound to a program that is not installed
-- (nothing opens, by hand either).

local BROWSERS = { "chrome", "msedge", "firefox", "brave", "opera" }
-- the Photos app of Windows draws its window in ApplicationFrameHost
local VIEWERS =
  { "ApplicationFrameHost", "Photos", "PhotosApp", "IrfanView", "i_view64", "nomacs", "ImageGlass" }

return {
  id = "gopath.external-real",
  feature = "gopath.external",
  title = "gopath.nvim: gF on a URL and on an image opens the browser and the image viewer of the machine",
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
      _G.setup()
      -- a 2x2 PNG
      local png = vim.base64.decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGP4z8DAwMDAxMDAwMDAAAANHQEDasKb6QAAAABJRU5ErkJggg=="
      )
      local path = _G.DIR .. "/docs/gopath-sheet-gF.png"
      vim.fn.mkdir(vim.fs.dirname(path), "p")
      local f = assert(io.open(path, "wb"))
      f:write(png)
      f:close()]],
      note = "a real PNG in the project",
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
    { lua = [[_G.on("docs/gopath-sheet-gF.png")]] },
    { keys = "gF", note = "gF on the image (no images.nvim)" },
    { expect = [[vim.bo.buftype == "nofile"]], note = "Neovim opened no buffer for it" },
    {
      window = "gopath-sheet-gF",
      process = VIEWERS,
      timeout = 30000,
      note = "the image viewer shows exactly this file",
    },
    { close = "gopath-sheet-gF", timeout = 10000, note = "and closes again" },
  },
  manual = {
    "The browser has the whole URL in its address bar (that it is handed the whole URL: gopath-external)",
    "The PDF reader of the system shows the file (needs one bound to .pdf; the hand-over: gopath-external)",
  },
}
