# WozDev

Woz's Claude Code plugin marketplace. Add it once, then install whichever plugins you want.

## Plugins

<!-- rumdl-disable MD033 -->

|                                                                                                                                        | Plugin                                     | What it does                                                                                                                                                                                     |
| -------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| <img src="plugins/wozdev/.claude-plugin/icon.png" alt="wozdev icon: a prompt chevron fanning out to three sub-agent nodes" width="48"> | [`wozdev`](plugins/wozdev/README.md)       | House-style skills with bundled checkers for Markdown, PowerShell, and shell, a prompt optimizer, a sub-agent orchestrator, a build doc writer, a PRD and spec writer, an autoresearch experiment loop, and a per-project toolset switcher |
| <img src="plugins/deep-wiki/.claude-plugin/icon.png" alt="deep-wiki icon: a wiki page with a diagram and text lines" width="48">       | [`deep-wiki`](plugins/deep-wiki/README.md) | Generates Mermaid-rich, source-cited wikis for code repositories: a dark-mode VitePress site, onboarding guides, deep research, a risk and technical-debt report, `AGENTS.md`, and `llms.txt` (fork of microsoft/skills deep-wiki) |

<!-- rumdl-enable MD033 -->

### Toolset Plugins

Smaller plugins you switch on per project, one per language. None of them needs the `wozdev` plugin.

| Toolset        | Plugins                                                      | What it adds                                                                                                                                    |
| -------------- | ------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| Home Assistant | `home-assistant-skills` + [`yaml-toolset`](plugins/yaml-toolset/README.md) | Home Assistant best-practice skills (re-listed from [homeassistant-ai/skills](https://github.com/homeassistant-ai/skills)) and YAML diagnostics |
| TypeScript     | [`typescript-toolset`](plugins/typescript-toolset/README.md) | The language server built into TypeScript 7 (`tsc --lsp`)                                                                                       |
| Python         | [`python-toolset`](plugins/python-toolset/README.md)         | The Pyright language server                                                                                                                     |
| YAML           | [`yaml-toolset`](plugins/yaml-toolset/README.md)             | `yaml-language-server` diagnostics for `.yaml` and `.yml`                                                                                       |

Each language-server plugin checks at session start that its server is on `PATH` (and, for TypeScript, that it is version 7 or later) and shows the install command when it is not. Each has its own README covering prerequisites, installation, and updating; `home-assistant-skills` is documented [upstream](https://github.com/homeassistant-ai/skills).

## Installation

In Claude Code, add this repository as a plugin marketplace:

```text
/plugin marketplace add woznet/wozdev
```

Then install the main plugins you want, at user scope:

```text
/plugin install wozdev@wozdev
/plugin install deep-wiki@wozdev
```

Running `/plugin` with no arguments also lists the marketplace's plugins so you can pick from them. Toolset plugins are best turned on per project instead; see [Toolsets](#toolsets).

### VS Code with GitHub Copilot

The `wozdev` plugin also works with GitHub Copilot in VS Code, from this same marketplace; see [its README](plugins/wozdev/README.md#vs-code-with-github-copilot). `home-assistant-skills` loads there too. `deep-wiki` is not tested there, and the language toolsets are for Claude Code only: in VS Code, use the matching language extension instead.

## Toolsets

Turn toolsets on per project, so a project gets only the ones it uses. Each method writes the project's `.claude/settings.json`; commit it, and anyone who clones the project is offered the same plugins.

**With the wozdev plugin installed**, from the project:

```text
/wozdev:toolset python yaml
```

**With only the marketplace added**, run the bundled script from the marketplace clone Claude Code keeps (PowerShell 7 or 5.1). It also installs missing language servers with npm and turns off older plugins that would start a second server for the same language:

```powershell
& "$HOME\.claude\plugins\marketplaces\wozdev\plugins\wozdev\skills\toolset\scripts\Enable-ClaudeToolset.ps1" -Toolset HomeAssistant, TypeScript
```

Add `-Disable` to turn toolsets off, `-SkipInstall` to skip npm, or `-WhatIf` to preview.

**With no script**, declare the marketplace in the project, then install the plugins at project scope. If your user settings already list the marketplace by another source (such as `https://github.com/woznet/wozdev.git`), use that same source in every line, or Claude Code refuses the declaration:

```bash
claude plugin marketplace add woznet/wozdev --scope project
claude plugin install home-assistant-skills --marketplace woznet/wozdev --scope project
claude plugin install yaml-toolset --marketplace woznet/wozdev --scope project
claude plugin install typescript-toolset --marketplace woznet/wozdev --scope project
claude plugin install python-toolset --marketplace woznet/wozdev --scope project
```

Home Assistant is the two lines after the marketplace line together. Run `/reload-plugins` or restart Claude Code afterward so the language servers start.

To try a plugin without installing it, clone the repository and point Claude Code at the plugin's folder:

```bash
git clone https://github.com/woznet/wozdev.git
claude --plugin-dir wozdev/plugins/wozdev
```

## Updating

Claude Code caches each installed plugin by the `version` in its `plugins/<name>/.claude-plugin/plugin.json` and replaces the cached copy only when that version changes. To pick up a release, refresh the marketplace, update the plugin, then restart Claude Code:

```bash
claude plugin marketplace update wozdev
```

```bash
claude plugin update wozdev@wozdev
```

Use another plugin's name in place of `wozdev@wozdev` (such as `deep-wiki@wozdev` or `python-toolset@wozdev`) to update it. Updating a toolset plugin does not update its language server; reinstall that with npm (see the plugin's README).

## Repository Layout

```text
.claude-plugin/marketplace.json   # Marketplace catalogue: one entry per plugin
plugins/
├── wozdev/                       # .claude-plugin/plugin.json, skills/
├── deep-wiki/                    # .claude-plugin/plugin.json, agents/, commands/, skills/
├── typescript-toolset/           # .claude-plugin/plugin.json, .lsp.json, hooks/
├── python-toolset/               # .claude-plugin/plugin.json, .lsp.json, hooks/
└── yaml-toolset/                 # .claude-plugin/plugin.json, .lsp.json, hooks/
.github/                          # Version-bump, sort, description-length, and skill-portability checks (CI, pre-commit hook)
```

`home-assistant-skills` has no folder here: its marketplace entry points at the upstream GitHub repository, pinned to a commit `sha` (CI rejects unpinned external plugins). To pick up upstream changes, move the `sha` to a newer commit.

To add a plugin, create `plugins/<name>/` with its own `.claude-plugin/plugin.json`, then add an entry with `"source": "./plugins/<name>"` to `.claude-plugin/marketplace.json`.

## Contributing

Issues and pull requests are welcome.

Any change under a plugin's `skills/`, `agents/`, `commands/`, or `hooks/` folder must raise `version` in that plugin's `.claude-plugin/plugin.json`. A CI check enforces this on pull requests and pushes to `main`. For the same check before each commit, run `git config core.hooksPath .github/hooks` once after cloning. The hook also keeps `plugins[]` in `.claude-plugin/marketplace.json` sorted by name (it sorts and re-stages the file; needs `jq`), and CI fails on an unsorted marketplace. To sort it by hand, run `.github/scripts/sort-marketplace.sh`. The hook and CI also reject any plugin description longer than 500 characters, in `marketplace.json` or a `plugin.json`, because Claude warns on sync about longer ones; check by hand with `.github/scripts/check-description-length.sh`. They also reject a `wozdev` skill that would not load in VS Code: a `name` that differs from its folder, a description over 1024 characters, or a `${CLAUDE_...}` variable in `SKILL.md` (use `<skill-dir>`); check by hand with `.github/scripts/check-skill-portability.sh`. In an emergency, `git commit --no-verify` bypasses the hook, but CI still checks.

## License

[MIT](LICENSE)
