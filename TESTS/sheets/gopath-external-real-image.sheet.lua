-- gF hands an image to the real default program of the machine (task gopath.nvim/abnahme-runde-gopath-nvim-im-
-- echten-editor, point "gF auf einem Bild ohne images.nvim"; the URL: gopath-external-real). gopath.external checks
-- the hand-over against stand-ins; this sheet lets lib.nvim's opener start the real viewer and waits for its window:
-- new in the run, of one of the programs below, with the file's name in the title; then it is closed as its close
-- button does (never a kill). Which program is the default depends on the machine, so the sheet allows several; on CI
-- and off Windows it is a reported skip (testing.nvim, `window` step).
-- The PDF point is not here: on the machine this was written on, .pdf is bound to a program that is not installed
-- (nothing opens, by hand either).

-- the Photos app of Windows draws its window in ApplicationFrameHost
local VIEWERS =
  { "ApplicationFrameHost", "Photos", "PhotosApp", "IrfanView", "i_view64", "nomacs", "ImageGlass" }

return {
  id = "gopath.external-real-image",
  feature = "gopath.external",
  title = "gopath.nvim: gF on an image opens the image viewer of the machine",
  task = "gopath.nvim/abnahme-runde-gopath-nvim-im-echten-editor",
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
    "The PDF reader of the system shows the file (needs one bound to .pdf; the hand-over: gopath-external)",
  },
}
