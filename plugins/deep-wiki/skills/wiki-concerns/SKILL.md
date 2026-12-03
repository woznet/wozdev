---
name: wiki-concerns
description: Use when the user wants a risk or code-health assessment of a repository - top risks, technical debt, security concerns, performance and scaling concerns, fragile or high-churn areas, or an inventory of TODO and FIXME comments - as an evidence-cited report, optionally saved as wiki/concerns.md. Not for a deep investigation of one topic (wiki-researcher), audience onboarding guides (wiki-onboarding), or reviewing a pending diff.
license: MIT
metadata:
  author: Woz
  version: "2.3.0"
---

# Wiki Concerns

Assess what could hurt the project: risks, debt, security and performance concerns, and fragile code, each backed by a citation. Adapted from the `CONCERNS.md` template of the MIT-licensed `acquire-codebase-knowledge` skill.

Load `deep-wiki:wiki-conventions` if it is not already loaded. Its repository resolution, citation formats, evidence standard, VitePress-safe Markdown, and read-only source rule apply and are not repeated here. The read-only rule matters most here: do not run the project's tests, linters, audits (`npm audit`, `pip-audit`), or scanners. Judge from the files.

## Inputs

| Argument | Meaning | Default |
|----------|---------|---------|
| A focus (`src/api`, "the auth layer") | Assess only that part; scan it with `--repo <folder>` | The whole repository |
| `--write` | Also write `wiki/concerns.md` | Print only |

## Procedure

1. **Resolve** `REPO_URL`, `HOST`, and `BRANCH` (conventions section 1). Check Node (conventions section 10).
2. **Scan.** Load `deep-wiki:wiki-vitepress` for its base directory and run, from the repository root:

   ```bash
   node "<vitepress skill dir>/templates/scripts/scan-repo.mjs" --repo <repository root or focus folder>
   ```

   It prints to stdout and writes nothing. Use its to-do comments, high-churn files, largest files, test files, environment variable names, CI, container, and security sections as leads, not findings.
3. **Investigate.** Read the code behind each lead and look for the patterns in the table below. A concern enters the report only when you can cite the file and line that shows it. Name what you looked for and did not find under Open Questions, never as a finding.
4. **Rank** with the severity rubric, then write the report in the output format.

| Area | Look for |
|------|----------|
| Technical debt | To-do comments that describe real gaps (not style notes); duplicated logic; files over ~500 lines mixing responsibilities; dead code paths; pinned old major versions in manifests |
| Security | Input reaching queries, shells, file paths, or templates unvalidated; missing authentication or authorization checks on routes; secrets or credentials in code or committed config; raw errors or stack traces returned to clients; disabled TLS verification; permissive CORS; unsafe deserialization |
| Performance and scaling | Queries in loops (N+1); sequential calls that could run in parallel; unbounded reads, lists, or caches; in-memory state in code meant to run as several instances; blocking calls on hot paths |
| Fragile areas | Files high in churn and in size, especially with no test file that exercises them; complex code with no tests; areas that comments call fragile |
| Test gaps | Source folders with no matching tests; test-only to-do comments (counted apart by the scan) |

Severity rubric:

| Severity | Meaning |
|----------|---------|
| High | Can cause data loss, a security breach, or an outage, or blocks routine change |
| Medium | Causes bugs or slows change in a contained area |
| Low | Worth fixing when the code is next touched |

## Output Format

Every table has at most 5 columns and a citation in its evidence column, in the conventions' format. Omit an empty section and say so in one line; do not pad it.

```markdown
## Top Risks

| Severity | Concern | Evidence | Impact | Suggested action |
|----------|---------|----------|--------|------------------|

## Technical Debt

| Debt | Where | Risk if ignored | Suggested fix |
|------|-------|-----------------|---------------|

## Security

| Risk | Category | Evidence | Gap |
|------|----------|----------|-----|

## Performance and Scaling

| Concern | Evidence | Scaling risk | Suggested improvement |
|---------|----------|--------------|-----------------------|

## Fragile and High-Churn Areas

| Area | Why fragile | Churn (90 days) | Safe change strategy |
|------|-------------|-----------------|----------------------|

## Test Gaps

| Area | Evidence | Suggested coverage |
|------|----------|--------------------|

## Open Questions

1. Questions only the team can answer: intent behind a risky pattern, whether a gap is known and accepted, ownership.
```

- **Top Risks** holds at most 10 rows, High first. Each also appears in its own section.
- **Category** is the name of the OWASP Top 10 category when one fits (`Broken Access Control`, `Injection`, `Cryptographic Failures`, ...), otherwise `N/A`. Give the name, not the `Axx` number: the numbering changes between editions.
- **Churn** comes from the scan's high-churn list. Outside git, drop the column and say there is no history.
- Write what the code shows now. "Could become a problem if traffic grows" needs the code that would not scale, cited.

## Writing `wiki/concerns.md` (`--write` only)

1. If `wiki/concerns.md` exists without the `<!-- generated by deep-wiki -->` marker, do not touch it; print the report and say why it was not written.
2. Otherwise write the file, replacing a marked one, starting with:

   ```markdown
   ---
   title: "Concerns"
   description: "Risks, technical debt, and fragile areas in <project>, as of <date>."
   outline: deep
   ---

   # Concerns
   <!-- generated by deep-wiki -->
   ```

   followed by one sentence on scope (the whole repository or the focus) and the sections above. A rerun replaces the whole file.
3. Run the bootstrap command from conventions section 10, then `node wiki/scripts/check-wiki.mjs wiki --page concerns.md` and fix every error.
4. If `wiki/llms.txt` exists, run `node wiki/scripts/gen-llms.mjs wiki` so the report is included.
5. Tell the caller the page appears under "More" in the sidebar after the next build, and in the top navigation on sites scaffolded by deep-wiki 2.3.0 or later (an older site gets that link after `init-wiki.mjs` with `--write-mode regenerate`), and that the staff engineer and executive guides link to it when they are next written.
