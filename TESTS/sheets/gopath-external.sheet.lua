-- gF on a PDF, an image and a URL hands them to the system's default application through lib.nvim's opener, never
-- into a buffer. The openers are recording stand-ins (`fakes`): xdg-open on Linux, open on macOS, explorer.exe and
-- rundll32.exe under WSL, a recording opener on Windows (`_G.record_opener`). What they are started with is checked
-- whole: one argument, the full path of exactly this file (names with a blank, $, #, % and ' too) or the full URL with
-- its query and fragment. Which application comes up, and what it shows, is the `manual` part.
return {
  id = "gopath.external",
  feature = "gopath.external",
  title = "gopath.nvim: gF on a PDF, an image or a URL hands it to the system opener, not to a buffer",
  fakes = { "xdg-open", "open", "explorer.exe", "rundll32.exe" },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
      _G.record_opener()
      _G.setup()
      _G.write("docs/manual.pdf")
      _G.write("docs/pic.png")
      -- set on purpose: a $ in a name is no variable
      vim.env.SHEET = "expanded"
      _G.NAMES = { "docs/two words.pdf", "docs/a$SHEET.pdf", "docs/a#1.pdf", "docs/100%20.pdf", "docs/it's.pdf" }
      for _, name in ipairs(_G.NAMES) do
        _G.write(name)
      end
      -- a neighbour each of these names would turn into when it is expanded, cut or decoded
      for _, name in ipairs({ "docs/two", "docs/aexpanded.pdf", "docs/a", "docs/100 .pdf", "docs/its.pdf" }) do
        _G.write(name)
      end
      -- one start since the last look, naming exactly the file `rel`, and gF opened no buffer for it
      _G.opened = function(rel)
        local new = _G.handed()
        return #new == 1 and _G.names(new[1], rel) and vim.bo.buftype == "nofile"
      end
      -- the same for a URL: the whole of it is the last argument (rundll32 has one before it under WSL)
      _G.browsed = function(url)
        local new = _G.handed()
        return #new == 1 and new[1][#new[1] ] == url and vim.bo.buftype == "nofile"
      end]],
      note = "PDFs and an image in the project",
    },

    { lua = [[_G.on("see docs/manual.pdf for the details", 5)]] },
    { keys = "gF", note = "gF on the PDF: the system opener gets the full path of this file" },
    { wait = [[_G.opened("docs/manual.pdf")]], timeout = 8000 },
    { wait = [[_G.noted("Opening externally: manual.pdf")]], note = "and it says so" },

    { lua = [[_G.on("docs/pic.png")]] },
    { keys = "gF", note = "gF on the image (no images.nvim): the system opener" },
    { wait = [[_G.opened("docs/pic.png")]], timeout = 8000 },

    { lua = [[_G.on('see "docs/two words.pdf" here', 8)]] },
    { keys = "gF", note = "a name with a blank, in quotes" },
    { wait = [[_G.opened("docs/two words.pdf")]], timeout = 8000 },
    { lua = [[_G.on("docs/a$SHEET.pdf")]] },
    { keys = "gF", note = "a name with a $ that reads like a set variable" },
    { wait = [[_G.opened("docs/a$SHEET.pdf")]], timeout = 8000 },
    { lua = [[_G.on("docs/a#1.pdf")]] },
    { keys = "gF", note = "a name with a #" },
    { wait = [[_G.opened("docs/a#1.pdf")]], timeout = 8000 },
    { lua = [[_G.on("docs/100%20.pdf")]] },
    { keys = "gF", note = "a name with a % that reads like an encoded blank" },
    { wait = [[_G.opened("docs/100%20.pdf")]], timeout = 8000 },
    { lua = [[_G.on("docs/it's.pdf")]] },
    { keys = "gF", note = "a name with a '" },
    { wait = [[_G.opened("docs/it's.pdf")]], timeout = 8000 },

    { lua = [[_G.on("read https://example.test/a?b=1&c=2#top please", 8)]] },
    {
      keys = "gF",
      note = "gF on a URL with a query and a fragment: the whole URL goes to the browser",
    },
    { wait = [[_G.browsed("https://example.test/a?b=1&c=2#top")]], timeout = 8000 },
    { lua = [[_G.on("read https://example.test/x%20y?q=it's&v=$SHEET#a%23b please", 8)]] },
    { keys = "gF", note = "a URL with %20, ' and $: nothing in it is expanded or decoded" },
    {
      wait = [[_G.browsed("https://example.test/x%20y?q=it's&v=$SHEET#a%23b")]],
      timeout = 8000,
    },
  },
  manual = {
    "The PDF reader and the browser of the system come up and show that file or page",
  },
}
