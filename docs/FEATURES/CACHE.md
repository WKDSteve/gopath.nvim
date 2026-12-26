# Filesystem cache

The subsystem that powers fast [suffix-based search](NAVIGATION.md) on
truncated/partial paths — the kind produced by error messages, stack
traces, and logs — without freezing the editor. Full walkthrough in
[`../cache.md`](../cache.md).

## Background filesystem index

Scans configured roots (cwd, Neovim config/data/cache dirs, git repo root
by default) once in the background via a bounded-concurrency libuv
`fs_scandir` walk — at most `max_concurrency` (16) directory reads in
flight, subdirectories queued rather than recursed immediately, so open
handles stay bounded regardless of tree size. Every subsequent lookup then
answers from the in-memory index in well under 10ms instead of walking the
filesystem live.

- **Module:** `truncated/cache.lua`, `truncated/finder.lua`
- **Usercmds:** `:Gopath cache build`, `:GopathCacheBuild` (rebuild),
  `:Gopath cache info`, `:GopathCacheInfo` (statistics),
  `:Gopath cache add-root <dir>`, `:GopathCacheAddRoot <dir>` (extend
  search roots) — all require `opts.truncated.enable = true`
- **Completion:** `<dir>` is declared `type = "DIR"` on the composer route, so
  `<Tab>` offers directories and a non-directory is rejected before the
  handler runs. The alias sets `complete = "dir"` for the same effect.
- **Config:** `opts.truncated.enable` (default `true`),
  `opts.truncated.cache_roots` (default: auto-detected), `opts.truncated.
  max_depth` (default `6`), `opts.truncated.max_paths` (default `300000`;
  breadth-first, a huge root is cut at this many files and a one-time warning
  says so), `opts.truncated.excluded_dirs` (`.git`,
  `.github`, `node_modules`, `target`, `build`, `.cache`, `venv`)

## Tail reconstruction

Given a truncated tail like `lua/config/neotree/open/win.lua`, tries
progressively shorter suffix candidates (longest first, up to
`max_components`) against the indexed paths, using an exact-suffix match
or a sequential (not necessarily contiguous) segment match. A candidate
begins at the start of a name (`a.md` is not the end of `Russia.md`); only a path
cut off at its left (`…ssia.md`) may begin inside one. A leading
partial segment like the `...a` of `...a/AppData` is left behind by the
shorter candidates. The longest candidate that produces any hit wins;
several hits are decided by the shortest absolute path. Only the probe
(`<leader>pp`) asks with a picker instead, when `ask_on_ambiguous = true`.

- **Module:** `resolvers/common/tailsearch.lua`, `truncated/cache.lua`
  (`search`)

## On-disk persistence

The in-memory index (`state.paths`) is mirrored to a versioned JSON file
at `stdpath("cache") .. "/gopath_fs_cache_<hash>.json"` (one file per set of
scan roots), read in pieces by the first jump of a session that needs it, and
rewritten after a rebuild that found another index (otherwise only its
modification time is touched). It is **not** read during `setup()`: that was
about 30 ms of the `VeryLazy` wave in the startup analysis of 2026-09-26
(40–60 ms for `load_from_disk` on a 26.4k-path index, measured 2026-10-22), for
an index the first lookup loads anyway. A file that first lookup rejects is not
read again and starts one background rebuild.
Whether the cache is stale is answered from the file's modification time
until the index is in memory, so a fresh file still means no rescan at
startup. The file is written in pieces to a temp file and renamed at the end,
so neither the editor nor a reader waits for it. After each successful write,
sibling `gopath_fs_cache*.json` files that nobody has rewritten for 14 days are
deleted, so abandoned working directories do not pile up.

- **Module:** `truncated/cache.lua`, `truncated/index_file.lua`

## Refresh lifecycle

| State | Trigger | Action |
|---|---|---|
| Never built | `last_built == nil` | build on setup, deferred ~2s |
| Stale | `os.time() - last_built > max_cache_age` | background rebuild |
| Periodic | every `cache_refresh_interval` seconds | rebuild if stale |
| On save | `auto_rebuild_on_save = true` | debounced rebuild, matching `watch_patterns` |
| Manual | `:Gopath cache build` | immediate rebuild |

A `state.building` guard prevents concurrent builds.

- **Config:** `opts.truncated.use_cache` (default `true`, the periodic refresh),
  `opts.truncated.cache_refresh_interval` (default `600`),
  `opts.truncated.max_cache_age` (default `3600`),
  `opts.truncated.auto_rebuild_on_save` (default `false`),
  `opts.truncated.watch_patterns` (default `*.lua`, `*.vim`)

## Live fallback search

On a cache miss (cold start, file outside scanned roots, or deeper than
`max_depth`), resolution doesn't block: it shows a "search running"
message, runs an async libuv walk with early-exit once enough matches are
found, and opens the buffer once found or reports no match.

- **Module:** `truncated/finder.lua`
- **Config:** `opts.truncated.live_search_fallback` (default `true`); `false`
  turns the walk off, so only the cache answers

## `BufWritePost` cache invalidation

A lightweight autocommand (always on, separate from the heavier
`auto_rebuild_on_save` rebuild) drops the directory-listing caches that
back non-truncated path lookups (`gP` etc.) whenever a buffer is written,
since a save is the usual way a new file appears mid-session.

- **Module:** `bindings/autocmds.lua`, `util/path.lua`
