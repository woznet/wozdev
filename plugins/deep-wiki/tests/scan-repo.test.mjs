// Tests for scan-repo.mjs. Run with: node --test "plugins/deep-wiki/tests/*.test.mjs"
import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { execFileSync, spawnSync } from 'node:child_process'
import { fileURLToPath, pathToFileURL } from 'node:url'

const scripts = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../skills/wiki-vitepress/templates/scripts')
const scanner = path.join(scripts, 'scan-repo.mjs')
const { scanRepo, formatScan, globRegex, UsageError } = await import(pathToFileURL(scanner).href)

/** A throwaway folder, removed when the test ends. `files` maps relative path to text. */
function folder(t, files = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'deep-wiki-scan-'))
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }))
  for (const [rel, text] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(dir, rel)), { recursive: true })
    fs.writeFileSync(path.join(dir, rel), text)
  }
  return dir
}
const git = (dir, ...args) => execFileSync('git', ['-C', dir, '-c', 'user.email=t@example.com', '-c', 'user.name=t', '-c', 'commit.gpgsign=false', ...args], { stdio: 'ignore' })
const cli = (...args) => spawnSync(process.execPath, [scanner, ...args], { encoding: 'utf8' })
const paths = (rows) => rows.map((r) => r.path)

test('globRegex: ** spans folders, * stays in one, matching ignores case', () => {
  assert.ok(globRegex('cmd/*/main.go').test('cmd/api/main.go'))
  assert.ok(!globRegex('cmd/*/main.go').test('cmd/a/b/main.go'))
  assert.ok(globRegex('**/Dockerfile').test('Dockerfile'))
  assert.ok(globRegex('**/Dockerfile').test('svc/api/Dockerfile'))
  assert.ok(globRegex('Dockerfile.*').test('dockerfile.prod'))
  assert.ok(!globRegex('*.csproj').test('src/App.csproj'))
  assert.ok(globRegex('k8s/**').test('k8s/base/deploy.yaml'))
})

test('outside git: walks the tree, skips dependency folders and the wiki, reports no history', (t) => {
  const dir = folder(t, {
    'package.json': '{ "name": "demo" }\n',
    'src/index.ts': 'export const a = 1\n',
    'node_modules/x/index.js': '// TODO: not ours\n',
    'wiki/index.md': '# Wiki\n',
    'wiki/scripts/lib.mjs': '// TODO: ours but generated\n',
  })
  const scan = scanRepo({ repo: dir })
  assert.equal(scan.source, 'folder walk')
  assert.equal(scan.history.isRepository, false)
  assert.ok(!scan.tree.entries.some((e) => e.startsWith('node_modules') || e.startsWith('wiki')))
  assert.equal(scan.todos.total, 0)
  assert.deepEqual(scan.entryPoints, ['src/index.ts'])
  assert.equal(scan.manifests[0].path, 'package.json')
  assert.match(scan.manifests[0].preview, /"demo"/)
  assert.match(formatScan(scan), /Not a git repository/)
})

test('bin/ is skipped only beside obj/ (.NET build output)', (t) => {
  const dir = folder(t, {
    'bin/release.sh': 'echo release\n',
    'App/App.csproj': '<Project />\n',
    'App/Program.cs': 'class P {}\n',
    'App/bin/Debug/App.cs': 'class Generated {}\n',
    'App/obj/project.assets.json': '{}\n',
  })
  const scan = scanRepo({ repo: dir })
  const all = scan.tree.entries
  assert.ok(all.includes('bin/release.sh'))
  assert.ok(!all.some((e) => e.startsWith('App/bin')))
  assert.ok(!all.some((e) => e.startsWith('App/obj')))
  assert.ok(scan.entryPoints.includes('bin/release.sh'))
  assert.ok(paths(scan.manifests).includes('App/App.csproj'))
})

test('globs find nested entry points, Dockerfile variants, project files, and Dependabot under .github', (t) => {
  const dir = folder(t, {
    'cmd/api/main.go': 'package main\n',
    'go.mod': 'module demo\n',
    'go.sum': 'x v1 h1:abc\n',
    'Dockerfile.prod': 'FROM scratch\n',
    'deploy/k8s/Chart.yaml': 'name: demo\n',
    '.github/dependabot.yml': 'version: 2\n',
    '.github/workflows/ci.yaml': 'on: push\n',
  })
  const scan = scanRepo({ repo: dir })
  assert.ok(scan.entryPoints.includes('cmd/api/main.go'))
  assert.deepEqual(scan.containers.map((c) => c.label).sort(), ['Docker', 'Helm'])
  assert.deepEqual(scan.security.map((s) => s.label), ['Dependabot'])
  assert.deepEqual(scan.ci.map((c) => c.label), ['GitHub Actions'])
  const lock = scan.manifests.find((m) => m.path === 'go.sum')
  assert.equal(lock.lockfile, true)
  assert.equal(lock.preview, null)
})

test('to-do markers: comments in code count, strings, data files, and placeholders do not; tests are counted apart', (t) => {
  const dir = folder(t, {
    'src/a.js': ['// TODO: real one', 'const s = "TODO: in a string"', 'const phone = "XXX-XXX" // fine', '/* FIXME(bob) later */'].join('\n'),
    'src/b.py': '# HACK: work around the API\nTODOS = []\n',
    'config/settings.json': '{ "note": "// TODO: not code" }\n',
    'package-lock.json': '{ "x": "# TODO" }\n',
    'tests/a.test.js': '// TODO: cover errors\n',
  })
  const scan = scanRepo({ repo: dir })
  assert.equal(scan.todos.total, 3)
  assert.equal(scan.todos.inTests, 1)
  assert.deepEqual(scan.todos.items.map((i) => `${i.path}:${i.line}:${i.tag}`), ['src/a.js:1:TODO', 'src/a.js:4:FIXME', 'src/b.py:1:HACK'])
})

test('PowerShell: modules are languages and entry points, Pester files are tests, manifests are listed', (t) => {
  const dir = folder(t, {
    'Demo.psd1': "@{ RootModule = 'Demo.psm1' }\n",
    'Demo.psm1': 'function Get-Demo { }\n',
    'tests/Demo.Tests.ps1': "Describe 'Demo' { }\n",
    'build.ps1': 'Invoke-Build\n',
  })
  const scan = scanRepo({ repo: dir })
  assert.equal(scan.languages[0].language, 'PowerShell')
  assert.equal(scan.languages[0].files, 4)
  assert.ok(scan.entryPoints.includes('Demo.psm1'))
  assert.equal(scan.tests.files, 1)
  assert.ok(paths(scan.manifests).includes('Demo.psd1'))
  assert.ok(paths(scan.manifests).includes('build.ps1'))
})

test('environment templates report variable names, never values', (t) => {
  const dir = folder(t, { '.env.example': 'API_KEY=sk-live-should-not-print\nexport DB_URL="postgres://u:p@h/db"\n# COMMENTED=1\n' })
  const scan = scanRepo({ repo: dir })
  assert.deepEqual(scan.envTemplates, [{ path: '.env.example', variables: ['API_KEY', 'DB_URL'] }])
  const text = formatScan(scan) + JSON.stringify(scan)
  assert.ok(!text.includes('sk-live'))
  assert.ok(!text.includes('postgres://'))
})

test('in git: lists files with ls-files (ignored files skipped), reports commits and churn scoped to the folder', (t) => {
  const dir = folder(t, {
    '.gitignore': 'secret.log\n',
    'secret.log': '// TODO: ignored file\n',
    'app/main.py': 'print(1)\n',
    'other/x.py': 'print(2)\n',
  })
  try {
    git(dir, 'init', '-q')
    git(dir, 'add', '.')
    git(dir, 'commit', '-q', '-m', 'first')
    fs.appendFileSync(path.join(dir, 'app/main.py'), 'print(3)\n')
    git(dir, 'commit', '-q', '-am', 'second')
  } catch {
    return t.skip('git is not available')
  }
  const scan = scanRepo({ repo: dir })
  assert.equal(scan.source, 'git ls-files')
  assert.ok(!scan.tree.entries.includes('secret.log'))
  assert.equal(scan.history.commits.length, 2)
  assert.deepEqual(scan.history.churn[0], { path: 'app/main.py', changes: 2 })

  // A focus keeps repository-relative paths, so citations built from them resolve.
  const sub = scanRepo({ repo: path.join(dir, 'app') })
  assert.equal(sub.focus, 'app')
  assert.deepEqual(sub.history.churn, [{ path: 'app/main.py', changes: 2 }])
  assert.ok(sub.tree.entries.includes('app/main.py'))
  assert.ok(!sub.tree.entries.some((e) => e.includes('x.py')))
  assert.match(formatScan(sub), /Focus: app\//)
})

test('an empty git repository has no commits and says so instead of failing', (t) => {
  const dir = folder(t, { 'a.js': 'let a\n' })
  try {
    git(dir, 'init', '-q')
  } catch {
    return t.skip('git is not available')
  }
  const scan = scanRepo({ repo: dir })
  assert.equal(scan.history.isRepository, true)
  assert.deepEqual(scan.history.commits, [])
  assert.ok(scan.history.note)
})

test('CLI: --json prints parseable output and exits 0; bad arguments exit 2', (t) => {
  const dir = folder(t, { 'main.go': 'package main\n' })
  const ok = cli('--repo', dir, '--json')
  assert.equal(ok.status, 0)
  assert.deepEqual(JSON.parse(ok.stdout).entryPoints, ['main.go'])

  assert.equal(cli('--nope').status, 2)
  assert.equal(cli('--repo').status, 2)
  assert.equal(cli('--repo', path.join(dir, 'missing')).status, 2)
  const outside = cli('--repo', dir, '--wiki', '../elsewhere', '--json')
  assert.equal(outside.status, 2)
  assert.equal(JSON.parse(outside.stdout).ok, false)
  assert.throws(() => scanRepo({ repo: dir, wiki: '../x' }), UsageError)
})

test('a focus folder matches manifests and entry points inside it and reports repository-relative paths', (t) => {
  const dir = folder(t, {
    'package.json': '{ "name": "root", "workspaces": ["packages/*"] }\n',
    'packages/api/package.json': '{ "name": "api" }\n',
    'packages/api/src/index.ts': '// FIXME: retry\nexport {}\n',
  })
  try {
    git(dir, 'init', '-q')
    git(dir, 'add', '.')
    git(dir, 'commit', '-q', '-m', 'first')
  } catch {
    return t.skip('git is not available')
  }
  const scan = scanRepo({ repo: path.join(dir, 'packages', 'api') })
  assert.deepEqual(paths(scan.manifests), ['packages/api/package.json'])
  assert.match(scan.manifests[0].preview, /"api"/)
  assert.deepEqual(scan.entryPoints, ['packages/api/src/index.ts'])
  assert.deepEqual(scan.todos.items.map((i) => `${i.path}:${i.line}`), ['packages/api/src/index.ts:1'])
  assert.equal(scan.history.commits.length, 1)
})

test('to-do markers inside strings or after unrelated operators on the line do not count', (t) => {
  const dir = folder(t, {
    'src/a.js': ['x = 1; msg = "TODO: fill"', 'print("# TODO list")', 'for (i = n; i--; ) log("XXX here")', 'let t = `// FIXME later`', '  /** TODO: real */'].join('\n'),
    'src/b.sql': '-- HACK: temporary index\n',
    'src/c.clj': ';; FIXME: slow\n',
  })
  const scan = scanRepo({ repo: dir })
  assert.deepEqual(scan.todos.items.map((i) => `${i.path}:${i.line}:${i.tag}`), ['src/a.js:5:TODO', 'src/b.sql:1:HACK', 'src/c.clj:1:FIXME'])
})

test('.NET and JVM test classes need a capital Test suffix; names merely ending in "test" are production code', (t) => {
  const dir = folder(t, {
    'src/Latest.cs': '// FIXME: production\nclass Latest {}\n',
    'src/Contest.java': 'class Contest {}\n',
    'src/Attest.kt': 'class Attest\n',
    'tests/UserServiceTests.cs': 'class T {}\n',
    'src/FooTest.java': 'class FooTest {}\n',
  })
  const scan = scanRepo({ repo: dir })
  assert.deepEqual(scan.tests.sample.sort(), ['src/FooTest.java', 'tests/UserServiceTests.cs'])
  assert.equal(scan.todos.total, 1)
})

test('in git, committed files in folders named like build output are kept; untracked top-level output is skipped', (t) => {
  const dir = folder(t, {
    'mypkg/build/__init__.py': 'x = 1\n',
    'build/ci/run.sh': 'echo ci\n',
    'tools/out/gen.py': 'y = 2\n',
  })
  try {
    git(dir, 'init', '-q')
    git(dir, 'add', '.')
    git(dir, 'commit', '-q', '-m', 'first')
  } catch {
    return t.skip('git is not available')
  }
  // Build output that nobody ignored: untracked files in a top-level output folder.
  fs.mkdirSync(path.join(dir, 'dist'), { recursive: true })
  fs.writeFileSync(path.join(dir, 'dist', 'bundle.js'), 'var a\n')
  fs.writeFileSync(path.join(dir, 'build', 'ci', 'generated.js'), 'var b\n')
  const all = scanRepo({ repo: dir }).tree.entries
  assert.ok(all.includes('mypkg/build/__init__.py'))
  assert.ok(all.includes('tools/out/gen.py'))
  assert.ok(all.includes('build/ci/run.sh'))
  assert.ok(!all.includes('build/ci/generated.js'))
  assert.ok(!all.some((e) => e.startsWith('dist')))
  // Outside git there is no ignore list, so every build-output name is skipped.
  const walked = scanRepo({ repo: folder(t, { 'mypkg/build/__init__.py': 'x = 1\n', 'src/a.py': 'a = 1\n' }) }).tree.entries
  assert.ok(!walked.some((e) => e.includes('build')))
})

test('non-ASCII file names appear in the churn list', (t) => {
  const dir = folder(t, { 'src/Überblick.ts': 'export const a = 1\n' })
  try {
    git(dir, 'init', '-q')
    git(dir, 'add', '.')
    git(dir, 'commit', '-q', '-m', 'first')
    fs.appendFileSync(path.join(dir, 'src/Überblick.ts'), 'export const b = 2\n')
    git(dir, 'commit', '-q', '-am', 'second')
  } catch {
    return t.skip('git is not available')
  }
  assert.deepEqual(scanRepo({ repo: dir }).history.churn, [{ path: 'src/Überblick.ts', changes: 2 }])
})

test('line counts do not count the empty string after a final newline', (t) => {
  const dir = folder(t, { 'a.py': 'one\ntwo\n', 'b.py': 'one\ntwo', 'c.py': '', 'd.py': 'x\r\ny\r\n' })
  const sizes = Object.fromEntries(scanRepo({ repo: dir }).largest.map((f) => [f.path, f.lines]))
  assert.deepEqual(sizes, { 'a.py': 2, 'b.py': 2, 'c.py': 0, 'd.py': 2 })
})

test('a code file over 1 MB still gets its real line count and ranks among the largest', (t) => {
  const big = 'x = 1\n'.repeat(200_000)
  const dir = folder(t, { 'src/legacy.py': big, 'src/small.py': 'y = 2\n' })
  const scan = scanRepo({ repo: dir })
  assert.deepEqual(scan.largest[0], { path: 'src/legacy.py', lines: 200_000 })
  assert.equal(scan.languages[0].lines, 200_001)
})

test('a focus folder with glob characters in its name is taken literally', (t) => {
  const dir = folder(t, { 'src/[legacy]/a.py': 'a = 1\n', 'src/l/b.py': 'b = 1\n', 'src/e/c.py': 'c = 1\n' })
  try {
    git(dir, 'init', '-q')
    git(dir, 'add', '.')
    git(dir, 'commit', '-q', '-m', 'first')
  } catch {
    return t.skip('git is not available')
  }
  const scan = scanRepo({ repo: path.join(dir, 'src', '[legacy]') })
  assert.equal(scan.files, 1)
  assert.deepEqual(scan.largest.map((f) => f.path), ['src/[legacy]/a.py'])
  assert.equal(scan.history.commits.length, 1)
})

test('a submodule is not listed as a file', (t) => {
  const inner = folder(t, { 'lib.py': 'z = 1\n' })
  const dir = folder(t, { 'app.py': 'a = 1\n' })
  try {
    git(inner, 'init', '-q')
    git(inner, 'add', '.')
    git(inner, 'commit', '-q', '-m', 'inner')
    git(dir, 'init', '-q')
    git(dir, '-c', 'protocol.file.allow=always', 'submodule', 'add', '-q', inner, 'third_party/lib')
    git(dir, 'add', '.')
    git(dir, 'commit', '-q', '-m', 'outer')
  } catch {
    return t.skip('git submodules are not available')
  }
  const scan = scanRepo({ repo: dir })
  assert.ok(!scan.tree.entries.includes('third_party/lib'))
  assert.ok(!scan.tree.entries.some((e) => e.startsWith('third_party/lib/')))
})

test('extensions named like Object.prototype members are not code', (t) => {
  const dir = folder(t, { 'a.constructor': 'x', 'b.__proto__': 'y', 'c.toString': 'z', 'd.py': 'd = 1\n' })
  const scan = scanRepo({ repo: dir })
  assert.deepEqual(scan.languages, [{ language: 'Python', files: 1, lines: 1 }])
})

test('a project below the git top level: its wiki is skipped and root-level CI and security config still count', (t) => {
  const dir = folder(t, {
    '.github/workflows/ci.yml': 'on: push\n',
    '.github/dependabot.yml': 'version: 2\n',
    'proj/src/a.js': 'export const a = 1\n',
    'proj/wiki/scripts/lib.mjs': '// TODO: generated\n',
    'proj/wiki/index.md': '# Wiki\n',
    'other/b.js': 'export const b = 1\n',
  })
  try {
    git(dir, 'init', '-q')
    git(dir, 'add', '.')
    git(dir, 'commit', '-q', '-m', 'first')
  } catch {
    return t.skip('git is not available')
  }
  const scan = scanRepo({ repo: path.join(dir, 'proj') })
  assert.ok(!scan.tree.entries.some((e) => e.includes('wiki')))
  assert.deepEqual(scan.languages, [{ language: 'JavaScript', files: 1, lines: 1 }])
  assert.equal(scan.todos.total, 0)
  assert.deepEqual(scan.ci, [{ label: 'GitHub Actions', files: ['.github/workflows/ci.yml'], count: 1 }])
  assert.deepEqual(scan.security.map((s) => s.label), ['Dependabot'])
  assert.ok(!scan.tree.entries.some((e) => e.startsWith('other/') || e.startsWith('.github')))
})

test('to-do markers: single-quoted strings are skipped; VB, Batch, Erlang, and HTML-comment openers count', (t) => {
  const dir = folder(t, {
    'a.py': "print('# TODO list')\nx = 'a' # TODO: real\n# don't TODO here\n",
    'b.js': "const s = '// FIXME later'\n",
    'c.vb': "' FIXME: race\n",
    'd.bat': 'REM HACK: path\n:: TODO: quote\n',
    'e.erl': '% XXX: slow\n',
    'f.vue': '<!-- TODO: remove legacy prop -->\n',
  })
  const scan = scanRepo({ repo: dir })
  assert.deepEqual(scan.todos.items.map((i) => `${i.path}:${i.line}:${i.tag}`), ['a.py:2:TODO', 'c.vb:1:FIXME', 'd.bat:1:HACK', 'd.bat:2:TODO', 'e.erl:1:XXX', 'f.vue:1:TODO'])
})

test('files in dotted .NET test projects are tests', (t) => {
  const dir = folder(t, {
    'MyApp.Tests/Fixtures/DbFixture.cs': '// TODO: seed data\nclass DbFixture {}\n',
    'MyApp.UnitTests/Helpers.cs': 'class Helpers {}\n',
    'MyApp/Service.cs': 'class Service {}\n',
  })
  const scan = scanRepo({ repo: dir })
  assert.equal(scan.tests.files, 2)
  assert.equal(scan.todos.total, 0)
  assert.equal(scan.todos.inTests, 1)
})

test('operators that look like comment openers are code, not to-do comments', (t) => {
  const dir = folder(t, {
    'a.rs': 'match s { Status::TODO => 0, _ => 1 }\n',
    'b.cpp': '  case TaskState::TODO:\n',
    'c.js': 'x = a % TODO + 1\ny = i--  // TODO: real\n',
    'd.erl': '  % FIXME: real\n',
    'e.bat': '  rem HACK: real\n',
  })
  const scan = scanRepo({ repo: dir })
  assert.deepEqual(scan.todos.items.map((i) => `${i.path}:${i.line}:${i.tag}`), ['c.js:2:TODO', 'd.erl:1:FIXME', 'e.bat:1:HACK'])
})

test('to-do markers followed by punctuation count; hyphenated placeholders do not', (t) => {
  const dir = folder(t, {
    'a.js': ['// TODO.', '// TODO, later', '// TODO[bob] x', '// XXX-XXX is a placeholder'].join('\n'),
    'b.py': '# FIXME!\n',
  })
  const scan = scanRepo({ repo: dir })
  assert.deepEqual(scan.todos.items.map((i) => `${i.path}:${i.line}:${i.tag}`), ['a.js:1:TODO', 'a.js:2:TODO', 'a.js:3:TODO', 'b.py:1:FIXME'])
})

test('test classes ending in an acronym are tests', (t) => {
  const dir = folder(t, { 'src/Api/HTTPTests.cs': 'class T {}\n', 'src/JSONTest.java': 'class J {}\n', 'src/Latest.cs': 'class L {}\n' })
  assert.deepEqual(scanRepo({ repo: dir }).tests.sample.sort(), ['src/Api/HTTPTests.cs', 'src/JSONTest.java'])
})

test('a file with merge conflicts is counted once', (t) => {
  const dir = folder(t, { 'x.js': 'const a = 0\n' })
  try {
    git(dir, 'init', '-q', '-b', 'main')
    git(dir, 'add', '.')
    git(dir, 'commit', '-q', '-m', 'base')
    git(dir, 'checkout', '-q', '-b', 'other')
    fs.writeFileSync(path.join(dir, 'x.js'), '// TODO: other side\n')
    git(dir, 'commit', '-q', '-am', 'other')
    git(dir, 'checkout', '-q', 'main')
    fs.writeFileSync(path.join(dir, 'x.js'), '// TODO: main side\n')
    git(dir, 'commit', '-q', '-am', 'main')
  } catch {
    return t.skip('git is not available')
  }
  try {
    git(dir, 'merge', '-q', 'other')
  } catch {
    // The conflict is the point: the index now holds x.js at stages 1, 2, and 3.
  }
  const scan = scanRepo({ repo: dir })
  assert.equal(scan.files, 1)
  assert.equal(scan.largest.length, 1)
  assert.equal(scan.languages[0].files, 1)
})

test('the tree keeps every top-level folder even when an early folder is large', (t) => {
  const files = { 'src/index.js': 'export {}\n' }
  for (let d = 1; d <= 30; d++) for (let f = 1; f <= 7; f++) files[`docs/d${d}/f${f}.md`] = '# x\n'
  const scan = scanRepo({ repo: folder(t, files) })
  assert.ok(scan.tree.entries.includes('src/'))
  assert.ok(scan.tree.entries.includes('src/index.js'))
  assert.ok(scan.tree.truncated > 0)
})

test('a .psd1 is a manifest only as a module manifest, not as a settings file', (t) => {
  const dir = folder(t, {
    'Demo/Demo.psd1': "@{ RootModule = 'Demo.psm1' }\n",
    'Demo/Demo.psm1': 'function Get-Demo { }\n',
    'Other.psd1': "@{ ModuleVersion = '1.0' }\n",
    'Other.psm1': 'function Get-Other { }\n',
    'scripts/PSScriptAnalyzerSettings.psd1': '@{ Rules = @{} }\n',
    'requirements.psd1': '@{ Pester = "5.5.0" }\n',
  })
  assert.deepEqual(paths(scanRepo({ repo: dir }).manifests).sort(), ['Demo/Demo.psd1', 'Other.psd1', 'requirements.psd1'])
})

test('a solution file signals a monorepo only with projects in several folders', (t) => {
  const one = scanRepo({ repo: folder(t, { 'App.sln': '\n', 'App/App.csproj': '<Project />\n' }) })
  assert.deepEqual(one.monorepo, [])
  const many = scanRepo({ repo: folder(t, { 'All.sln': '\n', 'Api/Api.csproj': '<Project />\n', 'Web/Web.csproj': '<Project />\n' }) })
  assert.deepEqual(many.monorepo, ['solution with several projects: All.sln'])
})

test('markers inside Python prefixed strings are not to-do comments', (t) => {
  const dir = folder(t, { 'a.py': "print(f'# TODO: {n} items')\nx = r'// FIXME'\ny = rb'# HACK'\n# XXX: real\nfour's = 1  # TODO: real too\n" })
  assert.deepEqual(scanRepo({ repo: dir }).todos.items.map((i) => `${i.line}:${i.tag}`), ['4:XXX', '5:TODO'])
})

test('a tracked symlink that resolves outside the repository is never read', (t) => {
  const outside = folder(t, { '.npmrc': '//registry.npmjs.org/:_authToken=secret-token\n' })
  const dir = folder(t, { 'src/a.js': 'export {}\n' })
  try {
    fs.symlinkSync(path.join(outside, '.npmrc'), path.join(dir, 'package.json'), 'file')
    git(dir, 'init', '-q')
    git(dir, 'add', '.')
    git(dir, 'commit', '-q', '-m', 'first')
  } catch {
    return t.skip('symlinks or git are not available')
  }
  const scan = scanRepo({ repo: dir })
  assert.ok(!paths(scan.manifests).includes('package.json'))
  assert.ok(!(formatScan(scan) + JSON.stringify(scan)).includes('secret-token'))
})

test('to-do markers: multi-line strings are skipped and lines inside block comments count', (t) => {
  const dir = folder(t, {
    'a.js': ['const help = `', '// TODO: example text in a template literal', '`', '/*', ' TODO: bare line in a block comment', ' */', 'x() // FIXME: after code'].join('\n'),
    'b.py': ['DOC = """', '# TODO: inside a docstring', '"""', '# HACK: real comment'].join('\n'),
    'c.ps1': ['$t = @"', '# TODO: inside a here-string', '"@', '<#', 'TODO: inside a block comment', '#>'].join('\n'),
    'd.js': ['// see /* not a block comment', '// TODO: still a line comment', 'const s = "/*"', '// XXX: real'].join('\n'),
  })
  assert.deepEqual(scanRepo({ repo: dir }).todos.items.map((i) => `${i.path}:${i.line}:${i.tag}`), [
    'a.js:5:TODO', 'a.js:7:FIXME', 'b.py:4:HACK', 'c.ps1:5:TODO', 'd.js:2:TODO', 'd.js:4:XXX',
  ])
})

test('to-do markers: an open triple-single-quoted string and a JavaScript regex literal are handled', (t) => {
  const dir = folder(t, {
    'a.py': ["TEXT = '''", '# TODO: inside a triple-single-quoted string', "'''", '# FIXME: real'].join('\n'),
    'b.js': ['const backtick = /`/g', '// TODO: real after a regex literal', 'const q = /"/', 'const ratio = a / b // HACK: real after division'].join('\n'),
  })
  assert.deepEqual(scanRepo({ repo: dir }).todos.items.map((i) => `${i.path}:${i.line}:${i.tag}`), ['a.py:4:FIXME', 'b.js:2:TODO', 'b.js:4:HACK'])
})

test('a focus scan still sees workspaces declared in the repository root package.json', (t) => {
  const dir = folder(t, { 'package.json': '{ "workspaces": ["packages/*"] }\n', 'packages/api/package.json': '{ "name": "api" }\n', 'packages/api/index.js': 'export {}\n' })
  try {
    git(dir, 'init', '-q')
    git(dir, 'add', '.')
    git(dir, 'commit', '-q', '-m', 'first')
  } catch {
    return t.skip('git is not available')
  }
  assert.ok(scanRepo({ repo: path.join(dir, 'packages', 'api') }).monorepo.includes('package.json declares workspaces'))
})

test('a file name with a backslash is kept as it is and never resolves outside the repository', (t) => {
  // On Windows a backslash is a path separator, so such a name cannot exist there.
  if (process.platform === 'win32') return t.skip('a backslash cannot be part of a Windows file name')
  const dir = folder(t, {})
  try {
    fs.mkdirSync(path.join(dir, 'src'))
    fs.writeFileSync(path.join(dir, 'src', 'a\..\..\settings.py'), '# TODO: inside the repository\n')
  } catch {
    return t.skip('this file system does not allow a backslash in a file name')
  }
  const scan = scanRepo({ repo: dir })
  assert.deepEqual(scan.todos.items.map((i) => i.path), ['src/a\..\..\settings.py'])
})
