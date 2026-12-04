# YAML Toolset

Claude Code plugin that runs **yaml-language-server** as a language server, so Claude gets diagnostics and code intelligence (symbols, hover, go to definition) for `.yaml` and `.yml` files.

Part of the toolsets in the [woznet/wozdev](https://github.com/woznet/wozdev) marketplace. It does not need the `wozdev` plugin.

## Prerequisites

Node.js and `yaml-language-server` on `PATH`. The Home Assistant toolset includes this plugin.

```bash
npm install -g yaml-language-server
```

At session start a hook checks that the server is on `PATH` and, if it is missing, shows the install command. It stays silent otherwise.

## Installation

Enable it for one project (recorded in the project's `.claude/settings.json`):

```bash
claude plugin install yaml-toolset --marketplace woznet/wozdev --scope project
```

Or use `/wozdev:toolset` or `Enable-ClaudeToolset.ps1`; see the [marketplace README](../../README.md#toolsets).

## License

[MIT](../../LICENSE)
