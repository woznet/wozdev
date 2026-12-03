#!/usr/bin/env node
// Prints a discovery summary of the source repository for the architect, the onboarding guides,
// and the concerns report: file tree, manifests, entry points, tooling, tests, to-do comments,
// git history and churn, monorepo signals, CI, containers, security config, and code metrics.
//
// Usage: node wiki/scripts/scan-repo.mjs [--repo <path>] [--wiki <dir>] [--json]
//   --repo <path>  the folder to scan: the repository, or a focus folder inside it (default: the
//                  current folder). Inside git, every printed path stays relative to the git top
//                  level, so a focus scan gives paths a citation can use as they are.
//   --wiki <dir>   the wiki folder to leave out, relative to the repository root (default: wiki)
//   --json         machine-readable output
// Read-only: it writes nothing and runs only read-only git commands. In a git repository the file
// list comes from `git ls-files`, so ignored files are skipped; elsewhere the tree is walked and
// paths are relative to --repo.
// Exit code 0 on success, 2 on a usage error or an unreadable repository.
import fs from 'node:fs'
import path from 'node:path'
import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { gitTopLevel, posix, realPath, relativeInside } from './lib.mjs'

export class UsageError extends Error {}

const LIMITS = { tree: 200, treeDepth: 3, todos: 60, todoText: 160, commits: 20, churn: 20, largest: 10, preview: 40, maxBytes: 1_000_000 }

// Folders that hold dependencies, caches, or tooling state, never the project's source. Skipped at any depth.
const EXCLUDE_DIRS = new Set([
  '.git', 'node_modules', 'bower_components', 'jspm_packages', 'vendor', '.next', '.nuxt', '.svelte-kit', '.output',
  '__pycache__', '.venv', 'venv', '.tox', '.mypy_cache', '.pytest_cache', '.ruff_cache', '.nyc_output', '.cache', '.turbo',
  '.yarn', '.pnp', '.gradle', '.idea', '.vs', '.vscode-test', 'obj', '.terraform',
])
// Usual build-output names that are also ordinary source folder names (`mypkg/build/`, `build/ci/`).
// Outside git they are skipped at any depth. In git, ignored output is already gone and committed files
// are source, so only untracked files in a top-level one (relative to the scanned folder) are skipped.
const OUTPUT_DIRS = new Set(['dist', 'build', 'out', 'target', 'coverage'])
// `bin` is build output only next to `obj` (.NET). Elsewhere it often holds the project's own scripts.
const DOTNET_OUTPUT = 'bin'

const LANGUAGES = {
  ts: 'TypeScript', tsx: 'TypeScript', mts: 'TypeScript', cts: 'TypeScript', js: 'JavaScript', jsx: 'JavaScript', mjs: 'JavaScript',
  cjs: 'JavaScript', vue: 'Vue', svelte: 'Svelte', py: 'Python', go: 'Go', java: 'Java', kt: 'Kotlin', kts: 'Kotlin', scala: 'Scala',
  groovy: 'Groovy', rb: 'Ruby', php: 'PHP', rs: 'Rust', cs: 'C#', fs: 'F#', vb: 'Visual Basic', cpp: 'C++', cc: 'C++', cxx: 'C++',
  hpp: 'C++', c: 'C', h: 'C/C++ header', m: 'Objective-C', mm: 'Objective-C', swift: 'Swift', dart: 'Dart', ex: 'Elixir',
  exs: 'Elixir', erl: 'Erlang', clj: 'Clojure', cljs: 'Clojure', hs: 'Haskell', ml: 'OCaml', mli: 'OCaml', nim: 'Nim', cr: 'Crystal',
  r: 'R', jl: 'Julia', lua: 'Lua', pl: 'Perl', pm: 'Perl', ps1: 'PowerShell', psm1: 'PowerShell', psd1: 'PowerShell', sh: 'Shell',
  bash: 'Shell', zsh: 'Shell', bat: 'Batch', cmd: 'Batch', sql: 'SQL', tf: 'Terraform', bicep: 'Bicep', zig: 'Zig',
}

// Manifests by exact file name (or a glob on the name). Lock files are listed but never previewed.
const MANIFESTS = [
  'package.json', 'deno.json', 'deno.jsonc', 'requirements.txt', 'Pipfile', 'pyproject.toml', 'setup.py', 'setup.cfg', 'go.mod',
  'Cargo.toml', 'pom.xml', 'build.gradle', 'build.gradle.kts', 'settings.gradle', 'settings.gradle.kts', 'composer.json', 'Gemfile',
  '*.gemspec', 'mix.exs', 'pubspec.yaml', '*.csproj', '*.fsproj', '*.vbproj', '*.sln', '*.slnx', 'global.json', 'Directory.Build.props',
  'Package.swift', 'build.sbt', '*.cabal', 'stack.yaml', 'dune-project', '*.opam', '*.nimble', 'shard.yml', 'DESCRIPTION',
  'Project.toml', 'CMakeLists.txt', 'Makefile', 'GNUmakefile', 'meson.build', 'BUILD.bazel', 'MODULE.bazel', 'WORKSPACE',
  'justfile', 'Taskfile.yml', 'tox.ini', 'requirements.psd1', 'build.ps1', 'psakefile.ps1', '*.build.ps1',
]
const LOCKFILES = [
  'package-lock.json', 'yarn.lock', 'pnpm-lock.yaml', 'bun.lockb', 'bun.lock', 'Pipfile.lock', 'poetry.lock', 'pdm.lock', 'uv.lock',
  'go.sum', 'Cargo.lock', 'composer.lock', 'Gemfile.lock', 'mix.lock', 'pubspec.lock', 'Package.resolved', 'packages.lock.json',
  'gradle.lockfile', 'flake.lock',
]

const ENTRY_POINTS = [
  'src/index.*', 'src/main.*', 'src/app.*', 'src/server.*', 'index.*', 'main.*', 'app.*', 'server.*', 'cli.*', 'lib/index.*',
  'cmd/*/main.go', 'src/__main__.py', '*/__main__.py', 'manage.py', 'Program.cs', 'src/*/Program.cs', 'src/main.rs', 'src/lib.rs',
  'src/bin/*.rs', 'src/main/java/**/*Application.java', 'src/main/kotlin/**/*Application.kt', 'app/Main.hs', 'lib/application.ex',
  'public/index.php', 'bin/*', '*.psm1', 'src/*.psm1',
]
const ENTRY_EXTS = new Set(Object.keys(LANGUAGES))

const TOOLING = [
  '.editorconfig', '.eslintrc*', 'eslint.config.*', '.prettierrc*', 'prettier.config.*', 'biome.json', 'biome.jsonc', 'tsconfig*.json',
  '.golangci.y*ml', '.flake8', '.pylintrc', 'mypy.ini', 'ruff.toml', '.ruff.toml', '.rubocop.yml', 'phpcs.xml', 'phpstan.neon',
  'rustfmt.toml', '.rustfmt.toml', 'clippy.toml', '.clang-format', 'stylecop.json', '.globalconfig', 'PSScriptAnalyzerSettings.psd1',
  '.rumdl.toml', '.markdownlint*', '.pre-commit-config.yaml', '.husky/*', 'lefthook.yml', 'commitlint.config.*',
]
const TEST_CONFIG = [
  'jest.config.*', 'vitest.config.*', 'playwright.config.*', 'cypress.config.*', 'karma.conf.*', '.mocharc*', 'pytest.ini',
  'conftest.py', '**/conftest.py', 'phpunit.xml*', '.nycrc*', 'codecov.yml', '.coveragerc', 'PesterConfiguration.psd1',
]
const TEST_PATH = /(?:^|\/)(?:tests?|__tests__|spec|specs)\/|(?:^|\/)[^/]+\.(?:unit|integration|functional|e2e)?tests?\/|[._-](?:test|spec)s?\.[a-z0-9]+$|_test\.go$|\.Tests\.ps1$|(?:^|\/)test_[^/]+\.py$/i
// .NET and JVM test classes: a capital `Test`/`Tests` suffix (`UserServiceTests.cs`, `HTTPTests.cs`),
// not any name ending in "test" (`Latest.cs`, `Contest.java`). Case-sensitive on purpose.
const TEST_CLASS = /Tests?\.(?:cs|java|kt)$/
const isTest = (f) => TEST_PATH.test(f) || TEST_CLASS.test(f)
const ENV_TEMPLATES = ['.env.example', '.env.template', '.env.sample', '.env.defaults', '.env.local.example', '**/.env.example']
const CI = [
  ['.github/workflows/*.y*ml', 'GitHub Actions'], ['.gitlab-ci.yml', 'GitLab CI'], ['Jenkinsfile', 'Jenkins'],
  ['.circleci/config.yml', 'CircleCI'], ['.travis.yml', 'Travis CI'], ['azure-pipelines.y*ml', 'Azure Pipelines'],
  ['.azure-pipelines/**/*.y*ml', 'Azure Pipelines'], ['.pipelines/**/*.y*ml', 'Azure Pipelines'], ['appveyor.yml', 'AppVeyor'],
  ['.drone.yml', 'Drone CI'], ['.woodpecker.yml', 'Woodpecker CI'], ['.woodpecker/*.y*ml', 'Woodpecker CI'],
  ['bitbucket-pipelines.yml', 'Bitbucket Pipelines'], ['.buildkite/*', 'Buildkite'], ['cloudbuild.y*ml', 'Google Cloud Build'],
]
const CONTAINERS = [
  ['Dockerfile', 'Docker'], ['Dockerfile.*', 'Docker'], ['**/Dockerfile', 'Docker'], ['*.Dockerfile', 'Docker'],
  ['docker-compose*.y*ml', 'Docker Compose'], ['compose.y*ml', 'Docker Compose'], ['.devcontainer/*', 'Dev Container'],
  ['k8s/**', 'Kubernetes'], ['kubernetes/**', 'Kubernetes'], ['**/kustomization.y*ml', 'Kustomize'], ['**/Chart.yaml', 'Helm'],
  ['Vagrantfile', 'Vagrant'], ['podman-compose.y*ml', 'Podman Compose'], ['**/*.tf', 'Terraform'], ['**/*.bicep', 'Bicep'],
]
const SECURITY = [
  ['SECURITY.md', 'Security policy'], ['.github/SECURITY.md', 'Security policy'], ['.github/dependabot.y*ml', 'Dependabot'],
  ['renovate.json*', 'Renovate'], ['.github/renovate.json*', 'Renovate'], ['.snyk', 'Snyk'], ['.github/workflows/codeql*.y*ml', 'CodeQL'],
  ['.github/CODEOWNERS', 'CODEOWNERS'], ['CODEOWNERS', 'CODEOWNERS'], ['.gitleaks.toml', 'Gitleaks'], ['.trivyignore', 'Trivy'],
  ['.bandit*', 'Bandit'], ['sbom.*', 'SBOM'], ['**/*.cdx.json', 'SBOM'], ['**/*.spdx*', 'SBOM'], ['.well-known/security.txt', 'security.txt'],
]
const PERFORMANCE = [
  ['bench/**', 'Benchmarks'], ['benches/**', 'Benchmarks'], ['benchmarks/**', 'Benchmarks'], ['**/*_bench_test.go', 'Go benchmarks'],
  ['**/*.bench.*', 'Benchmarks'], ['**/k6*.js', 'k6 load tests'], ['**/locustfile.py', 'Locust load tests'],
  ['**/*.jmx', 'JMeter load tests'], ['**/artillery*.y*ml', 'Artillery load tests'],
]
const MONOREPO_FILES = ['pnpm-workspace.yaml', 'lerna.json', 'nx.json', 'rush.json', 'turbo.json', 'moon.yml', 'go.work']
// Nearly every .NET repository has a solution file; it signals a monorepo only with several projects.
const SOLUTION_FILES = ['*.sln', '*.slnx']
const PROJECT_FILE = /\.(?:cs|fs|vb)proj$/i
const MONOREPO_DIRS = ['packages', 'apps', 'libs', 'services', 'modules', 'crates', 'src/Modules']

// A marker word that opens a comment: right after a comment opener, then any character but a letter,
// digit, underscore, or hyphen (or the end of the line). Openers: // # /* <# <!-- anywhere; -- ; ' at the start of the
// line or after whitespace; * % :: and REM only at the start of the line (so `Status::TODO`,
// `a % TODO`, and `x--` are code, not comments). Strings are
// removed first: double-quoted, backtick, and single-quoted ones whose opening quote (or its string
// prefix, as in f'' r'' b'' rb'') does not follow a letter or digit, so the apostrophe in "don't" is
// not a quote. Markers in strings, `TODOS`,
// `XXX-XXX` placeholders, and `HACKER` do not count.
const STRINGS = /"(?:[^"\\\n]|\\.)*"|`(?:[^`\\\n]|\\.)*`|(?<![A-Za-z0-9])[rRbBuUfF]{0,2}'(?:[^'\\\n]|\\.)*'/g
const TODO = /(?:\/\/+|#+|\/\*+|<#|<!--|(?:^|\s)(?:--|;+|'+)|^\s*(?:\*+|%+|::|[Rr][Ee][Mm]\s))\s*(?:[-!]\s*)?\b(TODO|FIXME|HACK|XXX)\b(?=[^\w-]|$)/

// Multi-line constructs, per language family: block comments, whose lines are comment text even
// without a comment opener, and multi-line strings, whose lines are never comments.
const C_BLOCK = new Set(['js', 'jsx', 'mjs', 'cjs', 'ts', 'tsx', 'mts', 'cts', 'java', 'kt', 'kts', 'scala', 'groovy', 'cs', 'cpp', 'cc', 'cxx', 'c', 'h', 'hpp', 'go', 'rs', 'swift', 'dart', 'php', 'm', 'mm', 'sql', 'vue', 'svelte'])
const BACKTICK_STRING = new Set(['js', 'jsx', 'mjs', 'cjs', 'ts', 'tsx', 'mts', 'cts', 'vue', 'svelte', 'go'])
const JS_FAMILY = new Set(['js', 'jsx', 'mjs', 'cjs', 'ts', 'tsx', 'mts', 'cts', 'vue', 'svelte'])
// A JavaScript regex literal: a slash where an expression starts (after an operator, an opening
// bracket, or `return`/`typeof`), never `//` or `/*`, then the body with escapes and classes.
const REGEX_LITERAL = /(?<=(?:^|[=(,:;!&|?{}[\]+\-*%<>~^]|\breturn|\btypeof)\s*)\/(?![/*])(?:\\.|\[(?:\\.|[^\]\\\n])*\]|[^/\\\n[])+\/[dgimsuvy]*/g
const TRIPLE_DOUBLE = new Set(['py', 'kt', 'kts', 'java', 'swift', 'scala', 'groovy', 'dart'])
const TRIPLE_SINGLE = new Set(['py', 'groovy', 'dart'])
const HTML_BLOCK = new Set(['vue', 'svelte'])
const POWERSHELL = new Set(['ps1', 'psm1', 'psd1'])
const HASH_LINE_COMMENT = new Set(['py', 'rb', 'sh', 'bash', 'zsh', 'pl', 'pm', 'r', 'jl', 'ex', 'exs', 'cr', 'nim', 'ps1', 'psm1', 'psd1', 'tf'])
const TRIPLE_STRINGS = /"""[\s\S]*?"""|'''[\s\S]*?'''/g
const BLOCK_TODO = /^\s*(?:[*#-]+\s*)?(?:[-!]\s*)?\b(TODO|FIXME|HACK|XXX)\b(?=[^\w-]|$)/

/** The multi-line constructs of a file type: { open, close (a regex for the closing text), kind }. */
function multiLineConstructs(extension) {
  const out = []
  if (C_BLOCK.has(extension)) out.push({ open: '/*', close: /\*\//, kind: 'comment' })
  if (HTML_BLOCK.has(extension)) out.push({ open: '<!--', close: /-->/, kind: 'comment' })
  if (POWERSHELL.has(extension)) {
    out.push({ open: '<#', close: /#>/, kind: 'comment' })
    // Here-strings end only where the closing quote starts a line.
    out.push({ open: '@"', close: /^\s*"@/, kind: 'string' })
    out.push({ open: "@'", close: /^\s*'@/, kind: 'string' })
  }
  if (BACKTICK_STRING.has(extension)) out.push({ open: '`', close: /(?<!\\)`/, kind: 'string' })
  if (TRIPLE_DOUBLE.has(extension)) out.push({ open: '"""', close: /"""/, kind: 'string' })
  if (TRIPLE_SINGLE.has(extension)) out.push({ open: "'''", close: /'''/, kind: 'string' })
  return out
}

/**
 * A line-by-line to-do matcher for one file. It remembers an open block comment (whose lines count
 * as comments even without an opener) and an open multi-line string (whose lines never do).
 * Returns (line) => tag | null.
 */
export function createTodoScanner(extension) {
  const constructs = multiLineConstructs(extension)
  const regexLiterals = JS_FAMILY.has(extension)
  // Empty literals with the quote kept (`''`, `""`), so an unclosed `'''` or `"""` stays visible; regex
  // literals first in JavaScript, so `/`/g` or `/"/` cannot open a string.
  const maskLiterals = (text) =>
    (regexLiterals ? text.replace(REGEX_LITERAL, '/r/') : text)
      .replace(TRIPLE_STRINGS, (m) => m[0].repeat(2))
      .replace(STRINGS, (m) => {
        const quote = m.match(/["'`]/)[0]
        return quote + quote
      })
  const lineComment = HASH_LINE_COMMENT.has(extension) ? /(?<!<)#(?!>)/ : C_BLOCK.has(extension) ? (extension === 'sql' ? /--/ : /\/\//) : null
  let open = null
  return (line) => {
    let rest = line
    let tag = null
    if (open) {
      const end = rest.match(open.close)
      const inside = end ? rest.slice(0, end.index) : rest
      if (open.kind === 'comment') tag = inside.match(BLOCK_TODO)?.[1] ?? null
      if (!end) return tag
      rest = rest.slice(end.index + end[0].length)
      open = null
      if (tag) return tag
    }
    const stripped = maskLiterals(rest)
    // The first construct this line opens and does not close, unless a line comment starts first.
    const commentAt = lineComment ? (stripped.match(lineComment)?.index ?? Infinity) : Infinity
    let first = null
    for (const c of constructs) {
      const at = stripped.indexOf(c.open)
      if (at < 0 || at > commentAt) continue
      if (stripped.slice(at + c.open.length).match(c.close)) continue
      if (!first || at < first.at) first = { at, construct: c }
    }
    if (!first) return stripped.match(TODO)?.[1] ?? null
    open = first.construct
    const before = open.kind === 'string' ? stripped.slice(0, first.at) : stripped
    return before.match(TODO)?.[1] ?? null
  }
}

/** Lines in a text file; a final newline does not start another line. */
const countLines = (text) => (text ? text.split(/\r?\n/).length - (/\n$/.test(text) ? 1 : 0) : 0)

/** A glob on forward-slash paths: `**` spans folders, `*` stays inside one, `?` is one character. */
export function globRegex(glob) {
  let re = ''
  for (let i = 0; i < glob.length; i++) {
    const c = glob[i]
    if (c === '*' && glob[i + 1] === '*') {
      const slash = glob[i + 2] === '/'
      re += slash ? '(?:.*/)?' : '.*'
      i += slash ? 2 : 1
    } else if (c === '*') re += '[^/]*'
    else if (c === '?') re += '[^/]'
    else re += c.replace(/[.+^${}()|[\]\\]/g, '\\$&')
  }
  return new RegExp(`^${re}$`, 'i')
}

const ext = (p) => {
  const base = p.slice(p.lastIndexOf('/') + 1)
  const dot = base.lastIndexOf('.')
  return dot > 0 ? base.slice(dot + 1).toLowerCase() : ''
}
const baseName = (p) => p.slice(p.lastIndexOf('/') + 1)

function git(root, args) {
  try {
    // core.quotePath=false keeps non-ASCII paths readable, so they match the ls-files list.
    // --literal-pathspecs: a focus folder named `src/[legacy]` is a path, not a glob.
    return { ok: true, out: execFileSync('git', ['-C', root, '-c', 'core.quotePath=false', '--literal-pathspecs', ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], maxBuffer: 256 * 1024 * 1024 }) }
  } catch {
    return { ok: false, out: '' }
  }
}

/**
 * True when a path's folders include a dependency or build-output folder. `start` is where the scanned
 * folder begins; `untracked` holds the files git lists as untracked (empty outside git).
 */
function excluded(rel, dotnetBins, inGit, start, untracked) {
  const parts = rel.split('/')
  for (let i = start; i < parts.length - 1; i++) {
    if (EXCLUDE_DIRS.has(parts[i])) return true
    if (OUTPUT_DIRS.has(parts[i]) && (!inGit || (i === start && untracked.has(rel)))) return true
    if (parts[i] === DOTNET_OUTPUT && dotnetBins.has(parts.slice(0, i).join('/'))) return true
  }
  return false
}

/**
 * The files under `focus` (a folder relative to `root`, '' for all), as forward-slash paths
 * relative to `root`, without excluded folders or the wiki. `pathspecs` narrows the git listing
 * further (literal paths). Returns { files, viaGit }: viaGit is false when git could not list them
 * and the folder was walked instead.
 */
function listFiles(root, focus, wikiRel, inGit, pathspecs = [focus || '.']) {
  let files = []
  let untracked = new Set()
  if (inGit) {
    const tracked = git(root, ['ls-files', '-z', '--cached', '--', ...pathspecs])
    const others = git(root, ['ls-files', '-z', '--others', '--exclude-standard', '--', ...pathspecs])
    if (tracked.ok && others.ok) {
      untracked = new Set(others.out.split('\0').filter(Boolean))
      // Keep regular files only: a deleted file is gone, and a submodule is listed as a folder.
      // A Set: during a merge an unmerged path is listed once per index stage.
      files = [...new Set([...tracked.out.split('\0'), ...untracked].filter(Boolean))].filter((f) => isFileInside(root, path.join(root, f)))
    } else inGit = false
  }
  if (!inGit) {
    const visit = (dir, rel) => {
      let entries
      try {
        entries = fs.readdirSync(dir, { withFileTypes: true })
      } catch {
        return
      }
      for (const e of entries) {
        const childRel = rel ? `${rel}/${e.name}` : e.name
        if (e.isDirectory()) {
          if (!EXCLUDE_DIRS.has(e.name) && !OUTPUT_DIRS.has(e.name)) visit(path.join(dir, e.name), childRel)
        } else if (e.isFile()) files.push(childRel)
      }
    }
    visit(focus ? path.join(root, focus) : root, focus)
  }
  // Folders that hold an `obj/` next to a `bin/` are .NET projects; their `bin/` is build output.
  // `obj/` itself is usually ignored or excluded, so ask the file system rather than the list.
  const dotnetBins = new Set()
  for (const dir of new Set(files.map((f) => f.split('/').slice(0, -1).join('/')))) {
    if (fs.existsSync(path.join(root, dir, 'obj')) && fs.existsSync(path.join(root, dir, DOTNET_OUTPUT))) dotnetBins.add(dir)
  }
  // The wiki sits beside the project, which may be the scanned folder rather than the git top level.
  const wikiPrefixes = wikiRel ? [wikiRel, focus ? `${focus}/${wikiRel}` : null].filter(Boolean).map((w) => `${w.replace(/\/+$/, '')}/`.toLowerCase()) : []
  const start = focus ? focus.split('/').length : 0
  const kept = files
    .filter((f) => !wikiPrefixes.some((w) => f.toLowerCase().startsWith(w)) && !excluded(f, dotnetBins, inGit, start, untracked))
    .sort((a, b) => a.localeCompare(b))
  return { files: kept, viaGit: inGit }
}

/**
 * Files whose path inside the scanned folder (`local`) matches any of the globs. A glob without a
 * slash matches a file at the top of the scanned folder only, unless it starts with `**`.
 */
const matching = (files, globs, local) => {
  const res = globs.map(globRegex)
  return files.filter((f) => res.some((re) => re.test(local(f))))
}

const labelled = (files, pairs, local) => {
  const found = new Map()
  for (const [glob, label] of pairs) {
    const hits = matching(files, [glob], local)
    if (hits.length) found.set(label, [...(found.get(label) ?? []), ...hits])
  }
  return [...found].map(([label, hits]) => ({ label, files: [...new Set(hits)].slice(0, 10), count: new Set(hits).size }))
}

/** A regular file inside `root`: a tracked symlink that resolves outside the repository is never read. */
const isFileInside = (root, p) => {
  try {
    return fs.statSync(p).isFile() && relativeInside(root, p) !== null
  } catch {
    return false
  }
}

/** Lines in a file of any size, counted from its bytes; 0 for a binary file (a NUL in the first 8 KB). */
function fileLines(file) {
  try {
    const buf = fs.readFileSync(file)
    if (buf.subarray(0, 8192).includes(0)) return 0
    let lines = 0
    for (let i = buf.indexOf(10); i !== -1; i = buf.indexOf(10, i + 1)) lines++
    return buf.length && buf[buf.length - 1] !== 10 ? lines + 1 : lines
  } catch {
    return 0
  }
}

function readSmall(file) {
  try {
    const stat = fs.statSync(file)
    if (stat.size > LIMITS.maxBytes) return null
    const buf = fs.readFileSync(file)
    if (buf.includes(0)) return null
    return buf.toString('utf8')
  } catch {
    return null
  }
}

function tree(files, local, focus) {
  const out = new Map()
  const prefix = focus ? `${focus}/` : ''
  for (const f of files.map(local)) {
    const parts = f.split('/')
    for (let depth = 1; depth <= Math.min(parts.length, LIMITS.treeDepth); depth++) {
      const isDir = depth < parts.length
      out.set(prefix + parts.slice(0, depth).join('/') + (isDir ? '/' : ''), depth)
    }
  }
  // Keep entries breadth-first (all of depth 1, then 2, then 3), so a large folder that sorts early
  // cannot push a later top-level folder such as src/ out of the list; then print them in path order.
  const byDepth = [...out].sort((a, b) => a[1] - b[1] || a[0].localeCompare(b[0]))
  const kept = byDepth.slice(0, LIMITS.tree).map(([entry]) => entry).sort((a, b) => a.localeCompare(b))
  return { entries: kept, truncated: Math.max(0, byDepth.length - LIMITS.tree) }
}

/**
 * Scan a repository. Returns a plain object; `formatScan` turns it into text.
 * Options: { repo, wiki = 'wiki' }. Throws UsageError when the repository is not a readable folder.
 */
export function scanRepo({ repo, wiki = 'wiki' } = {}) {
  const start = repo ? path.resolve(repo) : process.cwd()
  if (!fs.existsSync(start) || !fs.statSync(start).isDirectory()) throw new UsageError(`Not a folder: ${posix(start)}`)
  if (path.isAbsolute(wiki) || wiki.split(/[\\/]/).includes('..')) throw new UsageError('--wiki must be a folder inside the repository')
  const top = gitTopLevel(start)
  const inGit = top !== null && git(top, ['rev-parse', '--is-inside-work-tree']).out.trim() === 'true'
  // Inside git, paths are relative to the top level and a deeper --repo is a focus within it.
  const root = inGit ? top : realPath(start)
  const focus = inGit ? (relativeInside(root, start) ?? '') : ''
  // A path inside the scanned folder; repository-level files outside a focus keep their own path.
  const local = (f) => (focus && f.startsWith(`${focus}/`) ? f.slice(focus.length + 1) : f)
  const wikiRel = wiki.replace(/\\/g, '/').replace(/^\.\/+/, '')

  const listed = listFiles(root, focus, wikiRel, inGit)
  const files = listed.files
  // With a focus, CI, security, tooling, and workspace config at the repository root (top-level
  // files and top-level dot-folders such as .github/) still govern the focus, so they are matched too.
  // Only those entries are listed, so a focus in a large monorepo does not list the whole repository.
  let repoLevel = []
  if (focus && listed.viaGit) {
    let top = []
    try {
      top = fs.readdirSync(root, { withFileTypes: true }).filter((e) => e.name !== '.git' && (e.isFile() || (e.isDirectory() && e.name.startsWith('.')))).map((e) => e.name)
    } catch {
      top = []
    }
    const level = top.length ? listFiles(root, '', wikiRel, true, top) : { files: [], viaGit: true }
    // If git could not list them, listFiles walked the whole repository: other packages' config
    // would then look like the focus's own, so use none.
    repoLevel = level.viaGit ? level.files.filter((f) => !f.startsWith(`${focus}/`)) : []
  }
  const withRepoLevel = [...files, ...repoLevel]
  // Object.hasOwn: an extension such as `.constructor` must not find Object.prototype members.
  const languageOf = (f) => (Object.hasOwn(LANGUAGES, ext(f)) ? LANGUAGES[ext(f)] : null)
  const codeFiles = files.filter(languageOf)
  const testFiles = codeFiles.filter(isTest)

  // Manifests: preview root ones; list nested ones (monorepo packages) by path.
  const manifestRes = MANIFESTS.map((m) => globRegex(`**/${m}`))
  // A .psd1 is also a settings or data file (PSScriptAnalyzerSettings.psd1, localized strings), so it
  // counts as a module manifest only next to a .psm1 of the same name or inside a folder of its name.
  const fileSet = new Set(files)
  const isModuleManifest = (f) => {
    if (!/\.psd1$/i.test(f)) return false
    const stem = f.slice(0, -5)
    const name = baseName(stem)
    const parent = f.split('/').slice(-2, -1)[0] ?? ''
    return fileSet.has(`${stem}.psm1`) || parent.toLowerCase() === name.toLowerCase()
  }
  const lockSet = new Set(LOCKFILES.map((l) => l.toLowerCase()))
  const manifests = []
  for (const f of files) {
    const isLock = lockSet.has(baseName(f).toLowerCase())
    if (!isLock && !isModuleManifest(f) && !manifestRes.some((re) => re.test(local(f)))) continue
    if (local(f).split('/').length > 4) continue
    const entry = { path: f, lockfile: isLock, preview: null, truncated: 0 }
    if (!isLock && !local(f).includes('/')) {
      const text = readSmall(path.join(root, f))
      if (text !== null) {
        const lines = text.split(/\r?\n/).slice(0, countLines(text))
        entry.preview = lines.slice(0, LIMITS.preview).join('\n')
        entry.truncated = Math.max(0, lines.length - LIMITS.preview)
      }
    }
    manifests.push(entry)
  }

  const entryPoints = matching(files, ENTRY_POINTS, local).filter((f) => ENTRY_EXTS.has(ext(f)) || local(f).startsWith('bin/')).slice(0, 40)

  // Languages and code size.
  const byLanguage = new Map()
  const sized = []
  for (const f of codeFiles) {
    // Counted without the size cap, so a very large hand-written file still ranks as the largest.
    const lines = fileLines(path.join(root, f))
    const lang = languageOf(f)
    const row = byLanguage.get(lang) ?? { language: lang, files: 0, lines: 0 }
    row.files++
    row.lines += lines
    byLanguage.set(lang, row)
    sized.push({ path: f, lines })
  }
  const languages = [...byLanguage.values()].sort((a, b) => b.lines - a.lines || b.files - a.files)
  const largest = sized.sort((a, b) => b.lines - a.lines).slice(0, LIMITS.largest)

  // To-do comments, production and test code counted apart.
  const todos = []
  let todoTotal = 0
  let todoInTests = 0
  for (const f of codeFiles) {
    const text = readSmall(path.join(root, f))
    if (text === null) continue
    const inTest = isTest(f)
    const todoTag = createTodoScanner(ext(f))
    text.split(/\r?\n/).forEach((line, i) => {
      const tag = todoTag(line)
      if (!tag) return
      if (inTest) {
        todoInTests++
        return
      }
      todoTotal++
      if (todos.length < LIMITS.todos) {
        const textOut = line.trim()
        todos.push({ path: f, line: i + 1, tag, text: textOut.length > LIMITS.todoText ? `${textOut.slice(0, LIMITS.todoText - 1)}…` : textOut })
      }
    })
  }

  // Environment variable names only: values in a template can still be real secrets.
  const envTemplates = matching(files, ENV_TEMPLATES, local).map((f) => {
    const text = readSmall(path.join(root, f)) ?? ''
    const names = [...text.matchAll(/^[ \t]*(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)[ \t]*=/gm)].map((m) => m[1])
    return { path: f, variables: [...new Set(names)] }
  })

  // Git history, scoped to the scanned folder.
  const history = { isRepository: inGit, commits: [], churn: [], note: listed.viaGit || !inGit ? null : 'git ls-files failed, so the folder was walked: ignored files may be included' }
  if (inGit) {
    const scope = focus || '.'
    const log = git(root, ['log', `-n${LIMITS.commits}`, '--date=short', '--pretty=format:%h%x09%ad%x09%s', '--', scope])
    history.commits = log.ok ? log.out.split('\n').filter(Boolean).map((l) => {
      const [sha, date, ...subject] = l.split('\t')
      return { sha, date, subject: subject.join('\t') }
    }) : []
    if (!log.ok) history.note = [history.note, 'git log failed (no commits yet?)'].filter(Boolean).join('; ')
    const churn = git(root, ['log', '-z', '--since=90.days', '--name-only', '--pretty=format:', '--', scope])
    if (churn.ok) {
      const counts = new Map()
      const keep = new Set(files)
      // -z: names are NUL-separated and never C-quoted (a name with a quote or tab still matches).
      for (const f of churn.out.split('\0').map((l) => l.replace(/^\n+/, '')).filter(Boolean)) {
        if (keep.has(f)) counts.set(f, (counts.get(f) ?? 0) + 1)
      }
      history.churn = [...counts].map(([file, changes]) => ({ path: file, changes })).sort((a, b) => b.changes - a.changes || a.path.localeCompare(b.path)).slice(0, LIMITS.churn)
    }
  }

  const monorepo = [
    ...matching(withRepoLevel, MONOREPO_FILES, local).map((f) => `workspace file: ${f}`),
    ...(new Set(files.filter((f) => PROJECT_FILE.test(f)).map((f) => f.split('/').slice(0, -1).join('/'))).size >= 2
      ? matching(withRepoLevel, SOLUTION_FILES, local).map((f) => `solution with several projects: ${f}`)
      : []),
    ...MONOREPO_DIRS.filter((d) => files.some((f) => local(f).startsWith(`${d}/`) && local(f).split('/').length > d.split('/').length + 1)).map(
      (d) => `package folder: ${focus ? `${focus}/` : ''}${d}/`,
    ),
  ]
  // Only listed files are read: they passed the regular-file and inside-the-repository checks. The
  // focus's package.json and the repository's own both count, so a focus scan still sees workspaces.
  const readable = new Set(withRepoLevel)
  for (const pkg of [...new Set([focus ? `${focus}/package.json` : 'package.json', 'package.json'])]) {
    if (!readable.has(pkg)) continue
    const text = readSmall(path.join(root, pkg))
    if (text && /"workspaces"\s*:/.test(text)) {
      monorepo.push(`${pkg} declares workspaces`)
      break
    }
  }

  return {
    root: posix(root),
    source: listed.viaGit ? 'git ls-files' : 'folder walk',
    files: files.length,
    focus,
    tree: tree(files, local, focus),
    manifests,
    entryPoints,
    tooling: matching(withRepoLevel, TOOLING, local),
    tests: { files: testFiles.length, config: matching(files, TEST_CONFIG, local), sample: testFiles.slice(0, 15) },
    languages,
    largest,
    todos: { total: todoTotal, inTests: todoInTests, items: todos },
    envTemplates,
    history,
    monorepo,
    ci: labelled(withRepoLevel, CI, local),
    containers: labelled(withRepoLevel, CONTAINERS, local),
    security: labelled(withRepoLevel, SECURITY, local),
    performance: labelled(files, PERFORMANCE, local),
  }
}

/** Plain-text rendering of a scan, one `=== SECTION ===` block per area. */
export function formatScan(scan) {
  const out = []
  const section = (title, lines) => {
    out.push(`\n=== ${title} ===`)
    out.push(...(lines.length ? lines : ['None found.']))
  }
  const listLabelled = (rows) => rows.map((r) => `${r.label}: ${r.files.join(', ')}${r.count > r.files.length ? ` (+${r.count - r.files.length} more)` : ''}`)

  out.push(`Repository: ${scan.root} (${scan.files} files, listed by ${scan.source})`)
  if (scan.focus) out.push(`Focus: ${scan.focus}/ (paths below are relative to the repository root)`)
  section(`TREE (depth ${LIMITS.treeDepth})`, [...scan.tree.entries, ...(scan.tree.truncated ? [`[${scan.tree.truncated} more entries]`] : [])])
  section('MANIFESTS', scan.manifests.flatMap((m) => {
    if (m.lockfile) return [`--- ${m.path} (lock file, not shown) ---`]
    if (m.preview === null) return [`--- ${m.path} ---`]
    return [`--- ${m.path} ---`, m.preview, ...(m.truncated ? [`[${m.truncated} more lines]`] : [])]
  }))
  section('ENTRY POINTS (candidates by name)', scan.entryPoints)
  section('LANGUAGES (code files and lines)', scan.languages.map((l) => `${l.language}: ${l.files} file(s), ${l.lines} line(s)`))
  section('LARGEST CODE FILES (by lines)', scan.largest.map((f) => `${f.lines} ${f.path}`))
  section('LINT, FORMAT, AND HOOK CONFIG', scan.tooling)
  section('TESTS', [
    `Test files: ${scan.tests.files}`,
    ...(scan.tests.config.length ? [`Config: ${scan.tests.config.join(', ')}`] : []),
    ...scan.tests.sample.map((f) => `  ${f}`),
  ])
  section(`TODO / FIXME / HACK / XXX (${scan.todos.total} in production code, ${scan.todos.inTests} in tests)`,
    [...scan.todos.items.map((t) => `${t.path}:${t.line}: ${t.text}`), ...(scan.todos.total > scan.todos.items.length ? [`[${scan.todos.total - scan.todos.items.length} more]`] : [])])
  section('ENVIRONMENT TEMPLATES (variable names only)', scan.envTemplates.map((e) => `${e.path}: ${e.variables.join(', ') || '(no variables)'}`))
  if (scan.history.isRepository) {
    section(`RECENT COMMITS (last ${LIMITS.commits})`, [...scan.history.commits.map((c) => `${c.sha} ${c.date} ${c.subject}`), ...(scan.history.note ? [scan.history.note] : [])])
    section(`HIGH-CHURN FILES (last 90 days, top ${LIMITS.churn})`, scan.history.churn.map((c) => `${String(c.changes).padStart(4)} ${c.path}`))
  } else {
    section('GIT', ['Not a git repository: no history or churn.'])
  }
  section('MONOREPO SIGNALS', scan.monorepo)
  section('CI/CD', listLabelled(scan.ci))
  section('CONTAINERS AND INFRASTRUCTURE', listLabelled(scan.containers))
  section('SECURITY AND DEPENDENCY CONFIG', listLabelled(scan.security))
  section('PERFORMANCE AND LOAD TESTING', listLabelled(scan.performance))
  return out.join('\n') + '\n'
}

function parseArgs(argv) {
  const opts = { json: false }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--json') opts.json = true
    else if (a === '--repo' || a === '--wiki') {
      const value = argv[++i]
      if (value === undefined || value.startsWith('--')) throw new UsageError(`${a} needs a value`)
      opts[a.slice(2)] = value
    } else throw new UsageError(`Unknown argument ${a}`)
  }
  return opts
}

function main() {
  const argv = process.argv.slice(2)
  try {
    const opts = parseArgs(argv)
    const scan = scanRepo(opts)
    process.stdout.write(opts.json ? JSON.stringify(scan, null, 2) + '\n' : formatScan(scan))
    return 0
  } catch (e) {
    const message = e instanceof UsageError ? e.message : `internal error: ${e?.stack ?? e}`
    if (argv.includes('--json')) console.log(JSON.stringify({ ok: false, error: message }))
    else console.error(message)
    return 2
  }
}

function isMain() {
  if (!process.argv[1]) return false
  try {
    return fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url))
  } catch {
    return false
  }
}

if (isMain()) process.exitCode = main()
