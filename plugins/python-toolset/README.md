# Python Toolset

Claude Code plugin that runs **Pyright (`pyright-langserver`)** as a language server, so Claude gets type-checking diagnostics and code intelligence (symbols, hover, go to definition, find references) for `.py` and `.pyi` files.

Part of the toolsets in the [woznet/wozdev](https://github.com/woznet/wozdev) marketplace. It does not need the `wozdev` plugin.

## What It Does

| Component                 | File                          | Effect                                                                                                    |
| ------------------------- | ----------------------------- | --------------------------------------------------------------------------------------------------------- |
| Language server           | `.lsp.json`                   | Starts `pyright-langserver --stdio` for `.py` and `.pyi` files                                            |
| Session-start check       | `hooks/hooks.json`            | Runs `hooks/check-binary.sh`, which shows the install command when `pyright-langserver` is not on `PATH` |

The plugin adds no skills, commands, or agents. Claude uses the server's diagnostics after each edit, so type errors surface without running `pyright` by hand. The check stays silent when the server is installed.

## Prerequisites

- Pyright on `PATH`, from npm or `pip install pyright`:

  ```bash
  npm install -g pyright
  ```

- bash on `PATH` for the session-start check (Git Bash on Windows).

## Installation

The plugin ships in the [woznet/wozdev](https://github.com/woznet/wozdev) marketplace. Toolsets are meant to be turned on per project, so a project gets only the language servers it uses. To enable it for one project (recorded in the project's `.claude/settings.json`, which you can commit):

```bash
claude plugin marketplace add woznet/wozdev --scope project
claude plugin install python-toolset --marketplace woznet/wozdev --scope project
```

Or use `/wozdev:toolset python` or `Enable-ClaudeToolset.ps1 -Toolset Python`; see [Toolsets](../../README.md#toolsets) in the marketplace README. The script also turns off older Python language-server plugins (such as `pyright-lsp@claude-plugins-official`) that would start a second server. To enable it everywhere instead, install it at user scope from inside Claude Code:

```text
/plugin marketplace add woznet/wozdev
/plugin install python-toolset@wozdev
```

Run `/reload-plugins` or restart Claude Code afterward so the language server starts.

To try the plugin without installing it, clone the repository and point Claude Code at it:

```bash
git clone https://github.com/woznet/wozdev.git
claude --plugin-dir wozdev/plugins/python-toolset
```

## Updating

Claude Code caches the plugin by the `version` in `plugins/python-toolset/.claude-plugin/plugin.json` and replaces the cached copy only when that version changes. To pick up a release, refresh the marketplace, update the plugin, then restart Claude Code:

```bash
claude plugin marketplace update wozdev
```

```bash
claude plugin update python-toolset@wozdev
```

Updating the plugin does not update Pyright itself; run `npm install -g pyright` (or `pip install -U pyright`) for that.

## License

[MIT](../../LICENSE)
