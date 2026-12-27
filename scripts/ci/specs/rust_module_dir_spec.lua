-- scripts/ci/specs/rust_module_dir_spec.lua
-- `self::`, `super::` and `mod` in a Rust file that is not mod.rs: the modules of `net/http.rs` are in `net/http/`, and
-- its `super` is `net`. They were looked for one folder too high, where another file of that name was opened.

---@param H table
return function(H)
  local function tree()
    local root = vim.fs.normalize(H.tmpdir(), { expand_env = false })
    for _, file in ipairs({
      "src/lib.rs",
      "src/util.rs",
      "src/b.rs",
      "src/a.rs",
      "src/a/b.rs",
      "src/net/mod.rs",
      "src/net/util.rs",
      "src/net/http.rs",
      "src/net/http/util.rs",
      "src/bin/tool.rs",
      "src/bin/util.rs",
      "src/bin/tool/util.rs",
      "src/custom.rs",
    }) do
      H.write(root .. "/" .. file, { "" })
    end
    H.write(root .. "/Cargo.toml", { "[package]" })
    return root
  end

  H.check("a module path starts at the folder of the file's module", function()
    local root = tree()
    for _, case in ipairs({
      { "src/net/http.rs", "use super::util::Thing;", "src/net/util.rs" },
      { "src/net/http.rs", "use self::util;", "src/net/http/util.rs" },
      { "src/net/http.rs", "mod util;", "src/net/http/util.rs" },
      { "src/net/mod.rs", "use super::util;", "src/util.rs" },
      { "src/net/mod.rs", "mod util;", "src/net/util.rs" },
      { "src/a.rs", "use self::b;", "src/a/b.rs" },
      { "src/lib.rs", "mod util;", "src/util.rs" },
      -- a binary of its own: its modules are beside it
      { "src/bin/tool.rs", "mod util;", "src/bin/util.rs" },
      -- a crate root of another name (`[lib] path`): nothing in custom/, so beside it
      { "src/custom.rs", "mod b;", "src/b.rs" },
    }) do
      local buf = H.line_at(case[2], case[2]:match("(%w+)[^%w]*$"), {
        filetype = "rust",
        name = root .. "/" .. case[1],
      })
      local res = require("gopath.resolvers.rust.use_path").resolve()
      local got = res and vim.fs.normalize(res.path, { expand_env = false }):sub(#root + 2)
      vim.api.nvim_buf_delete(buf, { force = true })
      H.eq(got, case[3], case[1] .. ": " .. case[2])
    end
  end)
end
