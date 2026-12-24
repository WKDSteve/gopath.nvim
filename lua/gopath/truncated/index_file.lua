---@module 'gopath.truncated.index_file'
---@description Writes the path index to disk without holding up the editor.
---
---The index is one JSON object whose `paths` can hold hundreds of thousands of entries. Encoded and written in one
---go it kept the main loop busy for 80 ms at 22,000 paths and for more than a second at 300,000. Here the object is
---written piece by piece: `SLICE` paths are encoded, libuv writes them on its thread pool, and the editor has the
---loop until they are on disk.
---
---The pieces go to a temp file of their own name next to the target, which is renamed over it at the end: a reader
---sees the old index or the new one, and two editors never write into the same file.

local async = require("lib.nvim.async")
local json = require("lib.nvim.fs.json")
local uv = vim.uv or vim.loop

local M = {}

---Paths encoded at a time: about 0.3 ms of work.
local SLICE = 1000

local fs_open = async.wrap(uv.fs_open, 4)
local fs_write = async.wrap(uv.fs_write, 4)
local fs_fsync = async.wrap(uv.fs_fsync, 2)
local fs_close = async.wrap(uv.fs_close, 2)
local fs_rename = async.wrap(uv.fs_rename, 3)
local fs_unlink = async.wrap(uv.fs_unlink, 2)

---How often the rename is tried, and the pause between two tries (ms). Windows refuses to replace a file that somebody
---has open: another editor reading the index, a virus scanner.
local RENAME_TRIES, RENAME_PAUSE = 25, 20
local BUSY = { EPERM = true, EACCES = true, EBUSY = true }

---@class Gopath.IndexFile.Data
---@field paths string[] Read while the write runs: hand over a list that is replaced, never changed
---@field last_built integer|nil
---@field scan_roots string[]
---@field excluded_paths string[]|nil
---@field version integer

---@param fd integer
---@param text string
---@return string|nil err
local function append(fd, text)
  while #text > 0 do
    local err, written = fs_write(fd, text, -1)
    if err then return tostring(err) end
    if not written or written <= 0 then return "nothing written" end
    text = text:sub(written + 1) -- a short write (a disk that is nearly full) goes on where it stopped
  end
end

---The object up to the first path. A field that is nil is left out, as before.
---@param data Gopath.IndexFile.Data
---@return string
local function head(data)
  local fields = {}
  for _, key in ipairs({ "version", "last_built", "scan_roots", "excluded_paths" }) do
    if data[key] ~= nil then
      fields[#fields + 1] = ("%q:%s,"):format(key, vim.json.encode(data[key]))
    end
  end
  return "{" .. table.concat(fields) .. '"paths":['
end

---Write `data` to `path`. `cb` is called on the main loop, with the size of the file on success; it is not called
---after a cancel. Call it from the main loop.
---@param path string
---@param data Gopath.IndexFile.Data
---@param cb fun(ok: boolean, err: string|nil, size: integer|nil)
---@return fun() cancel Give up and remove the temp file at once; the file at `path` stays as it is
function M.write(path, data, cb)
  local made, mkdir_err = pcall(vim.fn.mkdir, vim.fs.dirname(path), "p")
  if not made then
    cb(false, "mkdir failed: " .. tostring(mkdir_err))
    return function() end
  end
  -- A symlink stays one: the rename replaces what it points to.
  local lst = uv.fs_lstat(path)
  if lst and lst.type == "link" then path = uv.fs_realpath(path) or path end

  local tmp = json.tmp_path(path)
  local cancelled = false
  local size = 0

  ---Never raises: the file still has to be closed and removed after an error.
  ---@param fd integer
  ---@return string|nil err
  local function pieces(fd)
    local function put(text)
      size = size + #text
      return append(fd, text)
    end
    local ok, text = pcall(head, data)
    local err = ok and put(text) or (not ok and tostring(text) or nil)
    local paths = data.paths
    for first = 1, #paths, SLICE do
      if err or cancelled then return err end
      local slice = {}
      for i = first, math.min(first + SLICE - 1, #paths) do
        slice[#slice + 1] = paths[i]
      end
      ok, text = pcall(vim.json.encode, slice)
      if not ok then return tostring(text) end
      err = put((first > 1 and "," or "") .. text:sub(2, -2))
    end
    return err or put("]}")
  end

  async.run(function()
    local open_err, fd = fs_open(tmp, "wx", 420) -- 0644, less the umask
    if not fd then return false, "open failed: " .. tostring(open_err) end
    local write_err = pieces(fd)
    if not write_err and not cancelled then fs_fsync(fd) end -- best effort
    local close_err = fs_close(fd)
    if write_err or close_err or cancelled then
      fs_unlink(tmp)
      return false, "write failed: " .. tostring(write_err or close_err)
    end
    local rename_err = fs_rename(tmp, path)
    for _ = 2, RENAME_TRIES do
      if not rename_err or cancelled or not BUSY[tostring(rename_err):match("^%u+")] then break end
      async.await(function(resume)
        vim.defer_fn(resume, RENAME_PAUSE)
      end)
      if not cancelled then rename_err = fs_rename(tmp, path) end
    end
    if rename_err then
      fs_unlink(tmp)
      return false, "rename failed: " .. tostring(rename_err)
    end
    return true, nil, size
  end, function(...)
    if not cancelled then cb(...) end
  end, {
    tag = "gopath.truncated.index_file",
  })

  return function()
    if cancelled then return end
    cancelled = true
    pcall(uv.fs_unlink, tmp)
  end
end

return M
