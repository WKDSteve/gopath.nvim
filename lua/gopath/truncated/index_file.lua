---@module 'gopath.truncated.index_file'
---@description Writes the path index to disk, and reads it, without holding up the editor.
---
---The index is one JSON object whose `paths` can hold hundreds of thousands of entries. Encoded and written in one
---go it kept the main loop busy for 80 ms at 22,000 paths and for more than a second at 300,000. Here the object is
---written piece by piece: `SLICE` paths are encoded, libuv writes them on its thread pool, and the editor has the
---loop until they are on disk.
---
---The pieces go to a temp file of their own name next to the target, which is renamed over it at the end: a reader
---sees the old index or the new one, and two editors never write into the same file.
---
---Reading is the same the other way round: `CHUNK` bytes at a time, cut between two paths and decoded by themselves.
---The file may be one of an older version, with its fields in another order.

local async = require("lib.nvim.async")
local json = require("lib.nvim.fs.json")
local uv = vim.uv or vim.loop

local M = {}

---Paths encoded at a time: about 0.3 ms of work.
local SLICE = 1000

---Bytes read, and decoded, at a time: about 1,000 paths, 2-3 ms of work.
local CHUNK = 65536

local fs_open = async.wrap(uv.fs_open, 4)
local fs_fstat = async.wrap(uv.fs_fstat, 2)
local fs_read = async.wrap(uv.fs_read, 4)
local fs_write = async.wrap(uv.fs_write, 4)
local fs_fsync = async.wrap(uv.fs_fsync, 2)
local fs_close = async.wrap(uv.fs_close, 2)
local fs_rename = async.wrap(uv.fs_rename, 3)
local fs_unlink = async.wrap(uv.fs_unlink, 2)

---How often an open is tried, and the pause between two tries (ms): Windows refuses to open a file in the moment it is
---replaced.
local BUSY_TRIES, BUSY_PAUSE = 25, 20
---How long a rename is tried, and the longest pause between two tries (ms); the pauses grow from BUSY_PAUSE. Windows
---refuses to replace a file that somebody has open: another editor reading the index, a virus scanner, a backup. Nobody
---waits for a save, so it has more time than an open.
local RENAME_FOR, RENAME_PAUSE_MAX = 5000, 250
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
    local since, wait = uv.hrtime(), BUSY_PAUSE
    while rename_err and not cancelled and BUSY[tostring(rename_err):match("^%u+")] do
      if (uv.hrtime() - since) / 1e6 >= RENAME_FOR then break end
      async.await(function(resume)
        vim.defer_fn(resume, wait)
      end)
      wait = math.min(wait * 2, RENAME_PAUSE_MAX)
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

---A path as `cache.search` compares it: forward slashes, lower case.
---@param path string
---@return string
function M.normalized(path)
  return (path:gsub("\\", "/"):lower())
end

---Append the paths in the JSON array `text`, and what `search` compares with, to the two lists.
---@param text string
---@param paths string[]
---@param norm string[]
---@return boolean ok false when `text` is not a JSON array; nothing is appended then
local function append_paths(text, paths, norm)
  local ok, list = pcall(vim.json.decode, text)
  if not ok or type(list) ~= "table" then return false end
  -- Lower-casing the text once is much cheaper than every path; with a backslash in it, it is not the same.
  local lowered = not text:find("\\", 1, true) and vim.json.decode(text:lower()) or nil
  for i = 1, #list do
    local path = list[i]
    if type(path) == "string" then
      local n = #paths + 1
      paths[n], norm[n] = path, lowered and lowered[i] or M.normalized(path)
    end
  end
  return true
end

---Where the last path that is whole ends in `text`, a piece from inside the list: the offset of its closing quote.
---`","` with neither `,` nor `]` behind it is always the border of two strings. Inside a string a quote has a
---backslash in front of it, so there the three signs can only be the end of one string and the start of the next, or
---the whole string `,` -- and behind that comes a `,` or a `]`.
---@param text string
---@return integer|nil
local function last_border(text)
  local window = 4096
  while true do
    local from = math.max(1, #text - window + 1)
    local border
    local at = text:find('","[^,%]]', from)
    while at do
      border = at
      at = text:find('","[^,%]]', at + 1)
    end
    if border or from == 1 then return border end
    window = window * 4
  end
end

---@class Gopath.IndexFile.Read
---@field data table Every field of the file but `paths`, unchecked
---@field paths string[]
---@field norm string[] `paths` as `cache.search` compares them
---@field size integer
---@field mtime integer Seconds

---Read the index in `path`. The file that is there at the start is read to its end, whatever replaces it meanwhile.
---`cb` is called on the main loop: with the index; with an error when the file is no index, or stays locked; with
---neither when there is no file.
---@param path string
---@param cb fun(index: Gopath.IndexFile.Read|nil, err: string|nil)
---@return nil
function M.read(path, cb)
  -- A turn of the event loop between two pieces of work. Not `vim.schedule`: Neovim empties that queue before it
  -- looks at the keyboard. Not a timer: its millisecond per piece adds up.
  local resume_turn
  local turn = assert(uv.new_async(function()
    resume_turn()
  end))
  local function pause()
    async.await(function(resume)
      resume_turn = resume
      turn:send()
    end)
  end

  ---@return integer|nil fd
  ---@return string|nil err nil when there is no file
  local function open()
    for try = 1, BUSY_TRIES do
      local err, fd = fs_open(path, "r", 0)
      if fd then return fd end
      local code = tostring(err):match("^%u+") or ""
      if code == "ENOENT" then return nil end
      if not BUSY[code] or try == BUSY_TRIES then return nil, "open failed: " .. tostring(err) end
      async.await(function(resume)
        vim.defer_fn(resume, BUSY_PAUSE)
      end)
    end
  end

  ---The whole file, in pieces, and closed again soon: on Windows nobody can replace it while it is open.
  ---@param fd integer
  ---@return string[]|nil pieces
  ---@return string|table err_or_stat
  local function slurp(fd)
    local stat_err, st = fs_fstat(fd)
    local pieces, offset, err = {}, 0, stat_err
    while not err do
      local text
      err, text = fs_read(fd, CHUNK, offset)
      if err or #text == 0 then break end
      pieces[#pieces + 1], offset = text, offset + #text
    end
    fs_close(fd)
    if err then return nil, "read failed: " .. tostring(err) end
    return pieces, { size = offset, mtime = st.mtime.sec }
  end

  ---The index in a text of a form this module does not write (blanks, another nesting): decoded in one go.
  ---@param text string
  ---@return table|nil data
  ---@return string[]|string paths_or_err
  ---@return string[]|nil norm
  local function decode_whole(text)
    local data, err = require("lib.nvim.json").decode((text:gsub("^\239\187\191", "")))
    if type(data) ~= "table" then return nil, tostring(err or "not an object") end
    local paths, norm = {}, {}
    for _, p in ipairs(type(data.paths) == "table" and data.paths or {}) do
      if type(p) == "string" then
        paths[#paths + 1], norm[#norm + 1] = p, M.normalized(p)
      end
    end
    data.paths = nil
    return data, paths, norm
  end

  ---@param pieces string[]
  ---@return table|nil data
  ---@return string[]|string paths_or_err
  ---@return string[]|nil norm
  local function decode(pieces)
    local first = pieces[1] or ""
    local _, list_start = first:find('"paths":["', 1, true)
    local ok, data
    if list_start then
      ok, data = pcall(vim.json.decode, first:sub(1, list_start - 1) .. "]}")
    end
    if not ok or type(data) ~= "table" then return decode_whole(table.concat(pieces)) end

    local paths, norm = {}, {}
    local rest = "" -- read, not decoded: from the opening quote of a path
    for i = 1, #pieces do
      rest = rest .. (i == 1 and first:sub(list_start) or pieces[i])
      local border = last_border(rest)
      if border then
        if not append_paths("[" .. rest:sub(1, border) .. "]", paths, norm) then
          -- The list has ended in this piece, and what follows it has a border too (`scan_roots` of an older
          -- version), or the file is broken: all that is left decides.
          rest = rest .. table.concat(pieces, "", i + 1)
          break
        end
        rest = rest:sub(border + 2)
      end
      pause()
    end

    local last, last_paths, last_norm = decode_whole('{"paths":[' .. rest)
    if not last then return nil, last_paths end
    for i = 1, #last_paths do
      paths[#paths + 1], norm[#norm + 1] = last_paths[i], last_norm[i]
    end
    for key, value in pairs(last) do
      data[key] = value
    end
    data.paths = nil
    return data, paths, norm
  end

  async.run(function()
    local fd, open_err = open()
    if not fd then return nil, open_err end
    local pieces, st = slurp(fd)
    if not pieces then return nil, st end
    local data, paths, norm = decode(pieces)
    if not data then return nil, paths end
    return { data = data, paths = paths, norm = norm, size = st.size, mtime = st.mtime }
  end, function(...)
    turn:close()
    cb(...)
  end, {
    on_error = vim.schedule_wrap(function(err)
      turn:close()
      cb(nil, tostring(err))
    end),
  })
end

return M
