-- scripts/ci/specs/bracket_names_spec.lua
-- A folder or file named in square brackets (`app/[id]/page.tsx`, `[...slug].ts`): the token stopped at the bracket,
-- so the rest was read as a path of its own and another `page.tsx` was opened, or a file `id` offered.

---@param H table
return function(H)
  ---@return string root
  local function tree()
    local root = vim.fs.normalize(H.tmpdir(), { expand_env = false })
    for _, file in ipairs({ "page.tsx", "app/[id]/page.tsx", "app/[slug].ts" }) do
      H.write(root .. "/" .. file, { "one", "two", "three" })
    end
    return root
  end

  ---@return GopathResult|nil res
  ---@return string root
  local function resolve(line, anchor, env)
    local root = tree()
    vim.cmd.cd({ args = { root }, magic = { file = false, bar = false } })
    if env then vim.env[env] = root end
    local buf = H.line_at(line, anchor, { filetype = "text", name = root .. "/start.txt" })
    local res
    H.config_sandbox(function(c)
      c.setup({ tailsearch = { enable = false }, truncated = { enable = false } })
      res = require("gopath.resolve").resolve_at_cursor()
    end)
    vim.api.nvim_buf_delete(buf, { force = true })
    if env then vim.env[env] = nil end
    return res, root
  end

  H.check("a path with a bracketed segment is that file, wherever the cursor is", function()
    for _, case in ipairs({
      { "app/[id]/page.tsx", "page", "app/[id]/page.tsx" },
      { "app/[id]/page.tsx", "id", "app/[id]/page.tsx" },
      { "see app/[id]/page.tsx:3", "page", "app/[id]/page.tsx" },
      { "[x](app/[id]/page.tsx)", "page", "app/[id]/page.tsx" },
      { "[app/[slug].ts]", "slug", "app/[slug].ts" },
    }) do
      local res, root = resolve(case[1], case[2])
      H.eq(res and res.path, root .. "/" .. case[3], case[1] .. " @ " .. case[2])
      H.truthy(res.exists, case[1])
    end
  end)

  H.check("behind a variable, too", function()
    for _, anchor in ipairs({ "GOPATH_SPEC_R", "page" }) do
      local res, root = resolve("$GOPATH_SPEC_R/app/[id]/page.tsx", anchor, "GOPATH_SPEC_R")
      H.eq(res and res.path, root .. "/app/[id]/page.tsx", anchor)
    end
  end)

  H.check("a bracketed path that is not there is that path, not a part of it", function()
    for _, case in ipairs({
      { "new/[id]/page.tsx", "page", "new/[id]/page.tsx" },
      { "new/[id].ts", "id", "new/[id].ts" },
    }) do
      local res, root = resolve(case[1], case[2])
      H.eq(res and res.path, root .. "/" .. case[3], case[1])
      H.falsy(res.exists, case[1])
      for _, w in ipairs(res.written or {}) do
        H.eq(w.path, case[3], case[1] .. ": nothing else is searched for")
      end
    end
  end)

  H.check("the folder for the file manager and the tree", function()
    local root = tree()
    vim.cmd.cd({ args = { root }, magic = { file = false, bar = false } })
    local buf = H.line_at("app/[id]", "id", { filetype = "text", name = root .. "/start.txt" })
    local folder = require("gopath.resolvers.common.filetoken").folder()
    H.eq(folder and folder.path, root .. "/app/[id]")
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  H.check("brackets of an index or a label are no part of a path", function()
    local token = require("gopath.providers.token")
    for _, case in ipairs({
      { "x = arr[i]/n", "n" },
      { "[TODO] see", "TODO" },
      { "[label](a.md)", "label" },
      { "t[1].x", "x" },
    }) do
      local buf = H.line_at(case[1], case[2])
      H.is_nil(token.bracketed_at_cursor(), case[1])
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end)
end
