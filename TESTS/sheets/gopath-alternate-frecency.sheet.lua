-- The fuzzy alternate learns from what was picked (plugin roadmap testplan M9 Z.455; task
-- ALL/blaetter-fuer-den-plugin-roadmap-testplan-7-bloecke): `gF` on a name that does not exist offers the files with a
-- similar name, the better match first. Picking the other one of a near tie, by real jumps, records it in the
-- frecency store (`lib.nvim.frecency`, namespace `gopath-alternates`, here in a temp folder); the next time it is
-- offered first. The picker is a recorder of the rows it was handed that takes the row named in `_G.WANT`.
return {
  id = "gopath.alternate-frecency",
  feature = "gopath.fuzzy",
  title = "gopath.nvim: the fuzzy alternate offers first the file that was picked before",
  task = "ALL/blaetter-fuer-den-plugin-roadmap-testplan-7-bloecke",
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
      _G.store_dir = _G.DIR .. "/frecency"
      _G.setup({ alternate = { frecency = { enable = true, dir = _G.store_dir } } })
      _G.write("lua/proj/config.lua")
      _G.write("lua/proj/configs.lua")
      _G.ROWS, _G.WANT = nil, nil
      vim.ui.select = function(items, opts, on_choice)
        local rows = {}
        for _, item in ipairs(items) do
          rows[#rows + 1] = opts.format_item and opts.format_item(item) or tostring(item)
        end
        _G.ROWS = rows
        for i, row in ipairs(rows) do
          if _G.WANT and row:find(_G.WANT, 1, true) then return on_choice(items[i]) end
        end
        on_choice(nil)
      end
      _G.first = function() return _G.ROWS and _G.ROWS[1] or "" end]],
      note = "two files of near names, the frecency store in a temp folder, a recording picker",
    },

    { lua = [[_G.ROWS, _G.WANT = nil, "configs.lua"; _G.on("lua/proj/configx.lua")]] },
    {
      keys = "gF",
      note = "gF on a name that does not exist, as near to config.lua as to configs.lua",
    },
    { wait = [[_G.ROWS ~= nil]], timeout = 8000 },
    {
      expect = [[#_G.ROWS == 2 and _G.first():find("config.lua (91%)", 1, true) ~= nil
        and _G.ROWS[2]:find("configs.lua (91%)", 1, true) ~= nil]],
      note = "M9: no history yet: both are offered with the same score, config.lua first",
    },
    {
      wait = [[_G.at("lua/proj/configs.lua")]],
      timeout = 8000,
      note = "configs.lua, the second, is picked and opens",
    },
    {
      wait = [[#vim.fn.glob(_G.store_dir .. "/**", false, true) > 0]],
      timeout = 5000,
      note = "M9: the choice is in the store of the temp folder",
    },

    { lua = [[_G.ROWS, _G.WANT = nil, "configs.lua"; _G.on("lua/proj/configx.lua")]] },
    { keys = "gF", note = "the same jump again" },
    { wait = [[_G.ROWS ~= nil]], timeout = 8000 },
    {
      expect = [[_G.first():find("configs.lua (", 1, true) ~= nil]],
      note = "M9: now configs.lua, the one picked before, is offered first",
    },
    { wait = [[_G.at("lua/proj/configs.lua")]], timeout = 8000 },
  },
}
