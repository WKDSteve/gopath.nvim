-- scripts/ci/specs/blank_folder_spec.lua
-- gF on a folder with a blank in its name, and on a file in one, where the text marks the name: quotes, brackets, a link
-- or a backslash in front of the blank. It used to offer to create a file called like the last word of the name.

---@param H table
return function(H)
  ---@param path string
  ---@return string
  local function spelled(path)
    return vim.fs.normalize(path, { expand_env = false })
  end

  ---@return string root
  local function tree()
    local root = spelled(H.tmpdir())
    for _, dir in ipairs({ "notes/My Folder/in ner", "notes/Plain" }) do
      H.mkdir(root .. "/" .. dir)
    end
    for _, file in ipairs({
      "notes/My Folder/a.md",
      "notes/My Folder/LICENSE",
      "notes/My Folder/in ner/b c.md",
    }) do
      H.write(root .. "/" .. file, { "one", "two", "three" })
    end
    return root
  end

  ---Press gF on `anchor` in `line`, in a buffer of `root`/notes.
  ---@param root string
  ---@param line string
  ---@param anchor string
  ---@param kind string|nil
  ---@return string|nil opened  below `root`
  ---@return string|nil offered  the path the offer is about (to create it, or the folder), below `root`
  ---@return integer row
  ---@return string|nil revealed  below `root`
  local function gf(root, line, anchor, kind)
    local start = H.line_at(line, anchor, { filetype = "text", name = root .. "/notes/start.txt" })
    local offered, revealed
    H.config_sandbox(function(c)
      c.setup({ alternate = { enable = false }, tailsearch = { roots = { root } } })
      H.with_modules({
        ["gopath.truncated.cache"] = H.fake_index(function()
          return {}
        end),
        ["gopath.create"] = {
          offer = function(res)
            offered = res.path
          end,
        },
        ["gopath.external"] = {
          should_open_externally = function()
            return false
          end,
          reveal = function(path)
            revealed = path
          end,
        },
      }, function()
        H.capture_notify(function()
          require("gopath.commands").goto_at_cursor(kind or "edit")
          H.truthy(
            H.wait(function()
              return offered ~= nil or revealed ~= nil or vim.api.nvim_get_current_buf() ~= start
            end),
            "answered: " .. line
          )
        end)
      end, { unload = { "gopath.commands", "gopath.open" } })
    end)
    local now, row = vim.api.nvim_get_current_buf(), vim.api.nvim_win_get_cursor(0)[1]
    local opened = now ~= start and spelled(vim.api.nvim_buf_get_name(now)):sub(#root + 2) or nil
    if now ~= start then vim.api.nvim_buf_delete(now, { force = true }) end
    vim.api.nvim_buf_delete(start, { force = true })
    local function below(path)
      return path and spelled(path):sub(#root + 2)
    end
    return opened, below(offered), row, below(revealed)
  end

  H.check("gF: a marked folder name with a blank is the folder", function()
    local root = tree()
    for _, case in ipairs({
      { '"My Folder"', "Folder" },
      { "'My Folder'", "My" },
      { "`My Folder`", "Folder" },
      { "<My Folder>", "Folder" },
      { "[x](My Folder)", "Folder" },
      { '"./My Folder/"', "My" },
      { '"' .. root .. '/notes/My Folder"', "Folder" },
      { "My\\ Folder", "My" },
      { "My\\ Folder", "Folder" },
      { "see My\\ Folder/.", "Folder" },
      { "(My\\ Folder)", "Folder" },
    }) do
      local opened, offered = gf(root, case[1], case[2])
      H.is_nil(opened, case[1])
      H.eq(offered, "notes/My Folder", case[1] .. " @ " .. case[2])
    end
    local _, offered = gf(root, '"My Folder/in ner"', "ner")
    H.eq(offered, "notes/My Folder/in ner", "a folder in it")
  end)

  H.check("gF: the file manager gets a folder written with a backslash", function()
    local root = tree()
    local _, _, _, revealed = gf(root, "My\\ Folder", "My", "explorer")
    H.eq(revealed, "notes/My Folder")
  end)

  H.check("gF: a file whose name is written with a backslash or has no extension", function()
    local root = tree()
    for _, case in ipairs({
      { "My\\ Folder/a.md", "a.md", "notes/My Folder/a.md", 1 },
      { "My\\ Folder/a.md:2", "My", "notes/My Folder/a.md", 2 },
      { "My\\ Folder/in\\ ner/b\\ c.md:3", "ner", "notes/My Folder/in ner/b c.md", 3 },
      { "My\\ Folder/LICENSE", "LICENSE", "notes/My Folder/LICENSE", 1 },
      { '"My Folder/LICENSE"', "LICENSE", "notes/My Folder/LICENSE", 1 },
      { '"My Folder/LICENSE:2"', "My", "notes/My Folder/LICENSE", 2 },
    }) do
      local opened, offered, row = gf(root, case[1], case[2])
      H.is_nil(offered, case[1])
      H.eq(opened, case[3], case[1])
      H.eq(row, case[4], case[1] .. ": the line")
    end
  end)

  H.check(
    "gF: a blank that nothing marks, and a backslash that separates, are read as before",
    function()
      local root = tree()
      for _, case in ipairs({
        { "My Folder", "Folder" },
        { '"see My Folder"', "Folder" },
        { "No\\ Such", "Such" },
      }) do
        local opened, offered = gf(root, case[1], case[2])
        H.is_nil(opened, case[1])
        H.truthy(offered ~= "notes/My Folder", case[1])
      end
      -- `\ ` can be a separator: a folder ` x` in `My` keeps what the backslash says
      if vim.fn.has("win32") == 1 then
        print("n/a  Windows allows no comparison of a name that begins with a blank here")
        return
      end
      H.mkdir(root .. "/notes/My/ Folder")
      local _, offered = gf(root, "My\\ Folder", "Folder")
      H.truthy(offered ~= "notes/My Folder", "the folder that the separator names")
    end
  )
end
