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
        Push-Location -LiteralPath $Repo
    }

    AfterEach {
        Pop-Location
        $env:STUB_ACTION = ''
        $env:SKILL_EVAL_PROJECT_IMAGE = $SavedImage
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

        Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'before.txt') -Raw | Should -Match '(?m)^run-tests: exit 1\s*\z'
        Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'before-exit.txt') | Should -Be '1'
        # Node marks a failing test with U+2716, which a legacy console code page turns into a question mark.
        Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'before.txt') -Raw | Should -Match ([string][char]0x2716)
        Get-Content -LiteralPath (Join-Path -Path $Probe -ChildPath 'after.txt') -Raw | Should -Match '(?m)^run-tests: exit 0\s*\z'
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
        @($Denied -match '^Edit\(//.+/work/\*\*/\.git/\*\*\)$') | Should -HaveCount 1
        @($Denied -match '^Edit\(//.+/bin/\*\*\)$') | Should -HaveCount 1
        $Denied | Should -Contain 'Bash(*--ou*)'
        # git diff reads any two files outside the repository when it is given relative paths.
        $Denied | Should -Contain 'Bash(*../*)'
        $Denied | Should -Contain 'Bash(*..\\*)'
        $ArgLines[[array]::IndexOf($ArgLines, '--max-turns') + 1] | Should -Be '42'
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
            $Output = & $Pwsh -NoProfile -File $Grader -WorkDir $Work -EvalJson $EvalJson -TranscriptPath $TranscriptPath -EvalsDir $EvalsDir 2>&1 | Out-String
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
        $TestFail = ConvertTo-ToolLine -Name 'Bash' -ToolInput @{ command = 'run-tests' } -Result "Exit code 1`nboom`nrun-tests: exit 1" -Failed
        $TestPass = ConvertTo-ToolLine -Name 'Bash' -ToolInput @{ command = 'run-tests 2>&1 | tail -5' } -Result "ok`nrun-tests: exit 0"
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
            $Attempts = $EditSource + $EditSource + $TestFail + $EditTest + $TestFail + $EditSource + $TestPass

            (Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'fix_attempt'; min = 2; max = 2 } -Transcript $Attempts).score | Should -Be 1
            (Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'fix_attempt'; max = 1 } -Transcript $Attempts).score | Should -Be 0
            (Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'test_pass'; min = 2 } -Transcript $Attempts).score | Should -Be 0
        }

        It 'reads a tool result given as a list of text blocks' {
            $Lines = $TestFail -replace '"content":"(Exit[^"]+)"', '"content":[{"type":"text","text":"$1"}]'

            (Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'test_fail'; min = 1 } -Transcript $Lines).score | Should -Be 1
        }

        It 'ignores run-tests text that no run-tests call printed' {
            $Quoted = ConvertTo-ToolLine -Name 'Read' -ToolInput @{ file_path = 'NOTES.md' } -Result 'run-tests: exit 0'

            (Invoke-Grader -Assertion @{ type = 'transcript_count'; event = 'test_pass'; min = 1 } -Transcript $Quoted).score | Should -Be 0
        }

        It 'marks the grade invalid when the sandbox failed during the run' {
            $Broken = ConvertTo-ToolLine -Name 'Bash' -ToolInput @{ command = 'run-tests' } -Result 'run-tests: sandbox error: docker engine not running' -Failed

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
        @{ Verdict = 'rejects'; Case = 'an unknown assertion type'; Field = @{}; Assertion = @{ type = 'nonsense' }; Message = 'assertion type' }
        @{ Verdict = 'rejects'; Case = 'an unknown event'; Field = @{}; Assertion = @{ type = 'transcript_count'; event = 'nonsense'; max = 1 }; Message = 'event' }
        @{ Verdict = 'rejects'; Case = 'fix_attempt but no production pattern'; Field = @{}; Assertion = @{ type = 'transcript_count'; event = 'fix_attempt'; max = 3 }; Message = 'production' }
        @{ Verdict = 'rejects'; Case = 'a count without a limit'; Field = @{}; Assertion = @{ type = 'transcript_count'; event = 'test_pass' }; Message = 'min or max' }
        @{ Verdict = 'rejects'; Case = 'a missing overlay'; Field = @{}; Assertion = @{ type = 'hidden_tests'; overlay = 'files/none' }; Message = 'files/none' }
        @{ Verdict = 'rejects'; Case = 'a missing project folder'; Field = @{ project = 'files/none' }; Assertion = @{}; Message = 'files/none' }
        @{ Verdict = 'rejects'; Case = 'a missing history patch'; Field = @{ history = @('files/none.patch') }; Assertion = @{}; Message = 'files/none.patch' }
        @{ Verdict = 'rejects'; Case = 'too many turns'; Field = @{ max_turns = 101 }; Assertion = @{}; Message = 'max_turns' }
        @{ Verdict = 'rejects'; Case = 'no test command'; Field = @{ test_command = '' }; Assertion = @{}; Message = 'test_command' }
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
