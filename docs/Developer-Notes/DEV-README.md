# Gopath.nvim - Developer Documentation

This document provides in-depth technical information for developers who want to extend, customize, or contribute to gopath.nvim.

> **Subsystem deep dives** (user-facing):
> [Cache](../cache.md) · [Resolution pipeline](../resolution.md) ·
> [Lua symbol resolution](../lua-symbols.md). Full docs index:
> [docs/README.md](../README.md).

---

## Architecture

### Core Components

```sh
lua/gopath/
  init.lua          public API and setup (incl. the cache.setup wiring)
  config/           DEFAULTS.lua and the validation of setup() options
  bindings/         keymaps, user commands, autocommands
  resolve.lua       the ordered stages of the synchronous pipeline
  registry.lua      per-filetype resolvers and the provider pipelines
  commands.lua      command implementations, async goto_at_cursor
  create.lua        create-on-missing
  health.lua        :checkhealth gopath
  providers/        lsp, treesitter, builtin, token under the cursor
  resolvers/        common/ (all filetypes) and one folder per language
  truncated/        filesystem index and live search (see cache.md)
  open/             window placement, jump, help, commit view
  alternate/        fuzzy alternates
  external/         system opener, file-manager reveal, PDF and image hand-off
  integrations/     the context-menu entry
  util/             paths, location parsing (see util/location.md), logging
```

---

## Resolution Flow

The stages, their order and the async open flow are described in
[resolution.md](../resolution.md); the list itself is `STAGES` in
[`resolve.lua`](../../lua/gopath/resolve.lua), followed by the language phase,
the bare-host URL and the fallbacks.

---

## Providers and resolvers

A provider (`lsp`, `treesitter`, `builtin`) is one pipeline of the language
phase; the three are the `PIPELINE` table in
[`registry.lua`](../../lua/gopath/registry.lua), tried in the `order` option.

A resolver is a module with `resolve()` that returns a result or `nil` and opens
nothing. The result fields are listed in
[resolution.md](../resolution.md#the-result-type).

A built-in language resolver is registered in the `RES` and `BUILTIN_ORDER`
tables of `registry.lua`.

## Custom resolvers

`languages.<filetype>.custom_resolvers` takes a list of modules with a
`resolve()` function, or their module names. They run before the built-in
resolvers of the language phase, under `pcall`; the first result wins. The
filetype needs its entry in `languages` with `enable` not `false`, and one of
the filetypes `registry.lua` knows.

```lua
require("gopath").setup({
  languages = {
    python = { enable = true, custom_resolvers = { "my.gopath.python" } },
  },
})
```

`languages.<filetype>.resolvers` restricts the built-in ones by name, in every
provider pass (LSP, Treesitter, builtin); its order changes nothing. Without
`symbol_locator` the LSP pass does not ask the language server, and `chain` or
`binding_index` alone resolve nothing: they feed `symbol_locator` (see
[lua-symbols.md](../lua-symbols.md#configuration)).

---

## Alternate Resolution Deep Dive

### Similarity Algorithm

Levenshtein similarity with a prefix bonus, in
`lua/gopath/alternate/helpers/matcher.lua`.

### Ordering: similarity first, history as the tiebreak

`matcher.find_similar_files` sorts by similarity alone. `alternate/frecency.lua`
then reorders the surviving candidates by what was chosen from this dialog
before, through
[`lib.nvim.frecency`](https://github.com/WKDSteve/lib.nvim/blob/main/lua/lib/nvim/frecency/README.md)
on the `gopath-alternates` namespace.

The pass runs in `alternate/init.lua`'s `present()`, which is where both entry
points meet — `try_resolve` and the truncated-path route that arrives with
pre-built matches. Reordering in the matcher instead would have covered only
the first and ranked the same file two different ways depending on how the
dialog was reached.

**The cap is the design.** The bonus is
`max_bonus × score / (score + K)` with `K` set to one fresh visit's worth of
score, so it saturates instead of growing with the visit count. Without it a
single visit scores `log(2) × 100 ≈ 69` on the same 0–100 scale similarity
uses, and the list would be ordered by history with similarity as decoration.
Capped at 10 against a threshold of 75, it reorders inside a band and never
inverts a clear winner. Both properties are asserted in
`scripts/ci/functional_tests.lua`.

Recorded on the **choice**, not the open — a file is opened for a dozen
reasons, picked out of this list for exactly one — and flushed immediately,
because this dialog is rare enough that the write costs nothing.

## External File Opening

Extensions and opener chain: [FEATURES/EXTERNAL.md](../FEATURES/EXTERNAL.md).
`external.extensions` extends the built-in list.

---

### Line/Column Support (all filetypes)

Line and column parsing is filetype-agnostic — see
[location.md](./util/location.md). Gopath automatically parses and respects
line and column numbers in file paths:

#### Supported Formats

| Format | Example | Description |
|--------|---------|-------------|
| `:line` | `file.lua:42` | Line only |
| `:line:col` | `file.lua:42:15` | Line and column |
| `(line)` | `file.lua(42)` | Parenthesis format |
| `(line:col)` | `file.lua(42:15)` | Parenthesis with column |
| `+line` | `file.lua +42` | Vim-style |

#### Examples

```lua
-- In any buffer or :messages
"Error in lua/gopath/init.lua:42:15"
--        ^^^^^^^^^^^^^^^^^^^^^^^^
-- Cursor here → gP → Opens at line 42, column 15

-- Works with truncated paths
"...nvim-data/lazy/gopath.nvim/lua/gopath/config.lua:100"
-- Resolves and opens at line 100
```

#### LSP Integration

When LSP is available, line/column information is automatically provided for symbol definitions:

```lua
local setup = require("gopath.config").setup
--                                     ^^^^^
-- Cursor here → gP → Opens config.lua at exact setup() definition
```

## Debugging

`:Gopath debug` (`g?`) prints what was found under the cursor to `:messages`;
`dev_mode = true` logs which stage matched and which resolver failed.

## Testing

See [CONTRIBUTING.md](../CONTRIBUTING.md#tests).

---

## License

MIT License - see [LICENSE](../../LICENSE) file for details.

---
