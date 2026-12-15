---
name: autoresearch
description: 'Runs an autonomous, measured experiment loop that improves one number in a codebase - runtime, memory, bundle or binary size, build time, benchmark score, test pass count - by editing in-scope files, measuring each change several times against a noise floor, keeping only real wins on a dedicated git branch, and resetting the rest. Use when asked to optimize, tune, or hill-climb code against a measurable metric, run experiments automatically, or try ideas in a loop until the number improves. Not for one-off bug fixes, code review, refactors with no metric, or changes whose success cannot be measured by a command.'
---

# Autoresearch

Improve one measurable number by running many small, reversible experiments: edit, commit, measure several times, keep the change only if it beats the best result by more than the noise, otherwise reset to the best commit. Adapted from the [autoresearch skill in github/awesome-copilot](https://github.com/github/awesome-copilot/blob/main/skills/autoresearch/SKILL.md) (MIT), itself after [Karpathy's autoresearch](https://github.com/karpathy/autoresearch).

**Core rule:** a change is kept only when the meter proves it. One run proves nothing; a win smaller than the noise floor is noise.

## Phase 1: Setup (interactive)

When the user asks to continue an earlier run, or `docs/woz-docs/autoresearch/` already holds a `SETUP.md` for this goal, skip the questions: confirm the run with the user and go to Phase 2, which resumes it.

Ask the questions in `references/setup-and-loop.md`, one block at a time, and collect the answers in the `SETUP.md` table from that file. Keep the table in the conversation for now: nothing is written to the repository until Phase 2 has checked the working tree. You need: goal, metric command, metric pattern, direction, minimum gain, in-scope paths, out-of-scope paths, guard command (optional), constraints, and budget (experiments, wall-clock, or both).

Hold these lines regardless of the answers:

- **The meter is out of scope.** The measurement harness is read-only: the metric command, the benchmark and test files, their fixtures and input data, and the guard. The implementation they exercise is what the loop improves, so it stays in scope even though the benchmark runs it. An experiment that touches the harness is discarded: improving the measurement instead of the code is the failure this rule prevents.
- **No new dependencies or environment changes** unless the user approves them now.
- **Approvals happen now, once.** Tell the user the loop will repeatedly run the metric command, the guard, `git add`, `git commit`, and `git reset --hard` on the experiment branch, and ask them to allow those (or run in a permission mode that does). After the user confirms the setup table, do not stop to ask again until a stop condition fires.

Show the filled table and wait for an explicit yes.

## Phase 2: Preconditions, Branch, Baseline

1. **Check the repository.** `git rev-parse --is-inside-work-tree` must succeed, `git symbolic-ref -q HEAD` must name a branch (not detached), and `git status --porcelain` must be empty. If the tree is dirty, stop and ask the user to commit or stash; never stash, reset, or clean their work yourself.
2. **Resume or start.** Pick a slug (kebab-case, 2-4 words, such as `parser-speed`). The state folder is `docs/woz-docs/autoresearch/<slug>/` and the branch is `autoresearch/<slug>-<yyyymmdd>`. If that state folder exists and the exact branch its `SETUP.md` records under Experiment branch still exists, offer to resume: check out that branch (never another `autoresearch/<slug>-*` branch, which belongs to a different run), read `SETUP.md`, `NOTES.md`, and the last 10 rows of `results.tsv`, and take the best commit (the last `keep` row, or the baseline) from the TSV. Otherwise this is a new run, and it never writes into an earlier run's state: when the state folder already exists (its branch deleted, or the user declined to resume), use the next free slug (`<slug>-2`, `-3`). Check the branch name with `git rev-parse --verify --quiet refs/heads/<branch>` and append `-2`, `-3` while it is taken, then create it from the current branch with `git switch -c`.
3. **Keep state out of git** (new run only; a resumed run keeps its files and skips to the recheck below). Append `docs/woz-docs/autoresearch/` to the exclude file that `git rev-parse --git-path info/exclude` names (in a linked worktree or submodule `.git` is a file, so never assume `.git/info/exclude`) if it is not there, before creating anything in that folder. Excluded files survive `git reset --hard`, so the log outlives every discard. Write `SETUP.md` (with the start branch and commit), `NOTES.md`, and `results.tsv` (header from the reference file).
4. **Measure the baseline** with the meter (next section), at least 5 runs, and run the guard once if one is set. The baseline's `spread` is the **noise floor**; the per-run timeout is 2x the slowest baseline run, rounded up to whole seconds, at least 30 and at most 86400 (the meters take whole seconds in that range). Then check, and stop and tell the user on the first that fails:
   - The baseline failed, or the guard fails on unmodified code.
   - The noise floor is both over 20% of the median and larger than the minimum gain: the metric is too unstable to optimize against until it is fixed (more runs, a quieter machine, a longer benchmark).
   - `git status --porcelain` is not clean: files the metric command or guard left behind (build output, benchmark artifacts) would make every experiment look out of scope, so ask the user to ignore them (`.gitignore` or the exclude file).

   Only when all pass, write the noise floor and timeout into `SETUP.md` and append experiment `0`, status `baseline`, with the current commit as best. A setup that stopped therefore has no `baseline` row, and a later resume repeats this step instead of starting the loop without a valid baseline.
5. **Resumed run instead of steps 3-4:** never rewrite `SETUP.md`, `NOTES.md`, or `results.tsv`.
   - **Unfinished setup:** when the TSV has no `baseline` row (the first baseline was interrupted or failed), switch the branch to the start commit `SETUP.md` records only if every commit after it is a recorded experiment (next point), then run step 4 there, filling the empty fields of `SETUP.md` and appending the baseline row.
   - **Where `HEAD` is:** `git log --format=%H <best>..HEAD` lists the commits after the best. Each must be an experiment commit of this run: its SHA is in the TSV, or its subject starts with `experiment <n>:` and it is the in-progress experiment an interruption left behind. Any other commit, or a `HEAD` that does not descend from the best, is someone else's work: stop and ask the user, and never reset it away. When all of them are this run's, reset to the best with the branch check from Phase 3 step 7.
   - Re-measure the best commit and append a `recheck` row numbered after the last row. Keep the noise floor and timeout from `SETUP.md`; if the recheck drifts by more than 3x the noise floor, stop and ask the user.
6. Report the baseline (or recheck) median, the noise floor, and the threshold (below), and start the loop, numbering experiments after the last TSV row.

## The Meter

Use the bundled runner, never a hand-rolled loop. It runs the command N times with a timeout, writes all output to the log, and prints one JSON object. Its exit code is 0 when every run succeeded and produced the metric, 1 otherwise, 2 for bad arguments. The PowerShell meter runs the command in PowerShell and the bash meter runs it with `bash -c`: pick the one whose shell the command is written for, and use the same one for the whole run.

```bash
pwsh -NoProfile -File <skill-dir>/scripts/Invoke-Experiment.ps1 -Command '<metric command>' -Pattern '<pattern>' -Runs 5 -TimeoutSeconds 120 -LogPath docs/woz-docs/autoresearch/<slug>/run.log -AsJson
bash <skill-dir>/scripts/invoke-experiment.sh --command '<metric command>' --pattern '<pattern>' --runs 5 --timeout 120 --log docs/woz-docs/autoresearch/<slug>/run.log
```

- **Metric:** the last number inside the last match of the pattern in a run's stdout, or in its stderr when stdout has no match, so `'mean: [0-9.]+'` reads `12.5` from `mean: 12.5 ms`. Patterns are .NET regex in PowerShell and POSIX ERE in bash, both matched line by line (`^` and `$` anchor to a line); keep them to literal text, character classes, anchors, and `+`/`*` so both agree.
- **Guard mode:** `-Guard` / `--guard` with no pattern runs a pass/fail command (usually the tests), 1 run by default; exit 0 means every run exited 0. Log it to `docs/woz-docs/autoresearch/<slug>/guard.log`: every log stays in the excluded state folder, never in the working tree.
- Fields: `values`, `median`, `min`, `max`, `spread` (max - min), `relativeSpread`, `seconds`, `failures`, `timedOut`, `exitCodes`.
- A run that could take minutes goes in the background with the host's background-command option; wait for its completion notice instead of polling.
- On failure read only the tail of `run.log` (last 50 lines), never the whole file.
- A timed-out run is stopped with its whole process tree. A process the command detached from it (`start /b`, `nohup ... &`) is outside that tree and can outlive the run, and one that keeps the output open loses the run's output (the log says so). Make the metric command run in the foreground and turn off build servers and daemons (`dotnet build --disable-build-servers`, `-nodeReuse:false`, `gradle --no-daemon`).

## Phase 3: The Loop

**Threshold** = max(minimum gain, noise floor). Convert a percentage minimum gain to an absolute value against the current best. **Improvement** = best - median when lower is better, median - best when higher is better.

For each experiment:

1. **Think.** Read `NOTES.md` and the last 10 TSV rows, not the whole history. Pick one hypothesis using the strategy order in the reference file. Write it in one line.
2. **Edit** in-scope files only. Keep the change small enough to explain in one line.
3. **Scope check.** `git status --porcelain`. If any path outside the in-scope list changed (the meter included), the experiment is void: delete any new file it created, reset as in step 7 (nothing is committed yet, so this only drops the edits), log `out-of-scope`, and go to step 9.
4. **Commit.** `git add -A -- <in-scope paths>` then `git commit -m "experiment <n>: <hypothesis>"`. Never `--amend`, never `--no-verify`.
5. **Measure** with the meter: the same number of runs as the baseline and the per-run timeout recorded in `SETUP.md` (not the timeout the baseline itself ran with). With a wall-clock budget, check it before every meter or guard call (the baseline's too). When the remaining time is less than one second per run of that call, do not start it; otherwise lower its timeout to the remaining time divided by its runs, rounded down. When the budget ends an experiment this way (a call skipped, or a run cut short), the experiment is unverified: discard it as in step 7 (branch check, `git reset --hard <best>`, clean-tree check), log status `budget`, and stop. The branch then holds only verified keeps, which is what Phase 4 offers to merge. At the baseline, stop without writing the `baseline` row.
   - Exit 1 with `timedOut` above 0, or with a metric missing while every exit code is 0 (the change altered the output): status `crash`, no fix attempts.
   - Exit 1 otherwise (a nonzero exit code, no timeout): read the log tail. Fix only a typo, import, or syntax-level error the change introduced, as a new commit, at most 2 tries. Still failing: status `crash`.
   - Improvement at or below the threshold: status `discard`.
   - Improvement above the threshold but under 1.5x the threshold: run the meter again and judge the median of both calls' `values` together. This keeps lucky draws out.
6. **Guard.** If the metric passed and a guard is set, run the guard. Failure: status `guard-fail`.
7. **Decide.** First run `git status --porcelain`: if the metric command, guard, or a commit hook changed tracked files or left new ones, the measurement was of a tree that is not `HEAD`, so stop the loop and report the paths instead of keeping it. Pass: status `keep`, best = `HEAD`, best value = this median. Anything else: confirm `git branch --show-current` is the `autoresearch/` branch, then `git reset --hard <best>`. If `git status --porcelain` is not clean afterwards (build output the command left behind), stop the loop and tell the user; do not `git clean` on your own.
8. **Log.** Append the TSV row, and one line to `NOTES.md` under Tried: what, result, and what it taught. Every 10 experiments, rewrite the Learned section of `NOTES.md` in five lines or fewer and re-measure the best commit; if its median drifted by more than the noise floor, record the new best value and say so in `NOTES.md`.
9. **Stop check**, then continue at step 1 without asking.

Stop when the first of these happens:

- The experiment budget or wall-clock budget is reached.
- **Plateau:** 5 non-keeps in a row triggers one deliberate change of direction (see the strategy list); 8 more non-keeps after that ends the run.
- The working tree is not clean after a reset, or a re-measure of the best commit drifts by more than 3x the noise floor (the machine or the meter changed; ask the user before continuing).
- The user interrupts.

For a run longer than one session, end each session at a stop point with the state files current; `/loop` with this skill and the slug resumes it through step 2.

## Phase 4: Report

1. The TSV as a table, and counts by status.
2. Baseline median vs final best median, with the change in percent and the noise floor beside it.
3. `git log --oneline <start-commit>..<best>` for the kept experiments, and the three that moved the metric most.
4. Leave the branch as it is. Do not merge, push, or delete it. Offer the commands: `git switch <original-branch>` then `git merge --squash <autoresearch-branch>` to take the result, or `git branch -D <autoresearch-branch>` to drop it.
5. Next ideas that were too large or risky for the loop.

## Skill Mode: Improving a Skill

Use skill mode when the thing to improve is a wozdev skill (`plugins/<plugin>/skills/<name>/SKILL.md`) that has an `evals/` folder, and the repository has `scripts/skill-eval/Invoke-SkillEval.ps1`. It is the same loop with these fixed answers and overrides, so a change to skill text is held to the same proof as a change to code:

- **Metric:** `pwsh -NoProfile -File scripts/skill-eval/Invoke-SkillEval.ps1 -Skill <name> -Split train -Runs 3 -Baseline skip`, with pattern `score: [0-9.]+`, higher is better. The runner repeats the runs itself, so use 1 meter run, not 5: its result cache would make further meter runs identical, not independent. The noise floor is the `noise-floor:` value the baseline meter prints, worked out from `evals/noise-floor.json` for these evals and run counts. If the meter warns that the noise floor does not apply (missing, another model, or evals it does not cover) or prints no `noise-floor:` line, stop and ask the user to measure it (`-Candidate worktree -Baseline worktree -WriteNoiseFloor`) before experimenting.
- **Timeout and re-measures:** do not calibrate the per-run timeout from the baseline meter, because cached runs finish in seconds and a warm baseline would set a timeout far too short for fresh runs. Set it to (evals in the split) × `-Runs` × 600 seconds, at most 86400, for both the metric and the guard. Every re-measure that must be independent adds `-NoCache`: the second meter call for a marginal win (Phase 3 step 5), the best-commit re-measure every 10 experiments, and the resume recheck. Without it they replay the cached values.
- **Stop before spending:** the baseline meter prints `ceiling: true` when the skill already scores 1.0 on every train eval. Then there is nothing to climb on score: end the run in Phase 1 and offer the cost objective below or harder evals. Do not start score experiments against a ceiling, or when the baseline's gap to 1.0 is below the noise floor. Also stop when a meter line reads `stopped: budget`, since a budget-stopped score is incomplete.
- **Cost objective (make the skill cheaper, same score):** add `-Objective cost` to the metric and the guard. The metric pattern becomes `cost: [0-9.]+`, lower is better, and its noise floor is the `cost-floor:` value the baseline meter prints. That value is already in dollars per run, the meter's own unit, so compare it with the improvement directly. Keep an experiment only if its meter also prints a `score:` no lower than the baseline's minus the baseline's `noise-floor:`. The guard then passes only when the candidate's per-eval cost saving beats `cost_delta`, the score holds, and no eval regresses. Good cost ideas cut what the agent reads or does: a shorter body, references loaded only when needed, fewer verification round trips.
- **Guard (the held-out gate):** `pwsh -NoProfile -File scripts/skill-eval/Invoke-SkillEval.ps1 -Skill <name> -Split test -Runs 3 -Baseline <start-commit> -Gate`. It passes only when the candidate beats the start commit on evals the loop never climbed on, the skill fired, and no eval regressed. It stops early once the result is decided, and the start-commit arm is cached after its first run, so later guards pay only for the candidate. At the baseline (Phase 2 step 4), do not run this guard: it would compare the start commit with itself, show no gain, and always fail. Run it only in Phase 3 step 6, after a candidate has passed the train metric.
- **In scope:** the skill's `SKILL.md` (description and body) and its `references/`. **Out of scope, always:** the skill's `evals/` folder, `scripts/skill-eval/`, and every other skill. An experiment that touches an eval, a grader, or the noise floor is `out-of-scope`, whatever it scores.
- **Branch:** `improve/<name>/<n>`, with the next free `<n>`, instead of `autoresearch/<slug>-<date>`. The branch check in Phase 3 step 7 applies to this branch.
- **One change per run:** the run ends at its first `keep`, so each branch carries exactly one proven change and becomes one PR. Before each discard's `git reset --hard`, tag the experiment commit `cand/<name>/<n>-<experiment>` so promising rejects can seed a later run.
- **Ideas come from failures:** before each experiment, read the `grade.json` files of the lowest-scoring evals under the last meter's `runs/` folder. Change the skill's instruction behind the most common failed assertion. Never add text that names an eval, its prompt, or its expected output.
- **Report:** in Phase 4, add the `benchmark.md` from the guard run. Offer to push the branch and open a PR whose body is that file. Do not push, open the PR, or merge without the user's yes.

## References

| File | Read when |
| --- | --- |
| `references/setup-and-loop.md` | Phase 1 questions, the `SETUP.md`, `NOTES.md`, and TSV formats, and the idea strategy order |
| `scripts/Invoke-Experiment.ps1` / `scripts/invoke-experiment.sh` | The meter; run it, reading it is optional |
