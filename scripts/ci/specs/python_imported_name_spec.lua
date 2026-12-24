-- scripts/ci/specs/python_imported_name_spec.lua
-- `from . import x`, `from pkg import x`: the cursor on `x` asks for the module x when the package has one, not for its
-- __init__.py.

---@param H table
return function(H)
  local ME = "app/inner/me.py"

  ---Every row: the line, the text the cursor is on (its first letter), the file below the root that must answer.
  ---@param cases { [1]: string, [2]: string, [3]: string }[]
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
      local buf = H.line_at(case[1], case[2], { filetype = "python", name = root .. "/" .. ME })
      local res = require("gopath.resolve").resolve_at_cursor({ order = { "builtin" } }) or {}
      local path = (res.path or ""):gsub("\\", "/")
      vim.api.nvim_buf_delete(buf, { force = true })
      H.eq(path, root .. "/" .. case[3], ("%s @ %s"):format(case[1], case[2]))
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
end
