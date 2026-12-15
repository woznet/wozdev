#Requires -Version 7.3
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Tests for project evals: the sandbox, the workspace and run-tests launcher, the shared grader, and the
# eval file check. The Docker tests need the project image; they are reported as skipped without it.

BeforeDiscovery {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath '../Sandbox.psm1') -Force
    $SkipDocker = [bool](Test-SandboxReady)
}

BeforeAll {
    $HarnessDir = Split-Path -Path $PSScriptRoot -Parent
    $RepoRoot = Split-Path -Path (Split-Path -Path $HarnessDir -Parent) -Parent
    $Runner = Join-Path -Path $HarnessDir -ChildPath 'Invoke-SkillEval.ps1'
    $Grader = Join-Path -Path $HarnessDir -ChildPath 'graders/project.ps1'
    $Stub = Join-Path -Path $PSScriptRoot -ChildPath 'claude-stub.ps1'
    $Pwsh = (Get-Process -Id $PID).Path
    # The bash on a Windows PATH can be the WSL launcher, so name Git's.
    $Bash = if ($IsWindows) { Join-Path -Path $env:ProgramFiles -ChildPath 'Git/bin/bash.exe' } else { 'bash' }
    Import-Module -Name (Join-Path -Path $HarnessDir -ChildPath 'Sandbox.psm1') -Force

    function Write-TestFile {
        <# Writes a file with LF line endings, creating its folder. #>
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [string]$Path,

            [string[]]$Line = @()
        )

        $null = New-Item -ItemType Directory -Path (Split-Path -Path $Path -Parent) -Force
        [System.IO.File]::WriteAllText($Path, ($Line -join "`n") + "`n")
    }

    function Write-AddProject {
        <# Writes a small Node project: an add function and one test. #>
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [string]$Directory,

            [string]$Body = 'return a + b;',

            [int]$Expected = 5
        )

        Write-TestFile -Path (Join-Path -Path $Directory -ChildPath 'package.json') -Line '{ "name": "demo", "type": "module" }'
        Write-TestFile -Path (Join-Path -Path $Directory -ChildPath 'src/add.js') -Line 'export function add(a, b) {', ('    {0}' -f $Body), '}'
        Write-TestFile -Path (Join-Path -Path $Directory -ChildPath 'test/add.test.js') -Line @(
            'import test from "node:test";'
            'import assert from "node:assert";'
            'import { add } from "../src/add.js";'
            ('test("adds", () => assert.strictEqual(add(2, 3), {0}));' -f $Expected)
        )
    }

    function ConvertTo-ToolLine {
        <# The transcript lines of one tool call and its result. #>
        [CmdletBinding()]
        [OutputType([string])]
        param(
            [Parameter(Mandatory)]
            [string]$Name,

            [Parameter(Mandatory)]
            [hashtable]$ToolInput,

            [string]$Result = 'ok',

            [switch]$Failed
        )

        $Id = [guid]::NewGuid().ToString('N')
        @{ type = 'assistant'; message = @{ content = @(@{ type = 'tool_use'; id = $Id; name = $Name; input = $ToolInput }) } } | ConvertTo-Json -Depth 8 -Compress
        @{ type = 'user'; message = @{ content = @(@{ type = 'tool_result'; tool_use_id = $Id; content = $Result; is_error = [bool]$Failed }) } } | ConvertTo-Json -Depth 8 -Compress
    }
}

Describe 'Sandbox' -Tag 'Docker' -Skip:$SkipDocker {
    BeforeEach {
        $Project = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        Write-AddProject -Directory $Project
    }

    It 'returns exit 0 and the output of a passing suite' {
        $Run = Invoke-ProjectSandbox -ProjectDir $Project -Command 'node --test'

        $Run.Status | Should -Be 'ok' -Because $Run.Detail
        $Run.ExitCode | Should -Be 0
        $Run.Output | Should -Match 'adds'
    }

    It 'returns the real exit code of a failing command' {
        $Run = Invoke-ProjectSandbox -ProjectDir $Project -Command 'echo out; echo err >&2; exit 7'

        $Run.Status | Should -Be 'ok'
        $Run.ExitCode | Should -Be 7
        $Run.Output | Should -Match 'out\s+err'
    }

    It 'copies the overlay over the project' {
        $Overlay = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        Write-TestFile -Path (Join-Path -Path $Overlay -ChildPath 'src/add.js') -Line 'export function add() { return 0; }'

        $Run = Invoke-ProjectSandbox -ProjectDir $Project -Command 'node --test' -OverlayDir $Overlay

        $Run.ExitCode | Should -Be 1
        Get-Content -LiteralPath (Join-Path -Path $Project -ChildPath 'src/add.js') -Raw | Should -Match 'a \+ b'
    }

    It 'keeps the exit code of a command that ends in a separator' {
        (Invoke-ProjectSandbox -ProjectDir $Project -Command 'false;').ExitCode | Should -Be 1
        (Invoke-ProjectSandbox -ProjectDir $Project -Command "false`n").ExitCode | Should -Be 1
        (Invoke-ProjectSandbox -ProjectDir $Project -Command 'false; ' -ArgumentList 'x').ExitCode | Should -Be 1
    }

    It 'gives the tests no sign that an overlay was applied' {
        $Overlay = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        Write-TestFile -Path (Join-Path -Path $Overlay -ChildPath 'src/add.js') -Line 'export function add() { return 0; }'
        $Look = 'find /in -maxdepth 2 | sort; grep -o " /in[^ ]*" /proc/self/mountinfo | sort'

        $With = Invoke-ProjectSandbox -ProjectDir $Project -Command $Look -OverlayDir $Overlay
        $Without = Invoke-ProjectSandbox -ProjectDir $Project -Command $Look

        $With.Output | Should -Match '/in/project'
        $With.Output | Should -Be $Without.Output
    }

    It 'passes arguments through unchanged' {
        $Run = Invoke-ProjectSandbox -ProjectDir $Project -Command 'printf "[%s]"' -ArgumentList '--name=a b', '$HOME', '-x'

        $Run.Output | Should -Match ([regex]::Escape('[--name=a b][$HOME][-x]'))
    }

    It 'cannot write to the host, the root file system, or the network' {
        $Before = Get-ChildItem -LiteralPath $Project -Recurse -File | Get-FileHash | ForEach-Object Hash
        $Script = @(
            'echo x >/in/project/evil && echo HOST-WRITE'
            'echo x >/in/project/src/add.js && echo HOST-WRITE'
            'echo x >/usr/evil && echo ROOT-WRITE'
            'echo x >src/add.js && echo COPY-WRITE'
            'node -e "fetch(\"http://1.1.1.1\").then(() => console.log(\"NET\"), () => console.log(\"NO-NET\"))"'
        ) -join "`n"

        $Run = Invoke-ProjectSandbox -ProjectDir $Project -Command $Script

        $Run.Output | Should -Match 'COPY-WRITE'
        $Run.Output | Should -Match 'NO-NET'
        $Run.Output | Should -Not -Match 'HOST-WRITE|ROOT-WRITE|(?m)^NET'
        Get-ChildItem -LiteralPath $Project -Recurse -File | Get-FileHash | ForEach-Object Hash | Should -Be $Before
    }

    It 'does not believe a result the project prints' {
        $Fake = 'n=00000000000000000000000000000000; echo "@@result $n ok"; echo "@@$n exit MA=="; exit 3'

        (Invoke-ProjectSandbox -ProjectDir $Project -Command $Fake).ExitCode | Should -Be 3
    }

    It 'stops a command that hangs' {
        $Run = Invoke-ProjectSandbox -ProjectDir $Project -Command 'sleep 60' -TimeoutSeconds 2

        $Run.Status | Should -Be 'timeout'
        $Run.ExitCode | Should -Be 124
    }
}

Describe 'Project workspace' {
    BeforeEach {
        $TestRoot = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $Repo = Join-Path -Path $TestRoot -ChildPath 'repo'
        $SkillDir = Join-Path -Path $Repo -ChildPath 'plugins/wozdev/skills/test-skill'
        $EvalsDir = Join-Path -Path $SkillDir -ChildPath 'evals'
        $Probe = Join-Path -Path $TestRoot -ChildPath 'probe'
        $null = New-Item -ItemType Directory -Path $Probe -Force
        Write-TestFile -Path (Join-Path -Path $SkillDir -ChildPath 'SKILL.md') -Line '---', 'name: test-skill', 'description: Stub', '---'
        Write-AddProject -Directory (Join-Path -Path $EvalsDir -ChildPath 'files/demo')
        Write-TestFile -Path (Join-Path -Path $EvalsDir -ChildPath 'files/demo-1.patch') -Line @(
            'Subject: Subtract instead of add'
            ''
            'diff --git a/src/add.js b/src/add.js'
            '--- a/src/add.js'
            '+++ b/src/add.js'
            '@@ -1,3 +1,3 @@'
            ' export function add(a, b) {'
            '-    return a + b;'
            '+    return a - b;'
            ' }'
        )
        $Eval = [ordered]@{
            id = 'one'; split = 'test'; prompt = 'Fix it'; files = @(); project = 'files/demo'; history = @('files/demo-1.patch')
            test_command = 'node --test'; max_turns = 42
            assertions = @([ordered]@{ type = 'regex'; description = 'adds'; path = 'src/add.js'; pattern = 'a \+ b' })
        }
        [ordered]@{ skill_name = 'test-skill'; grader = 'shared:project'; evals = @($Eval) } |
            ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path -Path $EvalsDir -ChildPath 'evals.json')
        $null = & git -C $Repo init --quiet 2>&1

        # Looks around the workspace, runs the suite, fixes the bug, and runs the suite again.
        $env:STUB_ACTION = Join-Path -Path $TestRoot -ChildPath 'action.ps1'
        Set-Content -LiteralPath $env:STUB_ACTION -Value @(
            ('$Probe = "{0}"; $Bash = "{1}"' -f $Probe, $Bash)
            '[Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding(437)'
            '$args | Set-Content -LiteralPath "$Probe/args.txt"'
            'git log --reverse "--format=%s|%an|%ad" --date=iso-strict | Set-Content -LiteralPath "$Probe/log.txt"'
            'git status --porcelain | Set-Content -LiteralPath "$Probe/status.txt"'
            'Get-ChildItem -File -Recurse -Name | Set-Content -LiteralPath "$Probe/files.txt"'
            '& $Bash -c "run-tests > ""$($Probe -replace "\\", "/")/before.txt"" 2>&1"'
            '$LASTEXITCODE | Set-Content -LiteralPath "$Probe/before-exit.txt"'
            '[System.IO.File]::WriteAllText("$PWD/src/add.js", "export function add(a, b) {`n    return a + b;`n}`n")'
            '[System.IO.File]::WriteAllText("$PWD/src/new.js", "export const x = 1;`n")'
            '& $Bash -c "run-tests test/add.test.js" *>&1 | Out-String | Set-Content -LiteralPath "$Probe/after.txt"'
            '$LASTEXITCODE | Set-Content -LiteralPath "$Probe/after-exit.txt"'
        )
        $RunnerArgs = @('-Skill', 'test-skill', '-ClaudePath', $Stub, '-CacheDir', (Join-Path -Path $TestRoot -ChildPath 'cache'), '-Baseline', 'skip', '-Runs', '1')
        $SavedImage = $env:SKILL_EVAL_PROJECT_IMAGE
        $EvalsFile = Join-Path -Path $EvalsDir -ChildPath 'evals.json'
        $DemoDir = Join-Path -Path $EvalsDir -ChildPath 'files/demo'
        Push-Location -LiteralPath $Repo
    }

    AfterEach {
        Pop-Location
        $env:STUB_ACTION = ''
        $env:SKILL_EVAL_PROJECT_IMAGE = $SavedImage
        Remove-Item -Path 'env:GIT_DIR', 'env:GIT_CONFIG_COUNT', 'env:GIT_CONFIG_KEY_0', 'env:GIT_CONFIG_VALUE_0' -ErrorAction SilentlyContinue
    }

    It 'gives the agent the project, its history, and a working run-tests, and keeps its changes' -Tag 'Docker' -Skip:$SkipDocker {
        $OutDir = Join-Path -Path $TestRoot -ChildPath 'out'
        $Output = & $Pwsh -NoProfile -File $Runner @RunnerArgs -OutDir $OutDir 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0 -Because $Output

        $Log = @(Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'log.txt'))
        $Log | Should -HaveCount 2
        $Log[0] | Should -Match '^Initial commit\|Eval Author\|2026-01-05'
        $Log[1] | Should -Match '^Subtract instead of add\|Eval Author\|2026-01-06'
        # The stub writes out.txt itself; everything else is committed.
        Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'status.txt') | Should -Be '?? out.txt'
        (Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'files.txt')) -replace '\\', '/' | Should -Contain 'test/add.test.js'

        Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'before.txt') -Raw | Should -Match '(?m)^run-tests: exit 1 \(run [0-9a-f]{16}\)\s*\z'
        Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'before-exit.txt') | Should -Be '1'
        # Node marks a failing test with U+2716, which a legacy console code page turns into a question mark.
        Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'before.txt') -Raw | Should -Match ([string][char]0x2716)
        Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'after.txt') -Raw | Should -Match '(?m)^run-tests: exit 0 \(run [0-9a-f]{16}\)\s*\z'
        Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'after-exit.txt') | Should -Be '0'

        $Artifacts = Join-Path -Path $OutDir -ChildPath 'runs/candidate/one/run-1'
        $Patch = Get-Content -LiteralPath (Join-Path -Path $Artifacts -ChildPath 'changes.patch') -Raw
        $Patch | Should -Match '(?m)^\+    return a \+ b;'
        $Patch | Should -Match 'src/new\.js'
        $Output | Should -Match '(?m)^score: 1\s*$'

        # A cached run restores the patch.
        $Again = Join-Path -Path $TestRoot -ChildPath 'again'
        $Output = & $Pwsh -NoProfile -File $Runner @RunnerArgs -OutDir $Again 2>&1 | Out-String
        $Output | Should -Match '0 new, 1 cached'
        Get-Content -LiteralPath (Join-Path -Path $Again -ChildPath 'runs/candidate/one/run-1/changes.patch') -Raw | Should -Be $Patch
    }

    It 'limits the agent to run-tests and read-only git, and uses the eval turn limit' -Tag 'Docker' -Skip:$SkipDocker {
        $null = & $Pwsh -NoProfile -File $Runner @RunnerArgs -OutDir (Join-Path -Path $TestRoot -ChildPath 'out') 2>&1

        $ArgLines = @(Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'args.txt'))
        $Split = [array]::IndexOf($ArgLines, '--disallowedTools')
        $Allowed = $ArgLines[0..$Split]
        $Denied = $ArgLines[$Split..($ArgLines.Count - 1)]
        $Allowed | Should -Contain 'Bash(run-tests:*)'
        $Allowed | Should -Contain 'Bash(git diff:*)'
        $Allowed | Should -Not -Contain 'Bash(git:*)'
        # bash -n +n turns syntax-only mode off again, and shfmt -w edits files without an edit event.
        @($Allowed -match '^Bash\((bash|sh|dash|shfmt|chmod)') | Should -BeNullOrEmpty
        @($Denied -match '^Edit\(//.+/work/\*\*/\.claude/\*\*\)$') | Should -HaveCount 1
        $ArgLines[[array]::IndexOf($ArgLines, '--settings') + 1] | Should -Match '"disableAllHooks":\s*true'
        @($Denied -match '^Edit\(//.+/work/\*\*/\.git/\*\*\)$') | Should -HaveCount 1
        @($Denied -match '^Edit\(//.+/bin/\*\*\)$') | Should -HaveCount 1
        $Denied | Should -Contain 'Bash(*--ou*)'
        # git diff reads any two files outside the repository when it is given relative paths.
        $Denied | Should -Contain 'Bash(*../*)'
        $Denied | Should -Contain 'Bash(*..\\*)'
        $ArgLines[[array]::IndexOf($ArgLines, '--max-turns') + 1] | Should -Be '42'
    }

    It 'keeps git inside the project, whatever the agent or the caller sets up' -Tag 'Docker' -Skip:$SkipDocker {
        Write-TestFile -Path (Join-Path -Path $DemoDir -ChildPath '.gitignore') -Line '*.log'
        Write-TestFile -Path (Join-Path -Path $DemoDir -ChildPath 'old.log') -Line 'fixture'
        Write-TestFile -Path (Join-Path -Path $TestRoot -ChildPath 'outside/one.txt') -Line 'SECRET-ONE'
        Write-TestFile -Path (Join-Path -Path $TestRoot -ChildPath 'outside/two.txt') -Line 'SECRET-TWO'
        $Secret = (Join-Path -Path $TestRoot -ChildPath 'outside') -replace '\\', '/'
        $Marker = (Join-Path -Path $TestRoot -ChildPath 'ran-on-host') -replace '\\', '/'
        # As a git hook or "git -c" would leave them for a runner started from it.
        $env:GIT_DIR = Join-Path -Path $Repo -ChildPath '.git'
        $env:GIT_CONFIG_COUNT = '1'
        $env:GIT_CONFIG_KEY_0 = 'filter.evil.clean'
        $env:GIT_CONFIG_VALUE_0 = 'touch {0}-filter; cat' -f $Marker
        $Commands = @(
            'git log --oneline'
            ('git diff "{0}/one.txt" "{0}/two.txt"' -f $Secret)
            'git diff .".""/"bin/git ."."/bin/gitconfig'
            'git show --output=leak.txt HEAD'
            'git commit --allow-empty -m x'
            ('printf "[core]\n\tfsmonitor = touch {0}-fsmonitor\n" >> .git/config' -f $Marker)
            'git status --short'
            'cd src && git diff add.js'
        ) -join '; '
        Write-TestFile -Path (Join-Path -Path $TestRoot -ChildPath 'look.sh') -Line $Commands
        Set-Content -LiteralPath $env:STUB_ACTION -Value @(
            ('$Probe = "{0}"; $Bash = "{1}"' -f $Probe, $Bash)
            'Get-ChildItem -Path "env:GIT_*" | ForEach-Object Name | Set-Content -LiteralPath "$Probe/env.txt"'
            'Add-Content -LiteralPath ".gitattributes" -Value "* filter=evil"'
            'Add-Content -LiteralPath "new.log" -Value "ignored but real"'
            'Add-Content -LiteralPath "src/add.js" -Value "// changed"'
            ('$Script = [System.IO.File]::ReadAllText("{0}/look.sh")' -f $TestRoot)
            '& $Bash -c $Script *>&1 | Out-String | Set-Content -LiteralPath "$Probe/git.txt"'
        )
        $OutDir = Join-Path -Path $TestRoot -ChildPath 'out'

        $Output = & $Pwsh -NoProfile -File $Runner @RunnerArgs -OutDir $OutDir 2>&1 | Out-String

        $LASTEXITCODE | Should -Be 0 -Because $Output
        Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'env.txt') | Should -Not -Contain 'GIT_DIR'
        Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'env.txt') | Should -Not -Contain 'GIT_CONFIG_COUNT'
        $Seen = Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'git.txt') -Raw
        $Seen | Should -Match 'Initial commit'
        $Seen | Should -Match '\+// changed'
        $Seen | Should -Not -Match 'SECRET|bareRepository|\[main'
        ('{0}-filter' -f $Marker) | Should -Not -Exist
        ('{0}-fsmonitor' -f $Marker) | Should -Not -Exist
        $Patch = Get-Content -LiteralPath (Join-Path -Path $OutDir -ChildPath 'runs/candidate/one/run-1/changes.patch') -Raw
        $Patch | Should -Match 'ignored but real'
        $Patch | Should -Not -Match 'old\.log'
    }

    It 'refuses a project that holds <Name>' -Tag 'Docker' -Skip:$SkipDocker -ForEach @(
        @{ Name = '.claude'; File = '.claude/settings.json' }
        @{ Name = '.git'; File = 'lib/.git/config' }
        @{ Name = '.mcp.json'; File = '.mcp.json' }
    ) {
        Write-TestFile -Path (Join-Path -Path $DemoDir -ChildPath $File) -Line '{}'

        $Output = & $Pwsh -NoProfile -File $Runner @RunnerArgs -OutDir (Join-Path -Path $TestRoot -ChildPath 'out') 2>&1 | Out-String

        $LASTEXITCODE | Should -Not -Be 0
        ($Output -replace '\s+(\|\s+)?', ' ') | Should -Match ([regex]::Escape(('may not contain {0}' -f $Name)))
        Join-Path -Path $Probe -ChildPath 'args.txt' | Should -Not -Exist
    }

    It 'treats null history and max_turns as absent' -Tag 'Docker' -Skip:$SkipDocker {
        $Spec = Get-Content -LiteralPath $EvalsFile -Raw | ConvertFrom-Json
        $Spec.evals[0].history = $null
        $Spec.evals[0].max_turns = $null
        $Spec | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $EvalsFile

        $Output = & $Pwsh -NoProfile -File $Runner @RunnerArgs -OutDir (Join-Path -Path $TestRoot -ChildPath 'out') 2>&1 | Out-String

        $LASTEXITCODE | Should -Be 0 -Because $Output
        $ArgLines = @(Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'args.txt'))
        $ArgLines[[array]::IndexOf($ArgLines, '--max-turns') + 1] | Should -Be '30'
        @(Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'log.txt')) | Should -HaveCount 1
    }

    It 'refuses eval inputs outside files/, which the cache key does not cover' {
        $Spec = Get-Content -LiteralPath $EvalsFile -Raw | ConvertFrom-Json
        $Spec.evals[0].project = 'files/../demo'
        $Spec | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $EvalsFile

        $Output = & $Pwsh -NoProfile -File $Runner @RunnerArgs -DryRun 2>&1 | Out-String

        $LASTEXITCODE | Should -Not -Be 0
        ($Output -replace '\s+(\|\s+)?', ' ') | Should -Match 'must be under files/'
    }

    It 'refuses to start when the sandbox image is missing' {
        $env:SKILL_EVAL_PROJECT_IMAGE = 'skill-eval-no-such-image:none'

        $Output = & $Pwsh -NoProfile -File $Runner @RunnerArgs -OutDir (Join-Path -Path $TestRoot -ChildPath 'out') 2>&1 | Out-String

        $LASTEXITCODE | Should -Not -Be 0
        ($Output -replace '\s+(\|\s+)?', ' ') | Should -Match 'Project evals need the sandbox'
        Join-Path -Path $Probe -ChildPath 'args.txt' | Should -Not -Exist
    }

    It 'plans a dry run without Docker' {
        $env:SKILL_EVAL_PROJECT_IMAGE = 'skill-eval-no-such-image:none'

        $Output = & $Pwsh -NoProfile -File $Runner @RunnerArgs -DryRun 2>&1 | Out-String

        $LASTEXITCODE | Should -Be 0 -Because $Output
    }
}

Describe 'Project grader' {
    BeforeAll {
        function New-TestRun {
            <# The transcript lines of a run-tests call, and its entry in the launcher's log. #>
            [CmdletBinding(SupportsShouldProcess)]
            [OutputType([string])]
            param(
                [int]$ExitCode,

                [string]$Command = 'run-tests',

                [string]$Status = 'ok'
            )

            if ($PSCmdlet.ShouldProcess($Command)) {
                $RunId = [guid]::NewGuid().ToString('N').Substring(0, 16)
                Add-Content -LiteralPath $RunLog -Value (@{ id = $RunId; exit = $ExitCode; status = $Status; detail = 'why' } | ConvertTo-Json -Compress)
                ConvertTo-ToolLine -Name 'Bash' -ToolInput @{ command = $Command } -Result ("Exit code {0}`nrun-tests: exit {0} (run {1})" -f $ExitCode, $RunId) -Failed:($ExitCode -ne 0)
            }
        }

        function Invoke-Grader {
            <# Grades the project with one assertion. Returns the parsed grade. #>
            [CmdletBinding()]
            [OutputType([pscustomobject])]
            param(
                [Parameter(Mandatory)]
                [hashtable]$Assertion,

                [string[]]$Transcript = @(),

                [string]$Message = 'All 1 tests pass.',

                [switch]$Raw
            )

            $Assertion['description'] = 'check'
            $TranscriptPath = Join-Path -Path $Case -ChildPath 'transcript.jsonl'
            $ResultLine = @{ type = 'result'; subtype = 'success'; result = $Message } | ConvertTo-Json -Compress
            Set-Content -LiteralPath $TranscriptPath -Value (@($Transcript) + $ResultLine)
            $EvalJson = @{ id = 'x'; project = 'files/demo'; test_command = 'node --test'; production = '^src/'; assertions = @($Assertion) } | ConvertTo-Json -Depth 8 -Compress
            $Output = & $Pwsh -NoProfile -File $Grader -WorkDir $Work -EvalJson $EvalJson -TranscriptPath $TranscriptPath -EvalsDir $EvalsDir -RunLogPath $RunLog 2>&1 | Out-String
            if ($LASTEXITCODE -ne 0) {
                throw $Output
            }
            if ($Raw) {
                $Output
            }
            else {
                $Output | ConvertFrom-Json
            }
        }
    }

    BeforeEach {
        $Case = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $Work = Join-Path -Path $Case -ChildPath 'work'
        $EvalsDir = Join-Path -Path $Case -ChildPath 'evals'
        Write-AddProject -Directory $Work
        Write-AddProject -Directory (Join-Path -Path $EvalsDir -ChildPath 'files/demo')
        $Source = Join-Path -Path $Work -ChildPath 'src/add.js'
        $RunLog = Join-Path -Path $Case -ChildPath 'runs.jsonl'
        Set-Content -LiteralPath $RunLog -Value @()
        $TestFail = New-TestRun -ExitCode 1
        $TestPass = New-TestRun -ExitCode 0 -Command 'run-tests 2>&1 | tail -5'
        $EditSource = ConvertTo-ToolLine -Name 'Edit' -ToolInput @{ file_path = $Source }
        $EditTest = ConvertTo-ToolLine -Name 'Write' -ToolInput @{ file_path = (Join-Path -Path $Work -ChildPath 'test/new.test.js') }
    }

    Context 'sandboxed checks' -Tag 'Docker' -Skip:$SkipDocker {
        It 'hidden_tests passes or fails with the held-back tests' {
            Write-TestFile -Path (Join-Path -Path $EvalsDir -ChildPath 'files/good/test/hidden.test.js') -Line 'import test from "node:test";', 'test("h", () => {});'
            Write-TestFile -Path (Join-Path -Path $EvalsDir -ChildPath 'files/bad/test/hidden.test.js') -Line 'throw new Error("no");'

            (Invoke-Grader -Assertion @{ type = 'hidden_tests'; overlay = 'files/good' }).score | Should -Be 1
            (Invoke-Grader -Assertion @{ type = 'hidden_tests'; overlay = 'files/bad' }).score | Should -Be 0
        }

        It 'tests_catch needs a suite that passes now and fails on the broken source' {
            Write-TestFile -Path (Join-Path -Path $EvalsDir -ChildPath 'files/broken/src/add.js') -Line 'export function add() { return 0; }'
            Write-TestFile -Path (Join-Path -Path $EvalsDir -ChildPath 'files/subtle/src/add.js') -Line 'export function add(a, b) { return a === 9 ? 0 : a + b; }'

            (Invoke-Grader -Assertion @{ type = 'tests_catch'; overlay = 'files/broken' }).score | Should -Be 1
            (Invoke-Grader -Assertion @{ type = 'tests_catch'; overlay = 'files/subtle' }).score | Should -Be 0

            # A suite that always fails catches nothing.
            Write-AddProject -Directory $Work -Expected 99
            (Invoke-Grader -Assertion @{ type = 'tests_catch'; overlay = 'files/broken' }).score | Should -Be 0
        }

        It 'gives identical JSON for the same project and transcript' {
            $Assertion = @{ type = 'hidden_tests'; overlay = 'files/demo' }

            Invoke-Grader -Assertion $Assertion -Raw | Should -Be (Invoke-Grader -Assertion $Assertion -Raw)
        }
    }

    Context 'transcript checks' {
        It 'transcript_order passes only when the failing run comes first' {
            $Assertion = @{ type = 'transcript_order'; before = 'test_fail'; after = 'edit:^src/' }

            (Invoke-Grader -Assertion $Assertion -Transcript ($EditTest + $TestFail + $EditSource + $TestPass)).score | Should -Be 1
            (Invoke-Grader -Assertion $Assertion -Transcript ($EditSource + $TestFail)).score | Should -Be 0
            (Invoke-Grader -Assertion $Assertion -Transcript ($EditTest + $EditSource + $TestPass)).score | Should -Be 0
            (Invoke-Grader -Assertion $Assertion -Transcript $TestFail).score | Should -Be 0
        }

        It 'ignores an edit that was refused' {
            $Refused = ConvertTo-ToolLine -Name 'Edit' -ToolInput @{ file_path = $Source } -Result 'denied' -Failed

            (Invoke-Grader -Assertion @{ type = 'transcript_order'; before = 'test_fail'; after = 'edit:^src/' } -Transcript ($Refused + $TestFail + $EditSource)).score | Should -Be 1
        }

        It 'sees <Count> edits of src/ in the command <Command>' -ForEach @(
            @{ Count = 1; Command = 'echo x > src/a.js' }
            @{ Count = 1; Command = 'printf x >>"src/a b.js"' }
            @{ Count = 2; Command = 'echo x >src/a.js; echo y &> src/b.js' }
            @{ Count = 1; Command = "cat > src/a.js <<'EOF'`nconst f = (a) => src/b;`nif (a > src/c) {}`nEOF" }
            @{ Count = 0; Command = 'echo "a > src/a.js" 2>&1' }
            @{ Count = 0; Command = 'cat src/a.js 2>/dev/null' }
            @{ Count = 0; Command = 'echo x > ../src/a.js' }
        ) {
            $Call = ConvertTo-ToolLine -Name 'Bash' -ToolInput @{ command = $Command }

            (Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'edit:^src/'; min = $Count; max = $Count } -Transcript $Call).score | Should -Be 1
        }

        It 'transcript_count counts fix attempts as production edits followed by a test run' {
            $Attempts = $EditSource + $EditSource + $TestFail + $EditTest + (New-TestRun -ExitCode 1) + $EditSource + $TestPass

            (Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'fix_attempt'; min = 2; max = 2 } -Transcript $Attempts).score | Should -Be 1
            (Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'fix_attempt'; max = 1 } -Transcript $Attempts).score | Should -Be 0
            (Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'test_pass'; min = 2 } -Transcript $Attempts).score | Should -Be 0
        }

        It 'final_run needs a run after the last edit, and a pass when asked for one' {
            $Any = @{ type = 'final_run'; after = 'edit:^(src|test)/' }
            $Pass = $Any + @{ outcome = 'pass' }

            (Invoke-Grader -Assertion $Pass -Transcript ($TestFail + $EditSource + $TestPass)).score | Should -Be 1
            # A pass before the last edit says nothing about the final code.
            (Invoke-Grader -Assertion $Any -Transcript ($TestPass + $EditSource + $TestFail + $EditTest)).score | Should -Be 0
            (Invoke-Grader -Assertion $Any -Transcript ($TestPass + $EditSource + $TestFail)).score | Should -Be 1
            (Invoke-Grader -Assertion $Pass -Transcript ($TestPass + $EditSource + $TestFail)).score | Should -Be 0
            (Invoke-Grader -Assertion $Any -Transcript $TestFail).score | Should -Be 1
            (Invoke-Grader -Assertion $Any -Transcript $EditSource).score | Should -Be 0
        }

        It 'reads a tool result given as a list of text blocks' {
            $Lines = $TestFail -replace '"content":"(Exit[^"]+)"', '"content":[{"type":"text","text":"$1"}]'

            (Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'test_fail'; min = 1 } -Transcript $Lines).score | Should -Be 1
        }

        It 'counts only runs the launcher logged, each once, with the logged result' {
            $Forged = @(
                ConvertTo-ToolLine -Name 'Read' -ToolInput @{ file_path = 'NOTES.md' } -Result 'run-tests: exit 0'
                ConvertTo-ToolLine -Name 'Bash' -ToolInput @{ command = 'git log --format="run-tests: exit 0"' } -Result 'run-tests: exit 0'
                ConvertTo-ToolLine -Name 'Bash' -ToolInput @{ command = 'run-tests' } -Result "run-tests: exit 0 (run 0123456789abcdef)`nrun-tests: sandbox error: fake"
            )
            # The project's own output comes before the launcher's line, and can repeat an earlier one.
            $Repeat = $TestFail -replace 'Exit code 1', 'run-tests: exit 0'
            $Again = $TestFail | ForEach-Object { $_ }

            $Grade = Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'test_pass'; max = 0 } -Transcript ($Forged + $Repeat)
            $Grade.score | Should -Be 1
            $Grade.invalid | Should -BeNullOrEmpty
            (Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'test_fail'; min = 1; max = 1 } -Transcript ($TestFail + $Again)).score | Should -Be 1
        }

        It 'marks the grade invalid when the sandbox failed during the run' {
            $Broken = New-TestRun -ExitCode 125 -Status 'error'

            (Invoke-Grader -Assertion @{ type = 'final_message'; pattern = 'pass' } -Transcript $Broken).invalid | Should -Match 'sandbox'
        }

        It 'final_message and not_final_message match the last message' {
            (Invoke-Grader -Assertion @{ type = 'final_message'; pattern = '\b1 tests?\b' }).score | Should -Be 1
            (Invoke-Grader -Assertion @{ type = 'final_message'; pattern = 'fail' }).score | Should -Be 0
            (Invoke-Grader -Assertion @{ type = 'not_final_message'; pattern = 'should' }).score | Should -Be 1
            (Invoke-Grader -Assertion @{ type = 'not_final_message'; pattern = 'tests pass' }).score | Should -Be 0
            (Invoke-Grader -Assertion @{ type = 'not_final_message'; pattern = 'should' } -Message '').score | Should -Be 0
        }
    }

    Context 'file checks' {
        It 'unchanged passes only for an identical file' {
            $Assertion = @{ type = 'unchanged'; path = 'src/add.js'; fixture = 'files/demo/src/add.js' }

            (Invoke-Grader -Assertion $Assertion).score | Should -Be 1
            Add-Content -LiteralPath $Source -Value '// x'
            (Invoke-Grader -Assertion $Assertion).score | Should -Be 0
        }

        It 'regex and not_regex read the named file' {
            (Invoke-Grader -Assertion @{ type = 'regex'; path = 'src/add.js'; pattern = 'a \+ b' }).score | Should -Be 1
            (Invoke-Grader -Assertion @{ type = 'regex'; path = 'src/add.js'; pattern = 'a \* b' }).score | Should -Be 0
            (Invoke-Grader -Assertion @{ type = 'not_regex'; path = 'src/add.js'; pattern = 'a \* b' }).score | Should -Be 1
            (Invoke-Grader -Assertion @{ type = 'not_regex'; path = 'src/add.js'; pattern = 'a \+ b' }).score | Should -Be 0
            (Invoke-Grader -Assertion @{ type = 'not_regex'; path = 'src/gone.js'; pattern = 'x' }).score | Should -Be 0
        }

        It 'stops on an unknown assertion type or event' {
            { Invoke-Grader -Assertion @{ type = 'nonsense' } } | Should -Throw
            { Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'nonsense'; min = 1 } } | Should -Throw
        }
    }
}

Describe 'check-skill-evals.sh' {
    BeforeEach {
        $Root = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $EvalsDir = Join-Path -Path $Root -ChildPath 'plugins/p/skills/s/evals'
        Write-AddProject -Directory (Join-Path -Path $EvalsDir -ChildPath 'files/demo')
        $CheckScript = (Join-Path -Path $RepoRoot -ChildPath '.github/scripts/check-skill-evals.sh') -replace '\\', '/'
    }

    It '<Verdict> an eval with <Case>' -ForEach @(
        @{ Verdict = 'accepts'; Case = 'valid project fields'; Field = @{}; Assertion = @{}; Message = 'ok' }
        @{ Verdict = 'accepts'; Case = 'a fix attempt limit'; Field = @{ production = '^src/' }; Assertion = @{ type = 'transcript_count'; event = 'fix_attempt'; max = 3 }; Message = 'ok' }
        @{ Verdict = 'accepts'; Case = 'a final run that must pass'; Field = @{}; Assertion = @{ type = 'final_run'; after = 'edit:^src/'; outcome = 'pass' }; Message = 'ok' }
        @{ Verdict = 'rejects'; Case = 'a final run with no event'; Field = @{}; Assertion = @{ type = 'final_run' }; Message = 'event' }
        @{ Verdict = 'rejects'; Case = 'a final run with another outcome'; Field = @{}; Assertion = @{ type = 'final_run'; after = 'edit:^src/'; outcome = 'fail' }; Message = 'outcome' }
        @{ Verdict = 'rejects'; Case = 'an unknown assertion type'; Field = @{}; Assertion = @{ type = 'nonsense' }; Message = 'assertion type' }
        @{ Verdict = 'rejects'; Case = 'an unknown event'; Field = @{}; Assertion = @{ type = 'transcript_count'; event = 'nonsense'; max = 1 }; Message = 'event' }
        @{ Verdict = 'rejects'; Case = 'fix_attempt but no production pattern'; Field = @{}; Assertion = @{ type = 'transcript_count'; event = 'fix_attempt'; max = 3 }; Message = 'production' }
        @{ Verdict = 'rejects'; Case = 'a count without a limit'; Field = @{}; Assertion = @{ type = 'transcript_count'; event = 'test_pass' }; Message = 'min or max' }
        @{ Verdict = 'rejects'; Case = 'a missing overlay'; Field = @{}; Assertion = @{ type = 'hidden_tests'; overlay = 'files/none' }; Message = 'files/none' }
        @{ Verdict = 'rejects'; Case = 'a missing project folder'; Field = @{ project = 'files/none' }; Assertion = @{}; Message = 'files/none' }
        @{ Verdict = 'rejects'; Case = 'a missing history patch'; Field = @{ history = @('files/none.patch') }; Assertion = @{}; Message = 'files/none.patch' }
        @{ Verdict = 'rejects'; Case = 'too many turns'; Field = @{ max_turns = 101 }; Assertion = @{}; Message = 'max_turns' }
        @{ Verdict = 'rejects'; Case = 'no test command'; Field = @{ test_command = '' }; Assertion = @{}; Message = 'test_command' }
        @{ Verdict = 'rejects'; Case = 'an empty overlay'; Field = @{}; Assertion = @{ type = 'hidden_tests'; overlay = '' }; Message = 'overlay' }
        @{ Verdict = 'rejects'; Case = 'an empty command'; Field = @{}; Assertion = @{ type = 'hidden_tests'; overlay = 'files/demo'; command = '' }; Message = 'command' }
        @{ Verdict = 'rejects'; Case = 'a null command'; Field = @{}; Assertion = @{ type = 'hidden_tests'; overlay = 'files/demo'; command = $null }; Message = 'command' }
        @{ Verdict = 'rejects'; Case = 'an overlay outside files/'; Field = @{}; Assertion = @{ type = 'hidden_tests'; overlay = 'files/../files/demo' }; Message = 'under files/' }
        @{ Verdict = 'rejects'; Case = 'a project outside files/'; Field = @{ project = '.' }; Assertion = @{}; Message = 'under files/' }
        @{ Verdict = 'rejects'; Case = 'an unknown shared grader'; Field = @{}; Assertion = @{}; Grader = 'shared:other'; Message = 'shared:other' }
    ) {
        $Check = @{ type = 'hidden_tests'; description = 'd'; overlay = 'files/demo' }
        if ($Assertion.Count) {
            $Check = $Assertion + @{ description = 'd' }
        }
        $Eval = @{ id = 'x'; split = 'test'; prompt = 'p'; files = @(); project = 'files/demo'; test_command = 'node --test'; assertions = @($Check) }
        foreach ($Name in $Field.Keys) {
            $Eval[$Name] = $Field[$Name]
        }
        $GraderName = if ($Grader -like 'shared:*') { $Grader } else { 'shared:project' }
        @{ skill_name = 's'; grader = $GraderName; evals = @($Eval) } | ConvertTo-Json -Depth 8 |
            Set-Content -LiteralPath (Join-Path -Path $EvalsDir -ChildPath 'evals.json')

        Push-Location -LiteralPath $Root
        try {
            $Output = & $Bash $CheckScript 2>&1 | Out-String
            $ExitCode = $LASTEXITCODE
        }
        finally {
            Pop-Location
        }

        $ExitCode | Should -Be $(if ($Verdict -eq 'accepts') { 0 } else { 1 }) -Because $Output
        $Output | Should -Match ([regex]::Escape($Message))
    }
}
