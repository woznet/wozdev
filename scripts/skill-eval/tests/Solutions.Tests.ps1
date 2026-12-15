#Requires -Version 7.3
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Proves that every project eval can tell good work from bad. Each eval has a file in solutions/ with a good
# solution and one or more bad ones: the files written, the test runs made, and the last message. All are
# replayed with real test runs in the sandbox, and graded. The good one must score 1.0, and each bad one must
# fail exactly the checks it lists, so a check that can never fail shows up here.

BeforeDiscovery {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath '../Sandbox.psm1') -Force
    $SkipDocker = [bool](Test-SandboxReady)
    $SkillsDir = Join-Path -Path $PSScriptRoot -ChildPath '../../../plugins/wozdev/skills'
    $Cases = foreach ($File in (Get-ChildItem -Path (Join-Path -Path $SkillsDir -ChildPath '*/evals/evals.json'))) {
        $Spec = Get-Content -LiteralPath $File.FullName -Raw | ConvertFrom-Json
        if ($Spec.grader -eq 'shared:project') {
            foreach ($Eval in $Spec.evals) {
                $SolutionFile = Join-Path -Path $PSScriptRoot -ChildPath ('solutions/{0}/{1}.json' -f $Spec.skill_name, $Eval.id)
                $Solutions = Get-Content -LiteralPath $SolutionFile -Raw | ConvertFrom-Json
                $BadCases = @($Solutions.bad | ForEach-Object { @{ Name = $_.name; Bad = $_ } })
                @{ Skill = $Spec.skill_name; Id = $Eval.id; Eval = $Eval; EvalsDir = $File.DirectoryName; Good = $Solutions.good; BadCases = $BadCases }
            }
        }
    }
}

BeforeAll {
    $Grader = Join-Path -Path $PSScriptRoot -ChildPath '../graders/project.ps1'
    $Pwsh = (Get-Process -Id $PID).Path
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath '../Sandbox.psm1') -Force

    function Invoke-Solution {
        <# Replays one solution in a fresh copy of the project. Returns its grade. #>
        [CmdletBinding()]
        [OutputType([pscustomobject])]
        param(
            [Parameter(Mandatory)]
            [pscustomobject]$Solution,

            [Parameter(Mandatory)]
            [pscustomobject]$Eval,

            [Parameter(Mandatory)]
            [string]$EvalsDir
        )

        $Root = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $Work = Join-Path -Path $Root -ChildPath 'work'
        $null = New-Item -ItemType Directory -Path $Work -Force
        Get-ChildItem -LiteralPath (Join-Path -Path $EvalsDir -ChildPath $Eval.project) -Force | Copy-Item -Destination $Work -Recurse
        if ($Eval.PSObject.Properties['history']) {
            $null = & git -C $Work init --quiet 2>&1
            foreach ($Patch in $Eval.history) {
                $Message = & git -C $Work apply (Join-Path -Path $EvalsDir -ChildPath $Patch) 2>&1 | Out-String
                $LASTEXITCODE | Should -Be 0 -Because $Message
            }
        }

        $RunLog = Join-Path -Path $Root -ChildPath 'runs.jsonl'
        $null = New-Item -ItemType File -Path $RunLog
        $Number = 0
        $Transcript = foreach ($Step in $Solution.steps) {
            $Number++
            if ($Step.PSObject.Properties['run']) {
                $Run = Invoke-ProjectSandbox -ProjectDir $Work -Command $Eval.test_command
                $Run.ExitCode | Should -Be $Step.run -Because ('step {0} says so: {1}' -f $Number, $Run.Output)
                $RunId = '{0:x16}' -f $Number
                Add-Content -LiteralPath $RunLog -Value ([ordered]@{ id = $RunId; exit = $Run.ExitCode; status = $Run.Status; detail = '' } | ConvertTo-Json -Compress)
                $Call = @{ name = 'Bash'; input = @{ command = 'run-tests' } }
                $Text = 'run-tests: exit {0} (run {1})' -f $Run.ExitCode, $RunId
            }
            else {
                $Target = Join-Path -Path $Work -ChildPath $Step.file
                $null = New-Item -ItemType Directory -Path (Split-Path -Path $Target -Parent) -Force
                [System.IO.File]::WriteAllText($Target, ($Step.write -join "`n") + "`n")
                $Call = @{ name = 'Write'; input = @{ file_path = $Target } }
                $Text = 'ok'
            }
            @{ type = 'assistant'; message = @{ content = @($Call + @{ type = 'tool_use'; id = ('t{0}' -f $Number) }) } } | ConvertTo-Json -Depth 8 -Compress
            @{ type = 'user'; message = @{ content = @(@{ type = 'tool_result'; tool_use_id = ('t{0}' -f $Number); content = $Text }) } } | ConvertTo-Json -Depth 8 -Compress
        }
        $TranscriptPath = Join-Path -Path $Root -ChildPath 'transcript.jsonl'
        Set-Content -LiteralPath $TranscriptPath -Value (@($Transcript) + (@{ type = 'result'; result = $Solution.message } | ConvertTo-Json -Compress))

        $Output = & $Pwsh -NoProfile -File $Grader -WorkDir $Work -EvalJson ($Eval | ConvertTo-Json -Depth 10 -Compress) -TranscriptPath $TranscriptPath -EvalsDir $EvalsDir -RunLogPath $RunLog 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0 -Because $Output
        $Output | ConvertFrom-Json
    }
}

Describe 'Solutions' -Tag 'Docker' -Skip:$SkipDocker {
    Context '<Skill>/<Id>' -ForEach $Cases {
        It 'gives the good solution a full score' {
            $Grade = Invoke-Solution -Solution $Good -Eval $Eval -EvalsDir $EvalsDir

            $Grade.invalid | Should -BeNullOrEmpty
            @($Grade.results | Where-Object { $_.status -ne 'pass' } | ForEach-Object { '{0} ({1})' -f $_.description, $_.detail }) | Should -BeNullOrEmpty
            $Grade.score | Should -Be 1
        }

        It 'fails "<Name>" on exactly the checks it should fail' -ForEach $BadCases {
            $Grade = Invoke-Solution -Solution $Bad -Eval $Eval -EvalsDir $EvalsDir

            $Grade.invalid | Should -BeNullOrEmpty
            $Grade.score | Should -BeLessThan 1
            $Failed = @($Grade.results | Where-Object { $_.status -eq 'fail' } | ForEach-Object description | Sort-Object)
            ($Failed -join '; ') | Should -Be (@($Bad.fails | Sort-Object) -join '; ')
        }
    }
}
