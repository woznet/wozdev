# YAML Toolset

Claude Code plugin that runs **yaml-language-server** as a language server, so Claude gets syntax and schema diagnostics and code intelligence (symbols, hover, go to definition) for `.yaml` and `.yml` files, such as Home Assistant config, CI workflows, and Kubernetes manifests.

Part of the toolsets in the [woznet/wozdev](https://github.com/woznet/wozdev) marketplace. It does not need the `wozdev` plugin. The Home Assistant toolset pairs it with `home-assistant-skills`.

## What It Does

| Component           | File               | Effect                                                                                                      |
| ------------------- | ------------------ | ----------------------------------------------------------------------------------------------------------- |
| Language server     | `.lsp.json`        | Starts `yaml-language-server --stdio` for `.yaml` and `.yml` files                                          |
| Session-start check | `hooks/hooks.json` | Runs `hooks/check-binary.sh`, which shows the install command when `yaml-language-server` is not on `PATH` |

The plugin adds no skills, commands, or agents. Claude uses the server's diagnostics after each edit, so indentation and schema errors surface before the file is loaded. The check stays silent when the server is installed.

## Prerequisites

- Node.js and `yaml-language-server` on `PATH`:

  ```bash
  npm install -g yaml-language-server
  ```

- bash on `PATH` for the session-start check (Git Bash on Windows).

## Installation

The plugin ships in the [woznet/wozdev](https://github.com/woznet/wozdev) marketplace. Toolsets are meant to be turned on per project, so a project gets only the language servers it uses. To enable it for one project (recorded in the project's `.claude/settings.json`, which you can commit):

```bash
claude plugin marketplace add woznet/wozdev --scope project
claude plugin install yaml-toolset --marketplace woznet/wozdev --scope project
```

Or use `/wozdev:toolset yaml` or `Enable-ClaudeToolset.ps1 -Toolset Yaml`; see [Toolsets](../../README.md#toolsets) in the marketplace README. The script also turns off older YAML language-server plugins that would start a second server. To enable it everywhere instead, install it at user scope from inside Claude Code:

```text
/plugin marketplace add woznet/wozdev
/plugin install yaml-toolset@wozdev
```

Run `/reload-plugins` or restart Claude Code afterward so the language server starts.

To try the plugin without installing it, clone the repository and point Claude Code at it:

```bash
git clone https://github.com/woznet/wozdev.git
claude --plugin-dir wozdev/plugins/yaml-toolset
```

## Updating

Claude Code caches the plugin by the `version` in `plugins/yaml-toolset/.claude-plugin/plugin.json` and replaces the cached copy only when that version changes. To pick up a release, refresh the marketplace, update the plugin, then restart Claude Code:

```bash
claude plugin marketplace update wozdev
```

```bash
claude plugin update yaml-toolset@wozdev
```

Updating the plugin does not update the language server itself; run `npm install -g yaml-language-server` for that.

## License

[MIT](../../LICENSE)
