# WozDev

Woz's AI development toolkit for Claude Code and GitHub Copilot in VS Code: skills, and in time agents and hooks, that make the agent write and check work to a consistent house style.

## What It Does

Each skill loads automatically when Claude works on the kind of file or task it covers. Every skill carries its own rules, references, and a checker or meter, so the result is measured rather than eyeballed.

## Skills

| Skill                | Triggers on                                                                                                     | Validates with                                                                      |
| -------------------- | --------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| `writing-markdown`   | Writing or fixing READMEs, docs, changelogs, or any `.md` / `.markdown` file                                    | `rumdl check --no-cache --fix`                                                      |
| `writing-powershell` | Any PowerShell work - `.ps1` / `.psm1` / `.psd1` files, one-liners, Pester, Windows and M365 admin              | `scripts/Test-PowerShellStyle.ps1` (PSScriptAnalyzer plus custom `Measure-*` rules) |
| `writing-shell`      | Any bash or POSIX sh work - `.sh` / `.bash` files, shebang scripts, install scripts, CI and Docker shell steps   | `shfmt -d -i 4 -ci -bn`, plus `shellcheck -x` when installed                         |
| `optimize-prompt`    | Writing, tightening, or restructuring prompts - system prompts, agent briefs, `SKILL.md`, `CLAUDE.md`, templates | `scripts/Measure-Prompt.ps1` or `scripts/measure-prompt.sh` (estimated tokens before/after, filler and emphasis) |
| `orchestrate-subagents` | Planning or running a large task as batches of sub-agent work; writes `docs/woz-docs/spec-dev/<slug>/PLAN.md` (and `EXECUTE.md` in plan-only mode) | `scripts/Test-OrchestrationPlan.ps1` or `scripts/test-orchestration-plan.sh` (sections, batch fields, dependency cycles, write-key conflicts) |
| `write-build-doc` | Turning rough notes, requirements, or implementation options into a build doc for a coding agent; writes `docs/woz-docs/spec-dev/<slug>/BUILD.md` | `rumdl check --no-cache` (via `writing-markdown`) |
| `write-spec` | Turning rough notes or a feature or skill idea into a PRD and technical spec, asking only blocking questions; writes `docs/woz-docs/spec-dev/<slug>/PRD.md` and `SPEC.md` | `rumdl check --no-cache` (via `writing-markdown`) |
| `autoresearch` | Optimizing, tuning, or hill-climbing code against a measurable metric in an autonomous loop; works on an `autoresearch/<slug>-<date>` branch and keeps state in `docs/woz-docs/autoresearch/<slug>/` | `scripts/Invoke-Experiment.ps1` or `scripts/invoke-experiment.sh` (repeated runs with a timeout; median, spread, and pass/fail as JSON) |
| `toolset` (Claude Code only) | Enabling or disabling the Home Assistant, TypeScript, Python, or YAML toolset for a project (`/wozdev:toolset python yaml`); writes the project's `.claude/settings.json` and installs missing language servers | `scripts/Enable-ClaudeToolset.ps1` reports each toolset's plugins and language-server status |

Inside Claude Code the skills are namespaced as `wozdev:writing-markdown`, `wozdev:writing-powershell`, `wozdev:writing-shell`, `wozdev:optimize-prompt`, `wozdev:orchestrate-subagents`, `wozdev:write-build-doc`, `wozdev:write-spec`, `wozdev:autoresearch`, and `wozdev:toolset`.

## Installation

The plugin ships in the [woznet/wozdev](https://github.com/woznet/wozdev) marketplace. In Claude Code, add the marketplace, then install the plugin:

```text
/plugin marketplace add woznet/wozdev
/plugin install wozdev@wozdev
```

To try the plugin without installing it, clone the repository and point Claude Code at it:

```bash
git clone https://github.com/woznet/wozdev.git
claude --plugin-dir wozdev/plugins/wozdev
```

### VS Code with GitHub Copilot

VS Code reads this plugin's Claude format directly, so there is no separate version to install. Plugin support there is still changing; see [Agent plugins in VS Code](https://code.visualstudio.com/docs/agent-customization/agent-plugins) for the current steps.

1. Make sure `chat.plugins.enabled` is on, and add the marketplace to your user `settings.json`:

   ```json
   {
     "chat.plugins.enabled": true,
     "chat.plugins.marketplaces": ["woznet/wozdev"]
   }
   ```

2. Install `wozdev` from the agent plugins list in the Extensions view (search for `@agentPlugins`).
3. In chat, ask for the work as usual, or type `/` and pick a skill.

Every skill works there except `toolset`, which manages Claude Code plugins and stops when another agent runs it. Use the Python, TypeScript, or YAML extension for VS Code instead. To update, run **Chat: Update Plugins** from the Command Palette.

The Claude Code extension for VS Code uses Claude Code's own plugins, so follow the Claude Code steps above for it.

## Prerequisites

- **rumdl** for the Markdown skill. If it is missing, the skill installs the GitHub release binary on 64-bit Windows or Linux with its bundled `Install-Rumdl.ps1` or `install-rumdl.sh`.
- **shfmt** for the shell skill, plus **ShellCheck** if it is installed (optional). If shfmt is missing, the skill installs the GitHub release binary on Windows or Linux, without admin or root, with its bundled `Install-Shfmt.ps1` or `install-shfmt.sh`.
- **PowerShell 7 (`pwsh`)** and the **PSScriptAnalyzer** module for the PowerShell checker. The skill's `references/installing-powershell.md` covers bootstrapping both, plus Pester.
- **PowerShell 7 (`pwsh`), Windows PowerShell 5.1, or bash with GNU grep and awk** for the prompt meter. It needs no modules; the bash version covers hosts without PowerShell.
- **PowerShell 7 (`pwsh`), Windows PowerShell 5.1, or bash with awk** for the plan checker. It needs no modules.
- **git** plus **PowerShell 7 (`pwsh`), Windows PowerShell 5.1, or bash with GNU coreutils (`timeout`) and awk** for the autoresearch meter. The PowerShell meter runs the metric command in PowerShell; the bash meter runs it with `bash -c`.
- **PowerShell 7 (`pwsh`) or Windows PowerShell 5.1, the `claude` CLI, and npm** for the toolset switcher. npm is needed only to install missing language servers.

## Usage

Once installed, ask Claude to work with Markdown, PowerShell, shell scripts, prompts, multi-agent plans, build docs, specs, or metric-driven optimization as usual - for example "write a README for this module", "write a function that exports disabled AD users to CSV", "write a bash script that rotates these logs", "tighten this system prompt", "plan this migration as sub-agent batches, but don't run anything yet", "turn these notes into a build doc", "write a PRD and spec for this feature idea", or "make the parser benchmark faster - try ideas in a loop and keep only what measurably helps." The right skill loads on its own, and Claude runs its checker before handing the file back. To call a skill directly, type its name as a slash command, such as `/wozdev:optimize-prompt`.

## Updating

Claude Code caches each installed plugin by the `version` in `plugins/wozdev/.claude-plugin/plugin.json` and replaces the cached copy only when that version changes, so every release bumps it. To pick up a release, refresh the marketplace, update the plugin, then restart Claude Code:

```bash
claude plugin marketplace update wozdev
```

```bash
claude plugin update wozdev@wozdev
```

If the update reports that wozdev is already at the latest version, the release did not change `version`, and the cached copy stays as it was.

## Contributing

The skills are developed in a separate workspace and synced into this repository, which bumps the patch number of `version` in `plugins/wozdev/.claude-plugin/plugin.json` on each release. Issues and pull requests are welcome; accepted changes are ported back to the source so the next sync keeps them.

Any change under `plugins/wozdev/skills/` must raise `version` in `plugins/wozdev/.claude-plugin/plugin.json`. A CI check enforces this on pull requests and pushes to `main`. For the same check before each commit, run `git config core.hooksPath .github/hooks` once after cloning. In an emergency, `git commit --no-verify` bypasses the hook, but CI still checks.

## License

[MIT](../../LICENSE)
