-- scripts/ci/specs/env_shorten_links_spec.lua
-- Shortening a line must not damage what is no path, what is short already, and names with letters outside ASCII.

---@param H table
return function(H)
  local ES = require("gopath.env_shorten")

  H.check("a link is rewritten once, and only when it is a path", function()
    local root = H.tmpdir()
    H.write(root .. "/lua/x.lua", { "" })
    H.write(root .. "/docs/Übersicht/a.md", { "" })
    H.write(root .. "/docs/$HOME.md", { "" })
    H.write(root .. "/docs/[1].md", { "" })
    H.write(root .. "/note.md", { "" })
    H.config_sandbox(function(c)
      c.setup({ env_variable_resolution = { enable = true, shorten_known_dirs = { PROJ = root } } })
      vim.cmd.edit(vim.fn.fnameescape(root .. "/note.md"))
      ---@param line string
      ---@param want string
      local function shortened(line, want)
        vim.api.nvim_buf_set_lines(0, 0, -1, false, { line })
        for _, run in ipairs({ "first", "second" }) do
          H.capture_notify(function()
            ES.shorten_current_line_known()
          end)
          H.eq(vim.api.nvim_get_current_line(), want, run .. " run")
        end
      end
      shortened("[x](lua/x.lua)", "[x]($PROJ/lua/x.lua)")
      shortened("[x](#section)", "[x](#section)")
      shortened("[x](?a=b)", "[x](?a=b)")
      shortened("[x]($OTHER/lua/x.lua)", "[x]($OTHER/lua/x.lua)")
      shortened("[x](<lua/x.lua>)", "[x](<$PROJ/lua/x.lua>)")
      shortened("in “docs/Übersicht/a.md” now", "in “$PROJ/docs/Übersicht/a.md” now")
      shortened("in docs/$HOME.md now", "in $PROJ/docs/$HOME.md now")
      shortened("in docs/[1].md now", "in $PROJ/docs/[1].md now")
      vim.cmd("silent! bwipeout!")
    end)
  end)
end
