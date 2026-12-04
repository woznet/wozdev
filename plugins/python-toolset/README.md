# Python Toolset

Claude Code plugin that runs **Pyright (`pyright-langserver`)** as a language server, so Claude gets diagnostics and code intelligence (symbols, hover, go to definition) for `.py` and `.pyi` files.

Part of the toolsets in the [woznet/wozdev](https://github.com/woznet/wozdev) marketplace. It does not need the `wozdev` plugin.

## Prerequisites

Pyright on `PATH`, from npm (below) or `pip install pyright`.

```bash
npm install -g pyright
```

At session start a hook checks that the server is on `PATH` and, if it is missing, shows the install command. It stays silent otherwise.

## Installation

Enable it for one project (recorded in the project's `.claude/settings.json`):

```bash
claude plugin install python-toolset --marketplace woznet/wozdev --scope project
```

Or use `/wozdev:toolset` or `Enable-ClaudeToolset.ps1`; see the [marketplace README](../../README.md#toolsets).

## License

[MIT](../../LICENSE)
