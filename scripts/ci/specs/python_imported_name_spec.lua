-- scripts/ci/specs/python_imported_name_spec.lua
-- `from . import x`, `from pkg import x`: the cursor on `x` asks for the module x when the package has one, not for its
-- __init__.py.

---@param H table
return function(H)
  local ME = "app/inner/me.py"

  ---Every row: the text, what the cursor is on (its first letter, in the last line that has it), the file below the
  ---root that must answer, or false for no answer of the Python resolver.
  ---@param cases { [1]: string, [2]: string, [3]: string|false }[]
  local function check(cases)
    local root = H.tmpdir()
    H.write(root .. "/pyproject.toml", { "" })
    for _, file in ipairs({
      "app/__init__.py",
      "app/up.py",
      "app/inner/__init__.py",
      "app/inner/mod.py",
      "app/inner/größe.py",
      "app/inner/pack/__init__.py",
      "app/inner/pack/sub.py",
      "app/inner/plain.py",
      "app/inner/plain/sub.py",
      "app/inner/bare/sub.py",
      ME,
    }) do
      H.write(root .. "/" .. file, { "" })
    end
    for _, case in ipairs(cases) do
      local lines = vim.split(case[1], "\n", { plain = true })
      local buf = H.buf(lines, { filetype = "python", name = root .. "/" .. ME })
      local row = #lines
      while row > 1 and not lines[row]:find(case[2], 1, true) do
        row = row - 1
      end
      H.cursor_on(row, case[2])
      local res
      if case[3] then
        res = require("gopath.resolve").resolve_at_cursor({ order = { "builtin" } })
      else
        res = require("gopath.resolvers.python.import_path").resolve()
      end
      local path = res and res.path and res.path:gsub("\\", "/") or false
      vim.api.nvim_buf_delete(buf, { force = true })
      H.eq(path, case[3] and root .. "/" .. case[3], ("%s @ %s"):format(case[1], case[2]))
    end
  end

  H.check("python: the cursor on a relatively imported module opens that module", function()
    check({
      { "from . import mod", "mod", "app/inner/mod.py" },
      { "from . import pack", "pack", "app/inner/pack/__init__.py" },
      { "from .. import up", "up", "app/up.py" },
      { "from .pack import sub", "sub", "app/inner/pack/sub.py" },
      { "from ..inner.pack import sub", "sub", "app/inner/pack/sub.py" },
      { "from .bare import sub", "sub", "app/inner/bare/sub.py" },
      { "from . import größe", "größe", "app/inner/größe.py" },
    })
  end)

  H.check("python: several names, an alias and brackets", function()
    check({
      { "from . import name, mod, pack", "mod", "app/inner/mod.py" },
      { "from . import name, mod, pack", "name", "app/inner/__init__.py" },
      { "from . import mod as m, pack as p", "as p", "app/inner/pack/__init__.py" },
      { "from . import mod as alias", "alias", "app/inner/mod.py" },
      { "from . import (mod, pack)", "pack", "app/inner/pack/__init__.py" },
      { "from . import(mod)", "mod", "app/inner/mod.py" },
    })
  end)

  H.check("python: elsewhere on the line, and for a plain name, the package answers", function()
    check({
      { "from . import mod", "from", "app/inner/__init__.py" },
      { "from . import mod", ".", "app/inner/__init__.py" },
      { "from . import mod", "import", "app/inner/__init__.py" },
      { "from . import name", "name", "app/inner/__init__.py" },
      { "from . import name  # mod", "mod", "app/inner/__init__.py" },
      { "from .pack import sub", "pack", "app/inner/pack/__init__.py" },
      { "from .pack import name", "name", "app/inner/pack/__init__.py" },
      { "from .plain import sub", "sub", "app/inner/plain.py" },
    })
  end)

  H.check("python: an absolute import answers as a relative one", function()
    check({
      { "from app import up", "up", "app/up.py" },
      { "from app import inner", "inner", "app/inner/__init__.py" },
      { "from app.inner import name, mod as m", "as m", "app/inner/mod.py" },
      { "from app.inner import (mod, pack)", "pack", "app/inner/pack/__init__.py" },
      { "from app.inner.bare import sub", "sub", "app/inner/bare/sub.py" },
      { "from pack import sub", "sub", "app/inner/pack/sub.py" }, -- beside the file
      { "from app import name", "name", "app/__init__.py" },
      { "from app import up", "app", "app/__init__.py" },
      { "from app.inner.plain import sub", "sub", "app/inner/plain.py" },
    })
  end)

  H.check("python: the later lines of a list in brackets", function()
    local list = table.concat({
      "from . import (  # (what we need",
      "    name,",
      "    # a comment, with (brackets) = signs",
      "",
      "    mod as m,  # the module",
      "    pack, größe,",
      ")",
    }, "\n")
    check({
      { list, "mod", "app/inner/mod.py" },
      { list, "as m", "app/inner/mod.py" },
      { list, "pack", "app/inner/pack/__init__.py" },
      { list, "größe", "app/inner/größe.py" },
      { list, "name", "app/inner/__init__.py" },
      { "from .. import (up,\n  name)", "name", "app/__init__.py" },
      { "from app import (\n  name,\n  up)", "up", "app/up.py" },
      { "from app.inner.pack import (\n  sub\n)", "sub", "app/inner/pack/sub.py" },
      { "from app.inner.plain import (\n  sub\n)", "sub", "app/inner/plain.py" },
    })
  end)

  H.check("python: what only looks like such a list is none", function()
    check({
      { "from . import (\n  name,  # mod\n)", "mod", false },
      { "from . import (name)\nmod", "mod", false },
      { "from . import (\n  name,\n)\nmod", "mod", false },
      { "from . import (\n  name) + mod", "mod", false },
      { "from . import name\nmod", "mod", false },
      { "from . import (\nx = 1\nmod", "mod", false },
      { "from . import (\n" .. ("  name,\n"):rep(150) .. "  mod", "mod", "app/inner/mod.py" },
      { "from . import (\n" .. ("  name,\n"):rep(300) .. "  mod", "mod", false },
    })
  end)
end
