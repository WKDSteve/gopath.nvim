---@meta
---@module 'gopath.@types.resolvers'
---@brief Type definitions for the resolver pipeline contracts.
---@description
--- Defines `GopathResult` (the canonical output of every resolver),
--- `Resolver` (the interface each resolver module must implement) and
--- `GopathResolveOpts` (the options accepted by `resolve.resolve_at_cursor`).
--- Treesitter node stub `TSNode` is also kept here for LSP convenience.

---@class GopathResult
--- Canonical output produced by every resolver and consumed by openers.
---@field kind       GopathKind   What was resolved (module, file, help, …)
---@field path       string|nil   Absolute file path, forward-slash canonical on every
---                               platform (see `gopath.util.cross`); nil only for "help"
---                               results. Resolvers normalise at their source: on Windows a
---                               buffer name and a `package.searchpath` answer are
---                               backslash-spelled, and two spellings of one file defeat the
---                               caches and tail searches that key on this field.
---@field subject    string|nil   Help subject string (only for kind = "help")
---@field language   string       Filetype of the buffer where resolution occurred
---@field range      GopathRange|nil  Target cursor position inside the opened file; nil = top of file
---@field chain      string[]|nil Dotted access chain if resolution followed a member chain
---@field source     GopathSource Which resolver produced the result
---@field confidence number
--- Heuristic quality score in the range [0, 1].
--- Guidelines: 1.0 = definitive (LSP); 0.85 = strong heuristic (require path found on rtp);
--- 0.75 = likely correct (filetoken found on &path); 0.5 = uncertain (cfile fallback);
--- 0.3 = low-confidence guess (non-existing path). Used to break ties when multiple
--- resolvers succeed; the result with the highest confidence wins.
---@field folder     boolean|nil  A folder that the text names as one; `exists` is false, as for every folder
---@field exists     boolean      True when the file at `path` was confirmed to exist on disk
---@field unchecked?  boolean     The path is on another computer and was not looked up (`gopath.util.share`); `exists` is false
---@field written?   GopathWrittenPath[] For a file that was not found: the path as the text has it, what a search looks for
---@field task?      { id: string, kind: "task"|"done", title: string, root: string }  Set by the task-id resolver
---@field alternatives? GopathResult[] Every target when one token resolved to several (the task-id resolver); `gopath.commands` asks

---@class GopathWrittenPath
---@field path     string
---@field line     integer|nil
---@field col      integer|nil
---@field literal? boolean  The name holds a blank or a `$`; it is looked up whole
---@field whole?   boolean  Of a literal name: surely one name, so a new file may be called that
---@field atomic?  boolean  Has a `[segment]` or an unset `${VAR}/`; no part of the name stands for it

---@class Resolver
--- Interface every language-specific resolver module must satisfy.
---@field resolve fun(): GopathResult|nil

---@class GopathResolveOpts
--- Options accepted by `resolve.resolve_at_cursor`.
---@field order      string[]|nil  Override provider order for this call ({"lsp","treesitter","builtin"})
---@field timeout_ms integer|nil   LSP request timeout in milliseconds; falls back to config value
---@field shares     boolean|nil   The user asked for this path with a key or a command: also look on another computer
---                                (`//server/x`). Without it such a path is only named (`GopathResult.unchecked`).

---@class _AliasEntry
---@field kind   '"require"'|'"chain"'|'"id"'
---@field module string|nil
---@field chain  string|nil
---@field id     string|nil

---@class _AliasCache
---@field tick integer
---@field map  table<string,_AliasEntry>

---@class TSNode  Minimal Tree-sitter node stub for LuaLS
---@field type              fun(self:TSNode):string
---@field parent            fun(self:TSNode):TSNode|nil
---@field range             fun(self:TSNode):integer,integer,integer,integer
---@field start             fun(self:TSNode):integer,integer,integer
---@field end_              fun(self:TSNode):integer,integer,integer
---@field field             fun(self:TSNode, name:string):TSNode[]
---@field child              fun(self:TSNode, index:integer):TSNode|nil
---@field named_child        fun(self:TSNode, index:integer):TSNode|nil
---@field child_count        fun(self:TSNode):integer
---@field named_child_count  fun(self:TSNode):integer

---@class TSQuery  Minimal Tree-sitter compiled-query stub for LuaLS
---@field captures      string[]
---@field iter_captures fun(self:TSQuery, node:TSNode, source:string|integer):fun():integer,TSNode,any
