# Setup Questions, State Files, and Strategy

## Setup Questions

Ask one block at a time. Use the host's question tool with choices where the answer is a pick; ask in plain text otherwise. Propose a value when the repository makes one obvious (a `bench` script in `package.json`, a `pytest` suite), but let the user confirm it.

1. **Goal.** What should improve? Examples: execution time, peak memory, binary or bundle size, build time, benchmark score, test pass count, error rate.
2. **Metric.** The exact command that produces the number, a pattern that finds it in the output (see the meter rules in `SKILL.md`), and the direction: lower or higher is better. Do not run the command yet: the baseline in Phase 2 runs it once the working tree has been checked, and a pattern that matches nothing stops the run there.
3. **Minimum gain.** The smallest improvement worth keeping, as an absolute value or a percentage. Default: 1%. The loop uses the larger of this and the measured noise floor.
4. **Scope.** Paths the loop may edit, and paths it must not. The measurement harness (the metric command, the benchmark and test files, their fixtures and input data, and the guard) is always out of scope; add those paths yourself and show the user. The implementation the harness exercises is the thing to improve, so it belongs in scope even though the benchmark imports or runs it.
5. **Guard.** An optional pass/fail command that must keep passing, usually the test suite. Recommend one whenever the code has tests.
6. **Constraints.** Anything else to respect: no new dependencies, public API unchanged, backward compatibility, memory limit, per-run time limit.
7. **Budget.** A number of experiments (default 20), a wall-clock limit, or both. "Unlimited" still stops on a plateau.
8. **Simplicity.** State the default policy and ask whether it fits: all else equal, simpler wins; a gain that adds disproportionate complexity is not worth keeping; removing code while holding the metric is a good result.

## `SETUP.md`

```markdown
# Autoresearch: <slug>

| Parameter | Value |
| --- | --- |
| Goal | |
| Metric command | |
| Metric pattern | |
| Direction | lower is better / higher is better |
| Minimum gain | |
| In scope | |
| Out of scope | (always includes the meter) |
| Guard command | (none) |
| Constraints | |
| Budget | |
| Simplicity policy | default / adjusted: ... |
| Runs per measurement | 5 |
| Per-run timeout (s) | (set after the baseline) |
| Noise floor | (set after the baseline) |
| Start branch and commit | |
| Experiment branch | autoresearch/<slug>-<yyyymmdd> |
```

## `results.tsv`

Tab-separated, one header row, one row per measurement:

```text
experiment	commit	median	spread	status	description
0	a1b2c3d	412.0	9.0	baseline	unmodified code
1	b2c3d4e	398.5	7.5	keep	cache compiled regex in tokenizer
2	c3d4e5f	409.0	11.0	discard	inline hot loop in parse()
3	d4e5f6a	0	0	crash	switch to streaming reader (import error, 2 fixes failed)
4	e5f6a7b	371.0	8.0	guard-fail	skip validation pass (tests failed)
10	b2c3d4e	401.0	8.5	recheck	re-measure best (drift +2.5, under noise floor)
```

Statuses: `baseline`, `keep`, `discard`, `crash`, `guard-fail`, `out-of-scope`, `budget` (the wall-clock budget ended an experiment, which was then discarded), `recheck`. The commit column holds the experiment's commit even when it was reset away, so a discarded idea can still be inspected with `git show <sha>` until garbage collection.

## `NOTES.md`

```markdown
# Notes: <slug>

## Learned
- (five lines or fewer, rewritten every 10 experiments)

## Tried
- 1 keep: cache compiled regex (-13.5); parsing is regex-bound
- 2 discard: inline hot loop (-3, noise); call overhead is not the cost
```

The loop reads `Learned`, then the tail of `Tried` and the last 10 TSV rows. That is enough to avoid repeats without carrying the whole history in context.

## Strategy Order

1. **Cheap and obvious first:** parameter tweaks, removing clear waste, caching repeated work.
2. **Follow what worked:** push further in a direction that produced a keep.
3. **Change direction on a plateau:** after 5 non-keeps in a row, pick an idea unlike the recent ones (another subsystem, another kind of change), and say so in `NOTES.md`.
4. **Combine winners** that were kept independently and might stack.
5. **Simplify:** every so often, try removing code or complexity and see whether the metric holds.
6. **Larger changes last:** structural rewrites only after incremental ideas run out, still one hypothesis per experiment.

Never retry an idea already in `Tried` without a stated reason that it would behave differently now.
