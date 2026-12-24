-- scripts/ci/specs/lsp_columns_spec.lua
-- A server counts columns in its own encoding (mostly UTF-16), Neovim in bytes: with an umlaut before the symbol the
-- request asked about another place, and the jump landed left of the definition.

---@param H table
return function(H)
  local lsp = require("gopath.providers.lsp")
  local uris = require("lib.nvim.uri")

  H.check("columns are translated both ways, for a loaded and for an unloaded target", function()
    local other = H.write(H.tmpdir() .. "/other.txt", { "", "äöü bar" })
    vim.cmd.edit(vim.fn.fnameescape(H.write(H.tmpdir() .. "/here.txt", { "äöü foo" })))
    local buf = vim.api.nvim_get_current_buf()
    local target, asked = uris.from_buf(buf), nil
    local client_id = vim.lsp.start({
      name = "gopath-utf16",
      cmd = function()
        return {
          request = function(_, params, cb)
            if params.capabilities then
              cb(nil, { capabilities = { definitionProvider = true, positionEncoding = "utf-16" } })
            elseif params.position then
              asked = params.position
              local line = target == uris.from_fname(other) and 1 or 0
              cb(nil, { uri = target, range = { start = { line = line, character = 4 } } })
            else
              cb(nil, nil)
            end
            return true, 1
          end,
          notify = function()
            return true
          end,
          is_closing = function()
            return false
          end,
          terminate = function() end,
        }
      end,
    }, { bufnr = buf })
    H.wait(function()
      return vim.lsp.get_client_by_id(client_id).initialized
    end)
    vim.api.nvim_win_set_cursor(0, { 1, #"äöü " })
    local here = lsp.definition_at_cursor(500)
    H.same(asked, { line = 0, character = 4 }, "the request")
    H.same(here and here[1].range, { line = 1, col = #"äöü " + 1 }, "loaded")
    target = uris.from_fname(other)
    local there = lsp.definition_at_cursor(500)
    H.same(there and there[1].range, { line = 2, col = #"äöü " + 1 }, "not loaded")
    vim.lsp.buf_detach_client(buf, client_id)
    vim.cmd("silent! bwipeout!")
  end)
end
