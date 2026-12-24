-- scripts/ci/specs/selection_umlaut_spec.lua
-- A selection that ends on a letter outside ASCII holds the whole letter: half of it was looked up, and the other half
-- stayed on the line behind the shortened path.

---@param H table
return function(H)
  H.check("the last letter of a selection is whole", function()
    H.buf({ "in docs/menü now" })
    vim.api.nvim_buf_set_mark(0, "<", 1, #"in ", {})
    vim.api.nvim_buf_set_mark(0, ">", 1, #"in docs/men", {})
    local span = require("gopath.util.selection").span()
    H.eq(span and span.line:sub(span.start_col, span.end_col), "docs/menü", "span")

    local asked
    H.with_modules({
      ["gopath.resolve_selection"] = {
        resolve_text = function(text)
          asked = text
          return { kind = "file", path = "/x", exists = true }
        end,
      },
      ["gopath.open"] = { open = function() end },
    }, function()
      require("gopath.commands").probe_selection({ selection = true })
    end, { unload = { "gopath.commands" } })
    H.fresh("gopath.commands")
    H.eq(asked, "docs/menü", "probe")
  end)
end
