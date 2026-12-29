# Tests

Three different things live under this heading, and they are not
interchangeable.

**`TESTS/*.lua` are manual guides.** Each file is a buffer full of realistic
lines with a "HOW TO TEST" header: open it, put the cursor where the comment
says, press the keymap, look at what happens. They exercise the parts of
gopath that only make sense with a human and a window — which key opened which
split, what the create-on-missing dialog looks like, whether the PDF chooser
appears. CI only checks that they are still valid, side-effect-free Lua.

**`scripts/ci/` holds the automated suites.** They are plain Lua run by
[testing.nvim](https://github.com/WKDSteve/testing.nvim) (`bash scripts/test.sh`,
configured by `.testing.lua`) with their own assertion helpers — there is no
plenary/busted dependency, and no spec here touches the network. `commit_spec.lua`
runs real `git`, on throwaway repositories.

**`TESTS/sheets/*.sheet.lua` are test sheets** (testing.nvim's
[docs/SHEETS.md](https://github.com/WKDSteve/testing.nvim/blob/main/docs/SHEETS.md)): every keymap and
command typed into a child editor, the outcome asserted on buffers, windows and files.
`TESTS/sheets_spec.lua` runs them (`bash scripts/test.sh --file sheets`). `gM` runs lib.nvim's real
reveal against stand-ins for the programs it starts (`fakes`: PowerShell, nautilus, `xdg-open`, `open`), so the
call and its whole path are checked, also for names with a blank, `$`, `#`, `%` or `'`; that the file manager
and the real filetree.nvim behind `gT` show the file stays with a person (`manual` of the sheet). The same holds for `gF` on a PDF, an image or a URL (the system opener) and for
`gY` without a clipboard provider (the system clipboard tool). `gopath-copy-none` runs `gY` with an empty `PATH`
(the message is honest) and with one clipboard program (it gets the whole text); it is a skip on Windows and under
WSL, where a clipboard is always in reach. `gopath-commits-web` hands the page of a missing commit to the browser
stand-in. `gopath-commits` runs real git on a throwaway repository and its clone, so `git show`, the file of a commit and the fetch of a missing commit
run for real without any network.

A sheet's `task` names the task it came from, and it keeps naming it once that task is done: no
standing "regression sheets" task is opened for them. `testing sheets report --tasks` then writes into
no task (it lists a finished one as `missing`), and the conformance check K16 accepts a finished task. A
sheet that turns red is caught by the suite and the CI, where it runs like every spec. A new sheet for
an open live check names that check's task while it is open.

## Table of contents

- [Running them](#running-them)
- [The three suites](#the-three-suites)
- [No subprocesses, no network](#no-subprocesses-no-network)
- [Writing a spec](#writing-a-spec)
- [Coverage](#coverage)
- [Bugs pinned by a regression assertion](#bugs-pinned-by-a-regression-assertion)
- [Deliberately not covered](#deliberately-not-covered)

## Running them

`lib.nvim` is a hard dependency. `scripts/test.sh` looks for it (and for
testing.nvim) in `$LIB_NVIM_DIR` / `$TESTING_NVIM_DIR`, `.deps/<name>`, a
sibling checkout `../<name>` and `stdpath("data")/lazy/<name>`, and exits 1
naming all four places when one is missing. CI checks both out to `.deps/`.

```sh
bash scripts/test.sh                       # every suite below
bash scripts/test.sh --file tailsearch     # only files whose name contains "tailsearch"
bash scripts/test.sh --json ir.json        # also write the machine-readable result
```

Exit code 0 only when everything passed. `.testing.lua` runs every file in an
editor of its own, started like the old CI line (`-c "lua dofile(...)"`), and
`TESTS/minimal_init.lua` puts the plugin and `lib.nvim` on the runtimepath and
calls `require("gopath").setup({})` first, as the old unit runner did.

`ui.nvim` is **not** required. Where a module prefers `ui.kit` (the
create-on-missing dialog, the alternate picker, the PDF chooser, the ambiguous
probe) the specs supply a stand-in and assert what it was offered, so the
suites behave the same whether or not ui.nvim happens to be installed.

## The three suites

| Suite | What it is for |
| --- | --- |
| `scripts/ci/headless_tests.lua` | The plugin loads, `setup({})` runs, and no guide under `TESTS/` has bit-rotted into a syntax error or a `require` of a module that no longer exists. |
| `scripts/ci/functional_tests.lua` | End-to-end resolution, written as one flat file: the Lua table/symbol locators (Treesitter-first *and* the no-parser fallback), the URL phases as they behave inside the real pipeline, the alternate frecency ceiling against a real store, and the two curated-array config cases. |
| `scripts/ci/specs/*_spec.lua` | One file per module (dialect `h` of testing.nvim, on `scripts/ci/harness.lua`). Per-module behaviour for everything else. |

A spec file is a module returning `function(H)`, where `H` is
`scripts/ci/harness.lua`: `H.check` / `H.eq` / `H.same` / `H.match` /
`H.raises`, plus fixtures (`H.tmpdir`, `H.write`, `H.buf`, `H.cursor_on`,
`H.line_at`), notification and `vim.ui.select` capture, `H.config_sandbox`, and
`H.with_modules`.

`H.with_modules` is the important one. Modules here bind their dependencies to
upvalues while loading —

```lua
local LOG = require("gopath.util.log")
```

— so patching a field afterwards is too late. `with_modules` replaces entries
in `package.loaded` (or makes a `require` fail, for "this plugin is not
installed"), evicts the module under test so it re-runs its top-level requires,
and restores everything afterwards.

## No subprocesses, no network

gopath itself starts an external process in exactly two places. Each is cut at a
seam, and what is asserted is the **argv that would have been spawned**:

| Where | Spawns | Seam | Spec |
| --- | --- | --- | --- |
| `external/helpers/opener.lua` | `explorer.exe` / `open` / `xdg-open` via `vim.system` | `vim.system`, plus `open` (open.nvim) and `lib.nvim.cross.open_default` in `package.loaded` | `external_spec.lua` |
| `external/helpers/revealer.lua` | the same three via `vim.fn.jobstart` | `vim.fn.jobstart`, plus `lib.nvim.cross.reveal_in_fm` | `external_spec.lua` |

`open/commit.lua` also runs `git`, through `lib.nvim.git`. `commit_spec.lua` lets
it run for real on a temporary repository; `commit_late_spec.lua` replaces
`lib.nvim.git` to answer late.

Two more things are substituted rather than exercised for real:

* **the cache file.** `truncated/cache.lua` writes
  `stdpath("cache")/gopath_fs_cache.json`, which a test run must not clobber —
  `lib.nvim.fs.json` and `lib.nvim.fs.is_readable_file` are replaced for every
  persistence case. The *scans* are real, over directories built under
  `vim.fn.tempname()`.
* **the LSP.** `providers/lsp.lua` is driven with a canned
  `vim.lsp.buf_request_sync` response, one per shape a server can answer with
  (a single `Location`, a list of them, a `LocationLink`). That no request is
  made at all without an attached client is pinned in
  `functional_tests.lua`.

Everything else runs against the real filesystem, real buffers and a real
cursor. The path helpers exist to `fs_stat` and `fs_scandir`; a mocked
filesystem would only test the mock.

`H.tmpdir()` (and `functional_tests.lua`'s scratch dir) hands back the
*physical* path, with symlinks in the prefix already followed. On macOS
`vim.fn.tempname()` answers below `/var`, which is a symlink to `/private/var`,
and Neovim canonicalises a buffer's name when it is set — so a fixture written
to `/var/folders/…` comes back out of `nvim_buf_get_name` spelled
`/private/var/folders/…`. Resolving at the source means a fixture path and a
buffer name derived from it are the same string, so a spec comparing the two is
testing the resolver rather than the tmpdir layout. On Linux and Windows it
changes nothing.

## Writing a spec

```lua
-- scripts/ci/specs/my_thing_spec.lua
---@param H table
return function(H)
  H.check("does the thing", function()
    local dir = H.tmpdir()
    H.write(dir .. "/a.lua", { "return {}" })
    H.line_at("see " .. dir .. "/a.lua", "a.lua", { filetype = "lua" })

    local r = require("gopath.resolvers.common.filetoken").resolve()
    H.truthy(r, "expected a result")
    H.eq(r.exists, true)
  end)
end
```

Drop the file in `scripts/ci/specs/`; the runner discovers it. There is no
aggregator to register it in.

Two house rules:

* **Assert the reported text, not just that something failed.** A guard that
  turns a raw `E739` into "Could not create file: …" is what the
  guard is for; `pcall(...) == false` would pass either way.
* **Leave the editor as you found it.** `H.config_sandbox` restores the config
  to what it was before `fn` ran, not just to the defaults (`get()` hands back
  the live table, and `setup()` resets to defaults rather than an earlier
  spec's own options), and the specs that move the runtimepath, register
  commands or bind keys put them back.

## Coverage

82 files under `lua/`. 20 spec files under `scripts/ci/specs/`, 546 checks and
about 1880 executed assertions, plus the 38 checks in `functional_tests.lua`
and the 8 in `headless_tests.lua`.

| Spec | Covers |
| --- | --- |
| `util_path_spec` | `util/path.lua`: separator-normalising `join`, `exists`, and all four search strategies (runtimepath + its name index and TTL, `&path`/`suffixesadd`, `package.path`, the install dirs of installed-but-unloaded plugins) plus the composed `search_module` |
| `util_misc_spec` | `util/cross.lua` (with and without lib.nvim), `util/location.lua` (all five suffix forms, Windows drives, range clamping), `util/log.lua` (both notifier paths, the `dev_mode` gate), `util/safe.lua`, `util/safe_notify.lua`, `util/selection.lua` (single-line span extraction, mark order, multi-line/whitespace-only -> nil, MAXCOL clamping) |
| `config_spec` | `config/DEFAULTS.lua`'s shape and `config/init.lua`'s recursive merge: nested overrides, list-replacement, scalars over tables, resetting to defaults across calls |
| `url_spec` | `util/url.lua` (strict vs. loose detection, the drive-letter guard, normalisation, cursor extraction) and `resolvers/common/url.lua` (both passes, the `enable`/`bare_hosts` gates, configured schemes/TLDs) |
| `env_shorten_spec` | `env_shorten.lua`: all four root forms, every negative case from `TESTS/06`, multi-pair ordering, the buffer-facing `:GopathToReposDir`/`:GopathToNvimDir` (resolver functions, the longest-dir-wins rule, the "nothing configured" warning), a visual range shortening just the selection (literal match first, then buffer-relative), a relative Markdown-link path resolved against the buffer's directory and rewritten only when it lands under a configured root, and a URL (in a link or directly selected) never mistaken for one -- regression: used to mangle a URL into `$VAR/.../https:/...` when the buffer itself lived under the configured root |
| `external_spec` | `external/`: the extension/URL detector, `should_open_externally`, the opener and revealer argv chains through all their fallback layers, and the PDF mode chooser |
| `scheme_question_spec` | `external/helpers/ask_program.lua`: an address of any scheme but http, https and mailto is left to a lib.nvim that asks about it, and refused without one; web, mail and files with a colon are opened |
| `create_open_spec` | `create.lua` (the offer in every branch — including a resolved path that IS a directory — the lib.nvim `create_on_missing` dialog answered through the kit dialog hook, filetree.nvim, the directory prompt via ui.kit vs. `vim.ui.select`) and `open/init.lua` (URL / explorer / external / missing / placement / jump / escaping) |
| `tailsearch_spec` | `resolvers/common/tailsearch.lua`: `sanitize`, `suffix_candidates`, `pick_best`, `guess_roots`, `find_by_tail`, `cache_lookup`, and all four resolution entry points including the picker flow |
| `path_names_spec` | names that are ordinary on Linux: non-ASCII letters, `$HOME.md`, `a#b.md`, `[x]+.md`, two names that differ in case only, linked files and folders, through the resolvers, the index and the live search |
| `env_shorten_links_spec`, `selection_umlaut_spec` | shortening a line leaves anchors, short links and half a letter alone |
| `dollar_names_spec`, `dotfile_tail_spec`, `index_deleted_spec` | names with a `$`, dotfiles, and files that are gone since the index was built |
| `literal_names_spec` | a selected name with a `$` or a blank: the live search, the index, and opening it where `fnameescape` leaves the `$` alone |
| `goto_live_search_spec` | gF on a relative path that is not beside the buffer: the live search with real files, names with a blank or a `$`, the line, the offer to create |
| `late_search_spec`, `commit_late_spec` | a late answer of the search or of git does not take over another buffer |
| `lsp_columns_spec`, `unsaved_target_spec` | the position of a definition: the encoding of the server, unsaved edits |
| `live_roots_spec` | `truncated/roots.lua` and the walk of `truncated/finder.lua`: which folders are roots by themselves (not the home folder, a drive, a share), and that nested roots are read once without losing a hit |
| `linked_folder_spec` | the unsaved text of a file is found when the path leads to its folder through a link, or the file was opened through one |
| `open_failed_spec`, `help_quickfix_spec` | what is left behind when a file does not open or no help is found |
| `truncated_spec` | `truncated/cache.lua` (scan, exclusions, depth, both search strategies, persistence validation, staleness, roots, the refresh timer, no use of the deprecated `vim.loop`) and `truncated/finder.lua` (the async walk) |
| `lang_resolvers_spec` | `resolvers/common/lang_helper.lua` and all eight language resolvers — python, go, rust, c/cpp, javascript/typescript, csharp, zig, java — each against a real miniature project |
| `python_imported_name_spec` | `from . import x` and `from pkg import x` with the cursor on `x`: the module x, or the package when x is only a name in it |
| `common_resolvers_spec` | `resolvers/common/`: the extractor (terminators, boundary expansion, dedup, all three find algorithms), `linepath.lua`, `filetoken.lua`, `env_path.lua`, `help.lua` |
| `providers_spec` | `providers/token.lua`, `providers/builtin.lua`, `providers/treesitter.lua`, `providers/lsp.lua` |
| `lua_resolvers_spec` | `resolvers/lua/`: `require_path`, `binding_index`, `alias_index` (including the per-buffer cache and its invalidation), `chain`, `identifier_locator`, `local_to_module`, `ts_lua_ast` |
| `pipeline_spec` | `registry.lua` (per-language dispatch, custom resolvers, the `resolvers` allow-list) and `resolve.lua` (every phase, in order, with each one observable) |
| `commands_spec` | `commands.lua`: window-mode routing, the async tailsearch fallback, the clipboard format per result kind, the existence check, the visual-selection probe (direct URL/$VAR resolution before the tailsearch fallback), the debug report |
| `resolve_selection_spec` | `resolve_selection.lua`: direct (non-cursor) URL and `$VAR` resolution of a raw string -- what lets `probe_selection` resolve a PARTIAL selection of either, not just a plain file path |
| `alternate_spec` | `alternate/`: directory helpers, the similarity matcher, the selection UI on both backends, and the callback contract both entry points hang on |
| `wiring_spec` | `bindings/` (keymaps incl. overrides/lists/`false`, `:Gopath` and every alias, the autocommands), `open/help.lua`, `health.lua`, and `init.lua`'s `setup()` |
| `menu_spec` | `integrations/menu.lua`: the right-click "Paths" entry -- cursor vs. live-visual-selection resolution, per-kind entry gating, ui.nvim absence, `commands.open_result` wiring |
| `usrcmds_help_spec` | `bindings/usrcmds.lua` and lib.nvim's option float: `composer.help.undocumented("Gopath", { args = true })` is empty (the `mode` texts of `open`/`probe`), the texts stay one line / no trailing period / at most 80 characters, and every `enum_desc` key is a real value |
| `open_literal_spec` | `open/init.lua` in every mode, and the folder `create.lua` hands to filetree.nvim: files are opened by their real names (a `$NAME`, a line break, a leading `+`, `%`, `#`, a backtick) |

## Bugs pinned by a regression assertion

Found while writing the above, each marked `BUG:` at the assertion that pins
it. They are pinned rather than fixed: every one of them is a visible
behaviour change, and none of them blocked the specs.

1. **`resolvers/common/extractor/helpers.lua`'s `expand_right` keeps the
   terminator.** `expand_left` returns `j + 1`, `expand_right` returns `j`, so
   the character that ended the path ends up inside it. `strip_wrappers`
   cleans up brackets but not a space, comma, semicolon or quote — so
   `see docs/a.md, then run` yields the candidate `docs/a.md,`. The trailing
   *space* case is easy to miss on Windows, where the Win32 API tolerates one;
   on Linux and macOS it does not resolve.
2. **`resolvers/common/tailsearch.lua`'s `sanitize` strips a drive letter only
   from `<UPPER>:/`.** The strip is the first `gsub` in the chain, so it runs
   before backslashes are normalised, and `%u` excludes a lowercase drive.
   `C:\repos\x.lua` becomes the tail `C/repos/x.lua`, and the `:line:col`
   branch returns before the strip runs at all, so `E:/repos/x.lua:12:3`
   keeps its `E:` segment. It degrades rather than breaks (shorter suffixes
   are tried next), but the longest and most trusted candidate is the
   unmatchable one.
3. **`resolvers/lua/require_path.lua`'s previous-line lookup is dead code.**
   It scans the line above for a `require(...)` continued across lines, then
   checks `cursor_in(s, e, 1e9)` — meant as "any column", but `cursor_in`
   requires `col <= span_e`, so it always fails.
4. **`providers/token.lua` breaks the `path(line)` location format.** The
   module docstring promises to preserve it and `filetoken.looks_like_path`
   accepts it, but the cleanup ends with `token:gsub("%)$", "")`. What is left
   (`src/a.lua(42`) parses as a *filename*, so the file stops resolving too,
   not just the line number.
5. **`commands.lua`'s `check_under_cursor` help branch is unreachable.** It
   opens with `if not res or not res.path`, and a help result has no `path` —
   `common/help.lua` returns `{ language, kind, subject, subjects, source,
   confidence }`. `gC` on `vim.api` reports "no match to check: unknown"
   instead of "help target — nothing to check".
6. **`util/path.lua`'s `invalidate_caches()` does not clear the
   plugin-directory list.** It clears `_rtpidx` and `_pidx_*` but not
   `_pdir_*`, which sit in the same block of module locals, so a plugin set
   that changed without the runtimepath moving stays invisible.
7. **`resolvers/go/import_path.lua`'s `parse_import` is not anchored to an
   actual `import` statement.** Every sibling language resolver in this file
   anchors its pattern to the language's own import syntax — Python's
   `^%s*from`/`^%s*import`, Rust's `^%s*use`, C#/Java's `^%s*using`/
   `^%s*import`, Zig's `@import%(`, C's `#%s*include`. Go's is a bare
   `line:match('"([^"]+)"')`: any quoted string on the line that contains a
   "/" and happens to name a real package directory is resolved as an
   import, even a plain string literal on a line that has nothing to do
   with one.

Two more of the same family — a fallback presented as available when it
silently depends on the very thing it is a fallback for — have since been
**fixed** rather than left pinned:

* `create.lua`'s "built-in fallback" line was
  `require("lib.nvim.fs.write.to_file")(...)`, an unguarded require of the
  dependency `create_entry`'s own absence had just diagnosed. It is pcall'd
  now, at load time, right next to `create_entry`; a checkout missing both
  submodules gets `touch()`'s normal `(false, err)` return — and gopath's own
  "Could not create file: …" wording — instead of a raw "module not found"
  escaping the ui.select callback. (Superseded: the missing-path dialog is
  lib.nvim's `ui.kit.create_on_missing` now, so lib.nvim's `fs.create_entry`
  is a plain require and the `write.to_file` fallback is gone.)
* `health.lua`'s `check_lib_nvim()`'s last line ended the whole check with
  `require("lib.nvim.bindings.usercmd.composer").checkhealth("Gopath")`,
  unguarded — so on the one machine the "lib.nvim not found" branch above it
  diagnoses, that require threw and `:checkhealth gopath` aborted right after
  giving the diagnosis the user came for. It is guarded now, the same way
  `check()`'s own `lib.nvim.deps.health` probe already was.

Three more, found and fixed in the same pass: `util/path.lua`'s `exists()`,
`alternate/helpers/directory.lua`'s `extract_filename`/`extract_directory`,
and `tailsearch.lua`'s own `normalize()` each handed a raw path straight to a
"/"-only function (`fs_stat`, `fnamemodify`, `vim.fs.normalize`) — fine on
Windows, where `vim.fs.normalize` itself rewrites "\" to "/", but not on
Linux/macOS, where a backslash-spelled candidate survived unmangled and never
matched. Fixed by normalising separators before each call. Separately,
`commands.copy_location()` trusted a bare `vim.fn.setreg("+", ...)` as
proof the clipboard was written; that call is a silent no-op without a
provider (which this repo's own CI Neovim reports), so a failed copy still
told the user "copied to clipboard". Both branches now go through lib.nvim's
verified `copy_to_clipboard` in its callback form (`copy(text, on_done)`, which
returns at once instead of waiting for the system tool), and the notify only
claims success when `on_done` reports `true`.

This re-audit found and fixed one sibling instance of that same
backslash-vs-Linux defect, missed by the pass above: `linepath.lua`'s three
direct `fs_stat` probes (absolute-as-is, cwd-relative, buffer-relative) all
ran `vim.fs.normalize()` on the raw candidate text before separators were
normalised — only its fourth step, the tailsearch-tail fallback, already
converted first. Fixed the same way; pinned by
`common_resolvers_spec`'s "a backslash-spelled relative path resolves on
Linux too".

Four further quirks are pinned as *documented behaviour* rather than defects,
so a future change to any of them fails loudly: `config.get()` hands back the
live state table (as its docstring says); `extractor/find.lua`'s second
stacktrace pass re-matches the first one more greedily; `linepath`'s explicit
cwd join is unreachable because `fs_stat` already resolves relative paths
against the process cwd; and `cache.lua`'s own 18-entry exclusion list is
always overridden by the 7-entry one in `config/DEFAULTS.lua`.

## Deliberately not covered

* **`lua/gopath/@types/*.lua`, `alternate/@types`, `resolvers/@types`,
  `resolvers/lua/@types`, `truncated/@types`, `util/@types`** — pure
  `---@meta` annotations. No runtime code to run.
* **`plugin/gopath.lua`** — a three-line `vim.g.loaded_gopath` guard with no
  branch of its own.
* **`config/DEFAULTS.lua` as a file** — a declarative table; its *shape* is
  asserted in `config_spec` because the rest of the plugin indexes into it.
* **The actual launching of an external application.** What a system opener does with a path is the OS's business; the
  argv it is handed is gopath's, and that is what is asserted.
* **`truncated/cache.lua`'s periodic refresh callback.** The timer's setup and
  replacement are covered; waiting out a real interval would measure the clock,
  and `needs_refresh` + `build_async` are both driven directly.
* **The rendering half of the pickers** — what `ui.kit.select` / `kit.confirm`
  draw on screen. The specs assert the spec table handed to them (items, title,
  formatter, the select/cancel callbacks) and stop at that boundary; ui.nvim
  tests its own drawing.
* **Live LSP navigation.** No server is started. Every response shape
  `providers/lsp.lua` has to understand is fed to it directly.
* **What `TESTS/*.lua` is for**: which window a keymap opened, how a dialog
  looks, whether a PDF actually appeared. That is what the manual guides are,
  and a headless run cannot see it.
