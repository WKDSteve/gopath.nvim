-- scripts/ci/specs/linked_folder_spec.lua
-- A path that leads through a link to a folder names the same file as the buffer, whose folder Neovim has resolved: the
-- unsaved text counts, not the one on disk.

---@param H table
return function(H)
  H.check("the unsaved text of a file is read through a link to its folder", function()
    local root = vim.fs.normalize(assert(vim.uv.fs_realpath(H.tmpdir())), { expand_env = false })
    local real, link = root .. "/real", root .. "/link"
    H.write(real .. "/a.lua", { "on disk" })
    H.write(real .. "/b.lua", { "b on disk" })
    H.write(root .. "/other/a.lua", { "another a" })
    local linked, why = vim.uv.fs_symlink(real, link, { dir = true, junction = true })
    if not linked then
      print("n/a  this system lets the account make no link to a folder: " .. tostring(why))
      return
    end
    local lines = require("gopath.util.file_lines")

    vim.cmd.edit(vim.fn.fnameescape(real .. "/a.lua"))
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "unsaved" })
    local buf = vim.api.nvim_get_current_buf()

    H.same(lines.read(link .. "/a.lua"), { "unsaved" }, "the text of the buffer")
    H.eq(
      lines.stamp(link .. "/a.lua"),
      lines.stamp(real .. "/a.lua"),
      "with the stamp of the buffer"
    )
    H.same(lines.read(link .. "/b.lua"), { "b on disk" }, "a file that is not open is read")
    H.same(
      lines.read(root .. "/other/a.lua"),
      { "another a" },
      "so is one that only has the same name"
    )

    -- a path on another computer is not looked at to compare it
    local seen = {}
    H.with_field(vim.uv, "fs_realpath", function(path)
      seen[#seen + 1] = path
    end, function()
      require("gopath.util.share").looking(function()
        lines.read("//gopath-spec.invalid/share/a.lua")
      end)
    end)
    H.same(seen, {}, "nor is a share")

    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  -- Windows leaves the link in the name of the buffer. So does Neovim elsewhere when the link was not there yet as the
  -- buffer got its name: no name is made up here.
  H.check("the unsaved text of a file that was opened through a link is read", function()
    local root = vim.fs.normalize(assert(vim.uv.fs_realpath(H.tmpdir())), { expand_env = false })
    local real, link = root .. "/real", root .. "/link"
    H.write(real .. "/a.lua", { "on disk" })
    H.write(root .. "/other/a.lua", { "another a" })
    local buf = vim.fn.bufadd(link .. "/a.lua")
    vim.fn.bufload(buf) -- before the link: Neovim 0.13 raises E812 for a name that leads elsewhere now
    local linked, why = vim.uv.fs_symlink(real, link, { dir = true, junction = true })
    if not linked then
      print("n/a  this system lets the account make no link to a folder: " .. tostring(why))
      vim.api.nvim_buf_delete(buf, { force = true })
      return
    end
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved" })
    local lines = require("gopath.util.file_lines")
    for _, path in ipairs({ real .. "/a.lua", link .. "/a.lua" }) do
      H.same(lines.read(path), { "unsaved" }, path)
      H.eq(lines.stamp(path):match("^%a+"), "buf", path)
    end
    H.same(lines.read(root .. "/other/a.lua"), { "another a" }, "a file of the same name")
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end
