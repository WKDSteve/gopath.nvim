# Health Check & Troubleshooting

Diagnostics and fixes for common gopath.nvim issues.

## Contents

- [Health Check](#health-check)
- [Troubleshooting](#troubleshooting)

---

## Health Check

```vim
:checkhealth gopath
```

Checks:
- Neovim version compatibility
- External tools: `git`
- Active LSP clients
- Tree-sitter: whether a parser is available for the filetype of the buffer
  you ran `:checkhealth gopath` from (asked of Neovim's built-in
  `vim.treesitter`; nvim-treesitter is not required)
- which-key.nvim availability
- Configuration (linepath, tailsearch, alternate, keymaps)
- `setup()` options: unrecognized keys (with a "did you mean" hint) and
  values that did not fit their option — each falls back to its default
  instead of being silently ignored or breaking gopath at some later call
- Truncated path cache status
- The required lib.nvim, the optional plugins (open.nvim, tasks.nvim, ui.nvim,
  filetree.nvim, pdfport.nvim, images.nvim) and which language resolvers are
  enabled

---

## Troubleshooting

### `gP` does nothing (and `:checkhealth gopath` / `:Gopath` don't even exist)
This means gopath.nvim was never loaded at all. With lazy.nvim that happens
when the spec has no `event`/`cmd`/`keys`/`ft` trigger and no `lazy = false`
while your setup makes plugins lazy by default (`defaults = { lazy = true }`,
or gopath is only listed as a dependency). There is no error: the plugin
manager simply never calls `require("gopath").setup(...)`, so no keymaps, no
commands, nothing. Add `event = "VeryLazy"` (the simplest trigger) or `lazy =
false` — see [docs/installation.md](./installation.md).

### `gP` does nothing (but `:Gopath debug` / `:checkhealth gopath` work)
1. `:Gopath debug` — shows what the resolver found (or why it failed)
2. `:checkhealth gopath` — verify external tools and config
3. Ensure Neovim ≥ 0.11

### Path not found
- Try `<leader>pp` (probe) — also tries shorter ends of the path and asks when several files match
- Run `:Gopath probe` to see if tailsearch finds it
- Add an explicit root: `:Gopath cache add-root <dir>`

### Truncated path (`...`) not resolving
- Check cache: `:Gopath cache info`
- Rebuild: `:Gopath cache build`
- Check that `truncated.live_search_fallback` is not `false`

### Multiple matches / wrong file opened
- The open keymaps take the shortest matching path without asking; the probe
  (`<leader>pp`) shows a picker (`tailsearch.ask_on_ambiguous = true`, default)
- Set `tailsearch.roots` explicitly to narrow the search scope
