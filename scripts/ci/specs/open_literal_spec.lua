-- scripts/ci/specs/open_literal_spec.lua -- files and folders are taken by their real names, whatever characters a name holds.

local windows = vim.fn.has("win32") == 1
---@type string[]
local names = {
  "plain.md",
  "with space.md",
  "ümläut.md",
  "$LITERAL_NAME.md",
  "`mkdir marker`.md",
  "+x.md",
  "50%.md",
  "#1.md",
  "[1].md",
}
if not windows then
  table.insert(names, "line\nbreak.md") -- no file can have this name on Windows
end

local work, cwd

---@param rel string
---@return string
local function put(rel)
  local path = work .. "/" .. rel
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write("one\ntwo\nthree\n")
  f:close()
  return path
end

---The name of the buffer in the current window.
---@return string
local function shown()
  return vim.fs.normalize(vim.api.nvim_buf_get_name(0), { expand_env = false })
end

---Whether a name was read as syntax: that makes this folder.
---@return boolean
local function marked()
  return vim.uv.fs_stat(work .. "/marker") ~= nil
end

local function begin()
  cwd = vim.fn.getcwd()
  work = vim.fn.tempname()
  vim.fn.mkdir(work, "p")
  work = vim.fs.normalize(assert(vim.uv.fs_realpath(work)), { expand_env = false })
  vim.api.nvim_set_current_dir(work)
  vim.env.LITERAL_NAME = "expanded"
end

local function finish()
  vim.env.LITERAL_NAME = nil
  vim.api.nvim_set_current_dir(cwd)
  vim.fn.delete(work, "rf")
end

return function(H)
  begin()
  local ok, err = pcall(function()
    for _, name in ipairs(names) do
      H.check("open: " .. name, function()
        local path = put(name)
        for _, mode in ipairs({ "edit", "window", "vsplit", "tab" }) do
          vim.cmd("enew")
          require("gopath.open").open({ kind = "file", path = path, exists = true }, mode)
          H.eq(shown(), path, mode)
          vim.cmd("silent! tabonly | silent! only")
        end
        H.eq(marked(), false, "nothing ran")
      end)
      H.check("the folder for filetree: " .. name, function()
        local dir, rooted = work .. "/dirs/" .. name, nil
        vim.fn.mkdir(dir, "p")
        H.with_modules({
          ["filetree"] = {
            is_initialized = function()
              return true
            end,
            adapter = function()
              return {
                set_root = function(root)
                  rooted = root
                  return true
                end,
              }
            end,
          },
        }, function()
          local create = H.fresh("gopath.create")
          H.with_ui_select("Open in filetree", function()
            create.offer({ kind = "file", path = dir, exists = false }, function() end)
          end)
        end)
        H.eq(rooted, dir, "the tree")
        H.eq(
          vim.fs.normalize(vim.fn.getcwd(), { expand_env = false }),
          dir,
          "the working directory"
        )
        vim.api.nvim_set_current_dir(work)
        H.eq(marked(), false, "nothing ran")
      end)
    end
  end)
  finish()
  assert(ok, err)
end
