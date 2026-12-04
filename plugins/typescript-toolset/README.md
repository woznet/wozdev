# TypeScript Toolset

Claude Code plugin that runs the language server built into **TypeScript 7** (`tsc --lsp --stdio`), so Claude gets diagnostics and code intelligence (symbols, hover, go to definition) for `.ts`, `.tsx`, `.js`, `.jsx`, `.mts`, `.cts`, `.mjs`, and `.cjs` files.

Part of the toolsets in the [woznet/wozdev](https://github.com/woznet/wozdev) marketplace. It does not need the `wozdev` plugin.

## Prerequisites

TypeScript 7 or later installed globally, so `tsc` on `PATH` is the native compiler. TypeScript 7 no longer ships the `tsserver` that `typescript-language-server` (and `typescript-lsp@claude-plugins-official`) depend on, which is why this plugin uses `tsc --lsp`. Projects that pin an older TypeScript are still checked by the global TypeScript 7.

```bash
npm install -g typescript@latest
```

At session start a hook checks that the server is on `PATH` and, if it is missing, shows the install command. It stays silent otherwise.

## Installation

Enable it for one project (recorded in the project's `.claude/settings.json`):

```bash
claude plugin install typescript-toolset --marketplace woznet/wozdev --scope project
```

Or use `/wozdev:toolset` or `Enable-ClaudeToolset.ps1`; see the [marketplace README](../../README.md#toolsets).

## License

[MIT](../../LICENSE)
