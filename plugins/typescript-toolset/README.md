# TypeScript Toolset

Claude Code plugin that runs the language server built into **TypeScript 7** (`tsc --lsp --stdio`), so Claude gets diagnostics and code intelligence (symbols, hover, go to definition, find references) for `.ts`, `.tsx`, `.js`, `.jsx`, `.mts`, `.cts`, `.mjs`, and `.cjs` files.

Part of the toolsets in the [woznet/wozdev](https://github.com/woznet/wozdev) marketplace. It does not need the `wozdev` plugin.

## What It Does

| Component           | File               | Effect                                                                                                                          |
| ------------------- | ------------------ | ------------------------------------------------------------------------------------------------------------------------------- |
| Language server     | `.lsp.json`        | Starts `tsc --lsp --stdio` for TypeScript and JavaScript files                                                                  |
| Session-start check | `hooks/hooks.json` | Runs `hooks/check-binary.sh`, which shows the install command when `tsc` is not on `PATH` or is older than TypeScript 7 |

The plugin adds no skills, commands, or agents. Claude uses the server's diagnostics after each edit, so type errors surface without running `tsc` by hand. The check stays silent when a suitable `tsc` is installed.

TypeScript 7 no longer ships the `tsserver` that `typescript-language-server` (and `typescript-lsp@claude-plugins-official`) depend on, which is why this plugin uses `tsc --lsp`. Projects that pin an older TypeScript are still checked by the global TypeScript 7.

## Prerequisites

- TypeScript 7 or later installed globally, so `tsc` on `PATH` is the native compiler:

  ```bash
  npm install -g typescript@latest
  ```

- bash on `PATH` for the session-start check (Git Bash on Windows).

## Installation

The plugin ships in the [woznet/wozdev](https://github.com/woznet/wozdev) marketplace. Toolsets are meant to be turned on per project, so a project gets only the language servers it uses. To enable it for one project (recorded in the project's `.claude/settings.json`, which you can commit):

```bash
claude plugin marketplace add woznet/wozdev --scope project
claude plugin install typescript-toolset --marketplace woznet/wozdev --scope project
```

Or use `/wozdev:toolset typescript` or `Enable-ClaudeToolset.ps1 -Toolset TypeScript`; see [Toolsets](../../README.md#toolsets) in the marketplace README. The script also turns off older TypeScript language-server plugins (such as `typescript-lsp@claude-plugins-official`) that would start a second server. To enable it everywhere instead, install it at user scope from inside Claude Code:

```text
/plugin marketplace add woznet/wozdev
/plugin install typescript-toolset@wozdev
```

Run `/reload-plugins` or restart Claude Code afterward so the language server starts.

To try the plugin without installing it, clone the repository and point Claude Code at it:

```bash
git clone https://github.com/woznet/wozdev.git
claude --plugin-dir wozdev/plugins/typescript-toolset
```

## Updating

Claude Code caches the plugin by the `version` in `plugins/typescript-toolset/.claude-plugin/plugin.json` and replaces the cached copy only when that version changes. To pick up a release, refresh the marketplace, update the plugin, then restart Claude Code:

```bash
claude plugin marketplace update wozdev
```

```bash
claude plugin update typescript-toolset@wozdev
```

Updating the plugin does not update TypeScript itself; run `npm install -g typescript@latest` for that.

## License

[MIT](../../LICENSE)
