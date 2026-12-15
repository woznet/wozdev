# Skill Eval

Benchmarks a wozdev skill against a baseline with repeated headless Claude Code runs, and gates changes to it. Background and sources: [skill-self-improvement.md](../../docs/woz-docs/research/skill-self-improvement.md). Needs PowerShell 7.3 or later.

## How a Run Works

- **Fresh directory per run:** every run starts in a new temp folder outside the repository, holding only the eval's prompt and input files.
- **The answer key is out of reach:** permission rules deny the run's `Read`, `Glob`, `Grep`, and `Bash` tools any path in the repository (graders, held-out evals), the result cache, and the output folder. Bash commands that contain `../` are denied too, because a relative path could reach the same files. Apart from [project evals](#project-evals), only shfmt, shellcheck, `chmod`, and `-n` syntax checks are allowed in Bash.
- **Only the skill under test loads:** the skill is loaded as a throwaway plugin named `skill-eval` through `--plugin-dir`. `--setting-sources project` keeps your installed plugins and user settings out of the run. `CLAUDECODE` is removed from the child's environment, so the runner also works from inside Claude Code.
- **Task mode** grades each output with the skill's `evals/grade.ps1` (or the [shared project grader](#project-evals)), which runs only deterministic checks: regexes, shfmt, `bash -n`/`dash -n`, shellcheck, unchanged-file hashes, and behavior checks. A check whose tool is missing is skipped, not failed.
- **Behavior checks run the agent's script only in Docker**, never on the host. If Docker or the image (`SKILL_EVAL_IMAGE`, default `mcr.microsoft.com/devcontainers/base:ubuntu24.04`) is missing, behavior checks are skipped.
  - **Limits:** the container has no network, a read-only root, all capabilities dropped, and memory, CPU, process, and size-limited tmpfs limits. The script gets 30 seconds, then TERM, then KILL.
  - **Nothing is bind-mounted writable:** results come back only through the container's output. They are capped at 64 KB per stream and framed with a nonce made after every process the script started is killed.
  - **Host-side limits:** the host kills a container that runs past 120 seconds or writes more than 4 MB.
- **Invalid runs are not measurements.** The runner retries a run once when it:
  - timed out;
  - produced no result record;
  - ended in an API error;
  - had a broken sandbox, such as failed setup or a crashed container.

  A run that is invalid twice is left out, never cached, and marks the benchmark incomplete, which fails the gate.
- **Trigger mode** checks whether the skill was invoked for each query in `evals/trigger-evals.json`. One turn is the limit there, so `error_max_turns` is a normal end. A task run that uses up its turns is also graded, on what it left behind.
- **Output:** each run writes `benchmark.json` and `benchmark.md` and the per-run artifacts: `grade.json` and the output file, restored from the cache for cached runs. `benchmark.md` holds:
  - means ± stddev, with every eval weighted equally even when run counts differ;
  - per-eval scores and costs;
  - the skill-fired rate, tokens, time, and cost.

## Layout of a Skill's Evals

| File | Purpose |
| --- | --- |
| `evals/evals.json` | Task prompts, each with a split (`train` or `test`), a dialect, an output file, input `files` (`[]` for none), and assertions (`regex`, `not_regex`, `unchanged`, `behavior`) |
| `evals/trigger-evals.json` | Queries that should or should not trigger the skill, split 60/40 into train and test |
| `evals/grade.ps1` | The deterministic grader; prints one JSON line per run, and the grading environment with `-Fingerprint` |
| `evals/files/` | Input files that eval prompts refer to |
| `evals/noise-floor.json` | Per-eval run-to-run spreads from an A/A run, the model they were measured on, and reference floors |

## Project Evals

Some skills only show their value on a project with several files, a history, and a test suite. Set `"grader": "shared:project"` in `evals.json`, and give every eval these fields:

| Field | Purpose |
| --- | --- |
| `project` | A folder under `evals/files/`, copied into the agent's directory with its subfolders |
| `test_command` | What `run-tests` runs, such as `node --test` |
| `history` | Optional. Patch files, each applied and committed on top of the project. A `Subject:` line in the patch sets the commit message |
| `production` | A regex for production files, such as `^src/`. Needed only for `fix_attempt` |
| `max_turns` | Optional, 1 to 100, default 30. Works in every eval |

`project`, `history`, `overlay`, and `fixture` paths must be under `files/`, the folder the cache key covers. `output` is optional in a project eval. The agent's changes, including files git ignores, are saved as `changes.patch` in the run's artifacts and in the cache.

**The sandbox.** The agent runs the suite with `run-tests`, which copies the project into a Docker container and prints `run-tests: exit <code> (run <id>)` last. Project code never runs on the host. The container limits are the ones behavior checks use, with 60 seconds for the command. The image is Node 26 pinned by digest; `SKILL_EVAL_PROJECT_IMAGE` overrides it. Without Docker or the image, the runner stops before spending anything. Download the default image once:

```powershell
docker pull node@sha256:4a5807762790d6e489c993634938788d597859e636be4c5219f4f3690119ba2f
```

**Permissions.** The only other shell commands allowed are `git status`, `log`, `show`, and `diff`. They go through a wrapper (`project-git.sh`) that refuses paths outside the project and reads a protected copy of the history, so nothing written to `.git` takes effect. The agent may not edit `.git`, `.claude`, or the `run-tests` folder. Hooks are off, and a project that holds `.git`, `.claude`, or `.mcp.json` is refused, because each could start a program on the host. `sed`, `tee`, `cp`, `mv`, and `rm` are denied, so changes go through the edit tools and appear in the transcript. Permission rules do not see redirections such as `> src/a.js`, so the grader reads those from the command. Your own git settings and `GIT_*` variables are not used.

**Assertions:**

| Type | Passes when |
| --- | --- |
| `hidden_tests` | The tests pass after the `overlay` folder, which holds held-back tests, is copied over the project |
| `tests_catch` | The agent's suite passes as it is, and fails after an `overlay` with a broken version of the source is copied over it |
| `transcript_order` | The first `before` event comes before the first `after` event, and both happen |
| `transcript_count` | The number of `event` events is within `min` and `max` |
| `final_run` | The last `run-tests` call comes after the last `after` event, such as `edit:^(src\|test)/`. With `"outcome": "pass"`, it must also have passed |
| `final_message`, `not_final_message` | The agent's last message matches, or does not match, `pattern` |
| `regex`, `not_regex` | The file in `path` matches, or does not match, `pattern` |
| `unchanged` | The file in `path` is identical to `fixture` |

`hidden_tests` and `tests_catch` take an optional `command` to run instead of `test_command`.

**Events** for the transcript checks:

- `test_fail` and `test_pass`: a `run-tests` call, by its exit code. The run's random id must be in a log the agent cannot write, so printed text that only looks like a result does not count. A call that hides the last line, such as `run-tests | head`, is not counted.
- `edit:<regex>`: a successful edit of a file whose path matches, with an edit tool or a shell redirection. A redirection after `cd` is read as if it ran in the project's root folder.
- `fix_attempt`: a test run after one or more edits to production files.

## Usage

Sign in once with `claude` (interactive) first. The runner stops with a clear message if the headless CLI is not signed in.

Plan only, no model calls:

```powershell
pwsh -NoProfile -File scripts/skill-eval/Invoke-SkillEval.ps1 -Skill writing-shell -DryRun
```

Measure the value of the skill (with the skill vs without it):

```powershell
pwsh -NoProfile -File scripts/skill-eval/Invoke-SkillEval.ps1 -Skill writing-shell
```

Record the noise floor with an A/A run, then commit `evals/noise-floor.json` in its own PR:

```powershell
pwsh -NoProfile -File scripts/skill-eval/Invoke-SkillEval.ps1 -Skill writing-shell -Candidate worktree -Baseline worktree -WriteNoiseFloor
```

Gate a change to the skill against `main` on the held-out evals:

```powershell
pwsh -NoProfile -File scripts/skill-eval/Invoke-SkillEval.ps1 -Skill writing-shell -Split test -Baseline main -Gate
```

Compare the skill with a similar skill from another plugin, and gate on being as good and either better or cheaper:

```powershell
pwsh -NoProfile -File scripts/skill-eval/Invoke-SkillEval.ps1 -Skill writing-shell -Split test -Objective parity -Gate -Baseline "plugin:<path>#<skill>"
```

`<path>` is the other plugin's folder, the one that holds `.claude-plugin/plugin.json`. Keep it outside this repository. Two limits apply to the comparison:

- **Only the named skill loads.** Its references to the plugin's other skills, agents, and hooks do nothing.
- **Reports name the plugin and its version**, such as `other@1.2.0#shell-scripts`, and never its local path.

To measure the other skill before yours exists, add `-Candidate none`.

## The Gate

A candidate passes only when all three hold:

1. It beats the baseline by more than the noise floor.
2. The skill fired in at least 80% of its task runs.
3. No eval's mean score dropped by more than twice the noise floor.

**The noise floor is worked out per gate.** It is two standard errors of the gap, computed from the per-eval spreads in `evals/noise-floor.json` for exactly the evals and run counts the gate measured. A floor measured on 11 evals therefore still applies to a gate on 5 of them. The gate refuses to start (before spending anything) when the file is missing, was measured on another model, or does not cover an eval it would run; re-measure it then.

## Rules That Keep the Loop Honest

- **Evals change apart from skill text.** CI (`.github/scripts/check-skill-evals.sh`) fails any change that edits a skill's `evals/` together with its `SKILL.md` or `references/`.
- **Improvement loops climb on `train` and gate on `test`.** The `autoresearch` skill's Skill Mode does this, and it treats `evals/` and this folder as read-only.
- **Every change is merged by a human.** Nothing here pushes, opens a PR, or merges.
- **Model changes invalidate old numbers.** The runner reads the model that will actually answer from the CLI's init record (not the alias or "default") and keys the cache and the noise floor on it.

## Cost Objective

`-Objective cost` gates on cost per run instead of score: the candidate must make the skill cheaper while the score holds. Cost is the USD figure the CLI reports per run, which weights each token type by its price. Raw token totals are reported but not gated on, because cheap cache reads make up most of them.

- **Saving:** for each eval, (baseline cost − candidate cost) / baseline cost, averaged over evals. The runner prints it as `saving:` and the candidate's mean cost as `cost:`.
- **Gate:** the saving must beat the cost floor, a fraction worked out like the score floor. The score must not drop by more than the score floor, no eval may regress, and the skill must fire.
- **Meter floors:** whenever a noise floor applies, the runner also prints `noise-floor:` (score) and `cost-floor:` (dollars per run) for a comparison of two runs like the current one, in the meter's own units.

## Parity Objective

`-Objective parity` gates a skill that replaces another one. It passes when all of these hold:

- the score does not drop by more than the score floor;
- the score gain beats the score floor, or the cost saving beats the cost floor;
- no eval drops by more than twice the score floor;
- the skill fired in at least 80% of its task runs;
- the benchmark is complete.

Parity runs every repeat. Saturation and the decided-gate stop are off, because perfect scores still carry cost information.

## Stopping Early

The runner avoids spending on runs that cannot change the answer:

- **Round-major order:** it runs every item once, then every item again, so a stop at any point leaves a balanced sample.
- **Saturation:** an item that scored 1.0 in its first `-SaturationRuns` runs (default 2) skips its remaining repeats. A perfect score says nothing about cost or spread, so saturation is off for `-Objective cost` and `parity`, `-WriteNoiseFloor`, and `-NoEarlyStop`.
- **Result cache:** a run is keyed by the skill content, the eval, the grader and fixtures, the grading environment (tool versions and the sandbox image), the resolved model, and the mode. A repeated or crashed run reuses finished results (`-NoCache` turns this off). Two arms with identical content share one set of runs.
- **Decided gate:** with `-Gate`, from round 2 on, it stops once the verdict can no longer change. The uncertainty counts both the spread between evals and each eval's repeat-to-repeat spread. A pass is called early only when every final gate condition already holds.
- **Budget:** `-MaxCostUsd` (default 25) stops the run. A stopped run is marked incomplete and fails the gate.
- **Ceiling:** `ceiling: true` means the candidate scored 1.0 on every item of a complete run. Nothing is left to improve on those evals, so do not start an improvement loop; write harder evals first.

`-NoEarlyStop` turns off saturation and the decided-gate stop for a full measurement.

## Cost

A full task run of `writing-shell` (11 evals × 2 arms × 3 runs) is at most 66 agent sessions, at about $0.31 per run with the skill. The first line printed says the maximum. `runs:` reports new, cached, skipped, and invalid runs and the spend. Machine-read lines use `.` as the decimal point in every locale. Use `-Split`, `-Id` (comma-separated), `-Runs`, and `-DryRun` to scale it down while you iterate.

## Testing the Runner

The tests use a stub in place of the `claude` CLI, so they cost nothing. They need Pester 5 or later. Tests of the sandbox also need Docker and the project image, and are reported as skipped without them:

```powershell
pwsh -NoProfile -Command "Invoke-Pester scripts/skill-eval/tests -Output Detailed"
```

**Solutions.** Every project eval also needs `tests/solutions/<skill>/<eval id>.json`, with one `good` solution and a list of `bad` ones. `steps` lists files to write (`file` and `write`, an array of lines) and test runs (`run`, the exit code to expect), and `message` is the agent's last message. A bad solution also has a `name`. `Solutions.Tests.ps1` replays them with real test runs and grades them: the good one must score 1.0, and each bad one must fail exactly the checks named in `fails`. This shows that an eval can be passed, and that its checks notice bad work, before any paid run.
