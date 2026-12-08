# Skill Eval

Benchmarks a wozdev skill against a baseline with repeated headless Claude Code runs, and gates changes to it. Background and sources: [skill-self-improvement.md](../../docs/woz-docs/research/skill-self-improvement.md).

## How a Run Works

- **Fresh directory per run:** every run starts in a new temp folder outside the repository, holding only the eval's prompt and input files. Graders and expected results never enter it.
- **Only the skill under test loads:** the skill is loaded as a throwaway plugin named `skill-eval` through `--plugin-dir`. `--setting-sources project` keeps your installed plugins and user settings out of the run.
- **Task mode** grades each output with the skill's `evals/grade.ps1`, which runs only deterministic checks: regexes, shfmt, `bash -n`/`dash -n`, shellcheck, unchanged-file hashes, and behavior checks. A check whose tool is missing is skipped, not failed.
- **Behavior checks run the agent's script only in Docker:** a container with no network, a read-only root, all capabilities dropped, and memory, CPU, process, and 30-second time limits. If Docker or the image (`SKILL_EVAL_IMAGE`, default `mcr.microsoft.com/devcontainers/base:ubuntu24.04`) is missing, behavior checks are skipped. The script never runs on the host.
- **Trigger mode** checks whether the skill was invoked for each query in `evals/trigger-evals.json`.
- **Output:** each run writes `benchmark.json` and `benchmark.md` (mean ± stddev, per-eval scores, skill-fired rate, tokens, time, cost) and the per-run artifacts. The last line printed is `score: <candidate mean>`.

## Layout of a Skill's Evals

| File | Purpose |
| --- | --- |
| `evals/evals.json` | Task prompts, each with a split (`train` or `test`), a dialect, an output file, and assertions (`regex`, `not_regex`, `unchanged`, `behavior`) |
| `evals/trigger-evals.json` | Queries that should or should not trigger the skill, split 60/40 into train and test |
| `evals/grade.ps1` | The deterministic grader; prints one JSON line per run |
| `evals/files/` | Input files that eval prompts refer to |
| `evals/noise-floor.json` | Written by an A/A run; read by the gate |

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

## The Gate

A candidate passes only when all three hold:

1. It beats the baseline by more than the noise floor.
2. The skill fired in at least 80% of its task runs.
3. No eval's mean score dropped by more than twice the noise floor.

Without a recorded noise floor, the gate uses 0.05.

## Rules That Keep the Loop Honest

- **Evals change apart from skill text.** CI (`.github/scripts/check-skill-evals.sh`) fails any change that edits a skill's `evals/` together with its `SKILL.md` or `references/`.
- **Improvement loops climb on `train` and gate on `test`.** The `autoresearch` skill's Skill Mode does this, and it treats `evals/` and this folder as read-only.
- **Every change is merged by a human.** Nothing here pushes, opens a PR, or merges.
- **Model changes invalidate old numbers.** Re-run the noise floor and baselines when the model changes.

## Cost Objective

`-Objective cost` gates on cost per run instead of score: the candidate must make the skill cheaper while the score holds. Cost is the USD figure the CLI reports per run, which weights each token type by its price. Raw token totals are reported but not gated on, because cheap cache reads make up most of them.

- **Saving:** for each eval, (baseline cost − candidate cost) / baseline cost, averaged over evals. The runner prints it as `saving:` and the candidate's mean cost as `cost:`.
- **Gate:** the saving must beat `cost_delta` from `evals/noise-floor.json`. The score must not drop by more than `score_delta`, no eval may regress, and the skill must fire.
- **Noise floor:** `-WriteNoiseFloor` records `cost_delta` next to `score_delta`. An earlier A/A run can be rerun from cache at no cost to add it.
- **Report:** `benchmark.md` adds cost per run per arm and per eval, and output tokens for runs recorded after the token breakdown was added.

## Stopping Early

The runner avoids spending on runs that cannot change the answer:

- **Round-major order:** it runs every item once, then every item again, so a stop at any point leaves a balanced sample.
- **Saturation:** an item that scored 1.0 in its first `-SaturationRuns` runs (default 2) skips its remaining repeats.
- **Result cache:** a run is keyed by the skill content, the eval, the grader and fixtures, the model, and the mode. A repeated or crashed run reuses finished results (`-NoCache` turns this off). Two arms with identical content share one set of runs.
- **Decided gate:** with `-Gate`, from round 2 on, it stops once the gap is more than two standard errors from the noise floor in either direction.
- **Budget:** `-MaxCostUsd` (default 25) stops the run. A stopped run is marked incomplete and fails the gate.
- **Ceiling:** `ceiling: true` means the candidate scored 1.0 on every item of a complete run. Nothing is left to improve on those evals, so do not start an improvement loop; write harder evals first.

`-NoEarlyStop` turns off saturation and the decided-gate stop for a full measurement.

## Cost

A full task run of `writing-shell` (11 evals × 2 arms × 3 runs) is at most 66 agent sessions; the pilot averaged about $0.28 per run with the skill. The first line printed says the maximum, and `runs:` reports new, cached, and skipped runs and the spend. Use `-Split`, `-Id` (comma-separated), `-Runs`, and `-DryRun` to scale it down while you iterate.
