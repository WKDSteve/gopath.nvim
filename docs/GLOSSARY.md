# Glossary

The words this repository uses, explained as far as they matter here. It is not
a manual: each entry says what the term means in gopath.nvim and where to read
more. How a jump is put together is in [resolution.md](resolution.md).

- [Terms of this plugin](#terms-of-this-plugin)
- [Concepts and architecture](#concepts-and-architecture)
- [Neovim](#neovim)
- [Tools and libraries](#tools-and-libraries)

## Terms of this plugin

| Term | Meaning here | More |
| --- | --- | --- |
| **Reference** | The text under the cursor that names a target: a path, a `require()`, a `:help` tag, a stack-trace frame, a URL, a task id or a commit hash. | [scope.md](scope.md) |
| **Location suffix** | The line and column behind a path, written `:line:col`, `(line)` or `+line`. The jump lands there. | [FEATURES/LANGUAGES.md](FEATURES/LANGUAGES.md#universal-all-filetypes) |
| **Task id** | `<area>/<slug>`, opened as its task file through tasks.nvim. Only an id a vault knows counts, anything else is read as a path. | [resolution.md](resolution.md#phase-order) |
| **Commit hash** | 7 to 40 hex digits with at least one digit and one letter, or `repo@hash`. It opens the commit; a file spelled the same wins. | [FEATURES/COMMITS.md](FEATURES/COMMITS.md#what-counts-as-a-commit) |
| **Truncated path** | A path whose front is cut off, as error messages print it (`.../lua/config/init.lua`). It is matched by its tail. | [cache.md](cache.md) |
| **Suffix (tail) search** | Finding real files whose path ends with the visible fragment. | [FEATURES/NAVIGATION.md](FEATURES/NAVIGATION.md#suffix-based-search) |
| **Filesystem cache** | The index of file paths that the tail search reads, built in the background. `:Gopath cache build` rebuilds it. | [cache.md](cache.md) |
| **Fuzzy alternate** | A file with a similar name in the same directory, offered when the path does not exist. It is never opened without a choice. | [FEATURES/NAVIGATION.md](FEATURES/NAVIGATION.md#fuzzy-alternate-resolution) |
| **Frecency** | Which alternates you chose before, how often and how recently. It only reorders candidates of nearly equal similarity. | [configuration.md](configuration.md) |
| **Create on missing** | The question whether to create a file that was resolved but does not exist. `gC` asks it directly. | [resolution.md](resolution.md#not-found-fallbacks) |
| **Probe** | Resolving exactly the selected text, or the path under the cursor, into a vertical split (`<leader>pp`). | [FEATURES/NAVIGATION.md](FEATURES/NAVIGATION.md#visual-selection-probe) |
| **Reveal** | Showing the target in the system file manager (`gM`) or in filetree.nvim (`gT`) without opening it. | [what-you-get.md](what-you-get.md) |
| **External file** | An image, PDF, archive or other non-text file, handed to the system's default application instead of a buffer. | [FEATURES/EXTERNAL.md](FEATURES/EXTERNAL.md) |
| **Shortening** | The reverse of expanding `$VAR`: `:Gopath to-repos-dir` and `to-nvim-dir` rewrite an absolute path on the line back to a variable spelling. | [BINDINGS.md](BINDINGS.md) |

## Concepts and architecture

| Term | Meaning here | More |
| --- | --- | --- |
| **Resolution pipeline** | The ordered chain of methods, from the most certain to the least. The first answer wins. | [resolution.md](resolution.md#phase-order) |
| **Resolver** | One method that turns a reference into a candidate (path and position). It does not open anything. | [CONTRIBUTING.md](CONTRIBUTING.md) |
| **Provider** | A source of answers in the language phase: `lsp`, `treesitter` or `builtin`, tried in the `order` option. | [lua-symbols.md](lua-symbols.md#provider-pipelines--order) |
| **Mode** | `hybrid` (the default) uses all providers in order; `lsp`, `treesitter` or `builtin` restrict the language phase to one. The other phases still run. | [configuration.md](configuration.md) |
| **Chain** | A method or field path such as `a.b.c`, followed to the definition of its last part. | [lua-symbols.md](lua-symbols.md) |
| **Custom resolver** | Your own resolver for a filetype (`custom_resolvers`), run before the built-in ones. | [FEATURES/LANGUAGES.md](FEATURES/LANGUAGES.md) |

## Neovim

| Term | Meaning here | More |
| --- | --- | --- |
| **`<cfile>`** | The file name Neovim itself reads under the cursor. gopath starts from a wider token and uses `<cfile>` as the last resort. | [resolution.md](resolution.md#token-extraction--path-normalization) |
| **LSP** (Language Server Protocol) | Protocol between an editor and a language server. Its definition answer is the first provider, and is skipped when no client is attached. | [Specification](https://microsoft.github.io/language-server-protocol/) |
| **Tree-sitter** | Incremental parser that gives a syntax tree. The `treesitter` provider reads the node under the cursor instead of guessing from the line. | [tree-sitter.github.io](https://tree-sitter.github.io/tree-sitter/) |
| **Health check** | `:checkhealth gopath`: among other things, whether the filetype of the buffer has a Tree-sitter parser. | [troubleshooting.md](troubleshooting.md#health-check) |

## Tools and libraries

| Term | Meaning here | More |
| --- | --- | --- |
| **fd / rg** | Optional. They speed up resolving a truncated path; without them gopath walks the directories itself. | [installation.md](installation.md#requirements) |
| **lib.nvim** | Shared base of the plugins of this family: command layer, notifications, file writes, progress. | [lib.nvim](https://github.com/WKDSteve/lib.nvim) |
| **ui.nvim** | Optional here: its `ui.kit` draws the pickers and the prompts for creating a missing target; without it `vim.ui.select` and `vim.ui.input` are used. | [ui.nvim](https://github.com/WKDSteve/ui.nvim) |
| **testing.nvim** | Test runner of this family; runs the specs headless. | [testing.nvim](https://github.com/WKDSteve/testing.nvim) |
