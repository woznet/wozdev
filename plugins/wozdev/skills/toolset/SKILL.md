---
name: toolset
description: 'Claude Code only. Switches the Home Assistant, TypeScript, Python, or YAML toolset on or off for the current project by enabling its plugins from the woznet/wozdev marketplace in the committed .claude/settings.json and installing any missing language server. Use when asked to enable, set up, add, turn on, or turn off a toolset, language server, LSP, or the Home Assistant skills for a project - for example "set up python tools here" or "/wozdev:toolset typescript yaml". Not for editing other Claude Code settings or installing unrelated plugins.'
argument-hint: '<homeassistant|typescript|python|yaml>... [--disable]'
---

# Toolset

Enable or disable per-language toolsets for one project with `scripts/Enable-ClaudeToolset.ps1`.

| Toolset | Plugins (marketplace `wozdev`) | Language server |
|---|---|---|
| `HomeAssistant` | `home-assistant-skills` + everything in `Yaml` | - |
| `TypeScript` | `typescript-toolset` | `tsc --lsp` (TypeScript 7+) |
| `Python` | `python-toolset` | `pyright-langserver` |
| `Yaml` | `yaml-toolset` | `yaml-language-server` |

## Steps

1. Check that you are running in Claude Code. In any other agent, such as GitHub Copilot in VS Code, stop here: do not run the script or edit `.claude/settings.json`. Tell the user that toolsets are Claude Code plugins, and that the editor's own Python, TypeScript, or YAML extension provides the same language support there.
2. Map the user's words to toolset names: "home assistant" / "ha" → `HomeAssistant`, "ts" / "typescript" / "javascript" → `TypeScript`, "py" / "python" → `Python`, "yaml" / "yml" → `Yaml`. With no toolset named, ask which ones.
3. Run from the project root (PowerShell 7 or Windows PowerShell 5.1). Use `-Command`, not `-File`: with `-File`, `Python,Yaml` arrives as one string and fails validation.

   ```bash
   pwsh -NoProfile -Command "& '<skill-dir>/scripts/Enable-ClaudeToolset.ps1' -Toolset Python,Yaml"
   ```

   `<skill-dir>` is this skill's base directory. Add `-Disable` to turn toolsets off, `-SkipInstall` when the user does not want global npm installs, and `-WhatIf` to preview.
4. Report the table the script prints: each toolset, its plugins, and whether its language server is installed. Pass on any warning as written.
5. Tell the user to run `/reload-plugins` (or restart Claude Code) so the language servers start, and that `.claude/settings.json` changed and can be committed so the project carries the toolsets.

## Notes

- The script calls `claude plugin marketplace add <source> --scope project` and `claude plugin install <plugin> --marketplace <source> --scope project`. It reuses the source this machine already registered for `wozdev`, so the project declaration never conflicts with user settings.
- It reads the effective plugin state (user, project, then local settings) and disables, at project scope, older plugins that would start a second server for the same language: `typescript-lsp@claude-plugins-official`, `pyright-lsp@claude-plugins-official`, `yaml-lsp-local@local-ha-plugins`, and `home-assistant-skills@home-assistant-skills`. It warns when `.claude/settings.local.json` overrides a change.
- Projects without the wozdev plugin can run the same script from the marketplace clone (`~/.claude/plugins/marketplaces/wozdev/plugins/wozdev/skills/toolset/scripts/`), or the plain `claude plugin install` lines in the marketplace README.
