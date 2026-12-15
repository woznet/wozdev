#Requires -Version 7.3
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Tests for Invoke-SkillEval.ps1. Each test gets a throwaway git repository with one skill, and a stub in
# place of the claude CLI, so nothing here costs money or touches the real result cache.

BeforeAll {
    $Runner = Join-Path -Path $PSScriptRoot -ChildPath '../Invoke-SkillEval.ps1'
    $Stub = Join-Path -Path $PSScriptRoot -ChildPath 'claude-stub.ps1'
    $Pwsh = (Get-Process -Id $PID).Path

    function Set-StubSkill {
        <# Writes a SKILL.md that tells the stub which score and cost to report. #>
        [CmdletBinding(SupportsShouldProcess)]
        param(
            [Parameter(Mandatory)]
            [string]$Directory,

            [Parameter(Mandatory)]
            [string]$Name,

            [string]$Score = '1.0',

            [string]$Cost = '0.10'
        )

        if ($PSCmdlet.ShouldProcess($Directory)) {
            $null = New-Item -ItemType Directory -Path $Directory -Force
            $Lines = @('---', ('name: {0}' -f $Name), 'description: Stub', '---', '', ('stub: score={0} cost={1}' -f $Score, $Cost))
            Set-Content -LiteralPath (Join-Path -Path $Directory -ChildPath 'SKILL.md') -Value $Lines
        }
    }

    function Invoke-Runner {
        <# Runs the runner in the test repository and returns its exit code, output, and benchmark. #>
        [CmdletBinding()]
        [OutputType([pscustomobject])]
        param(
            [string[]]$ArgumentList = @()
        )

        $OutDir = Join-Path -Path $TestRoot -ChildPath ('out-{0}' -f [guid]::NewGuid().ToString('N'))
        $Common = @('-Skill', 'test-skill', '-ClaudePath', $Stub, '-CacheDir', $CacheDir, '-OutDir', $OutDir)
        Push-Location -LiteralPath $Repo
        try {
            $Output = & $Pwsh -NoProfile -File $Runner @Common @ArgumentList 2>&1 | Out-String
            $ExitCode = $LASTEXITCODE
        }
        finally {
            Pop-Location
        }
        $BenchmarkFile = Join-Path -Path $OutDir -ChildPath 'benchmark.json'
        [pscustomobject]@{
            ExitCode  = $ExitCode
            Output    = $Output
            OutDir    = $OutDir
            Benchmark = if (Test-Path -LiteralPath $BenchmarkFile) { Get-Content -LiteralPath $BenchmarkFile -Raw | ConvertFrom-Json } else { $null }
        }
    }

    function Get-StubRunCount {
        [CmdletBinding()]
        [OutputType([int])]
        param()

        if (Test-Path -LiteralPath $env:STUB_LOG) {
            @(Get-Content -LiteralPath $env:STUB_LOG).Count
        }
        else {
            0
        }
    }
}

Describe 'Invoke-SkillEval' {
    BeforeEach {
        $TestRoot = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $Repo = Join-Path -Path $TestRoot -ChildPath 'repo'
        $CacheDir = Join-Path -Path $TestRoot -ChildPath 'cache'
        $SkillDir = Join-Path -Path $Repo -ChildPath 'plugins/wozdev/skills/test-skill'
        $EvalsDir = Join-Path -Path $SkillDir -ChildPath 'evals'
        $null = New-Item -ItemType Directory -Path $EvalsDir -Force
        Set-StubSkill -Directory $SkillDir -Name 'test-skill'

        $Evals = foreach ($Name in @('one', 'two')) {
            [ordered]@{ id = $Name; split = 'test'; prompt = ('Do task {0}' -f $Name); output = 'out.txt'; files = @(); assertions = @() }
        }
        [ordered]@{ skill_name = 'test-skill'; grader = 'grade.ps1'; evals = @($Evals) } |
            ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path -Path $EvalsDir -ChildPath 'evals.json')
        Set-Content -LiteralPath (Join-Path -Path $EvalsDir -ChildPath 'grade.ps1') -Value @(
            'param([string]$WorkDir, [string]$EvalJson, [switch]$Fingerprint)'
            'if ($Fingerprint) { "stub-grader"; exit 0 }'
            '$Score = [double](Get-Content -LiteralPath (Join-Path $WorkDir "out.txt") -Raw)'
            '[pscustomobject]@{ score = $Score; invalid = "" } | ConvertTo-Json -Compress'
        )
        $Spread = [ordered]@{}
        foreach ($Name in @('one', 'two')) {
            $Spread[$Name] = [ordered]@{ n = 3; score_sd = 0.01; cost_mean = 0.1; cost_sd = 0.002 }
        }
        [ordered]@{ task = [ordered]@{ score_delta = 0.01; model = 'stub-model'; items = $Spread } } |
            ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path -Path $EvalsDir -ChildPath 'noise-floor.json')

        $null = & git -C $Repo init --quiet 2>&1
        $null = & git -C $Repo add --all 2>&1
        $null = & git -C $Repo -c user.name=test -c user.email=test@example.invalid commit --quiet --message 'base' 2>&1

        $OtherPlugin = Join-Path -Path $TestRoot -ChildPath 'other-plugin'
        $OtherSkillDir = Join-Path -Path $OtherPlugin -ChildPath 'skills/other-skill'
        $null = New-Item -ItemType Directory -Path (Join-Path -Path $OtherPlugin -ChildPath '.claude-plugin') -Force
        Set-Content -LiteralPath (Join-Path -Path $OtherPlugin -ChildPath '.claude-plugin/plugin.json') -Value '{"name":"other","version":"9.9.9"}'
        Set-StubSkill -Directory $OtherSkillDir -Name 'other-skill'
        $OtherSpec = 'plugin:{0}#other-skill' -f $OtherPlugin

        $env:STUB_LOG = Join-Path -Path $TestRoot -ChildPath 'stub.log'
        $env:STUB_FAIL_ONCE = ''
    }

    AfterAll {
        Remove-Item -Path 'env:STUB_LOG', 'env:STUB_FAIL_ONCE' -ErrorAction SilentlyContinue
    }

    Context 'existing behavior' {
        It 'passes the score gate when the skill beats no skill' {
            $Result = Invoke-Runner -ArgumentList '-Runs', '2', '-Gate'

            $Result.ExitCode | Should -Be 0 -Because $Result.Output
            $Result.Output | Should -Match '(?m)^gate: pass'
            $Result.Benchmark.delta | Should -Be 0.5
        }

        It 'fails the score gate when the skill is no better than no skill' {
            Set-StubSkill -Directory $SkillDir -Name 'test-skill' -Score '0.5'

            $Result = Invoke-Runner -ArgumentList '-Runs', '2', '-Gate'

            $Result.ExitCode | Should -Be 1 -Because $Result.Output
            $Result.Output | Should -Match '(?m)^gate: fail'
        }

        It 'passes the cost gate when the skill is cheaper at the same score' {
            Set-StubSkill -Directory $SkillDir -Name 'test-skill' -Score '0.5' -Cost '0.07'

            $Result = Invoke-Runner -ArgumentList '-Runs', '2', '-Gate', '-Objective', 'cost'

            $Result.ExitCode | Should -Be 0 -Because $Result.Output
        }

        It 'reuses cached runs instead of calling claude again' {
            $null = Invoke-Runner -ArgumentList '-Runs', '1'
            $Before = Get-StubRunCount

            $Result = Invoke-Runner -ArgumentList '-Runs', '1'

            $Before | Should -Be 4
            Get-StubRunCount | Should -Be $Before
            $Result.Benchmark.spend.cached_runs | Should -Be 4
        }

        It 'retries an invalid run once and then counts the retry' {
            $env:STUB_FAIL_ONCE = Join-Path -Path $TestRoot -ChildPath 'fail-once'
            Set-Content -LiteralPath $env:STUB_FAIL_ONCE -Value 'x'

            $Result = Invoke-Runner -ArgumentList '-Runs', '1'

            $Result.ExitCode | Should -Be 0 -Because $Result.Output
            $Result.Output | Should -Match 'attempt 1 is invalid'
            $Result.Benchmark.incomplete | Should -BeFalse
            Get-StubRunCount | Should -Be 5
        }
    }

    Context 'plugin baseline' -Tag 'Plugin' {
        It 'keeps non-ASCII text in the transcript whatever the console code page is' {
            $Text = 'doesn{0}t cost {1}5' -f [char]0x2019, [char]0x20AC
            $Action = Join-Path -Path $TestRoot -ChildPath 'say.ps1'
            Set-Content -LiteralPath $Action -Value @(
                '$Line = "{{{0}type{0}:{0}assistant{0},{0}message{0}:{{{0}content{0}:[{{{0}type{0}:{0}text{0},{0}text{0}:{0}doesn{1}t cost {2}5{0}}}]}}}}" -f [char]34, [char]0x2019, [char]0x20AC'
                '$Bytes = [System.Text.Encoding]::UTF8.GetBytes("$Line`n")'
                '$Stream = [Console]::OpenStandardOutput()'
                '$Stream.Write($Bytes, 0, $Bytes.Length)'
                '$Stream.Flush()'
            )
            $OutDir = Join-Path -Path $TestRoot -ChildPath 'out-encoding'
            $Start = Join-Path -Path $TestRoot -ChildPath 'start.ps1'
            Set-Content -LiteralPath $Start -Value @(
                '[Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding(437)'
                ('& "{0}" -Skill test-skill -ClaudePath "{1}" -CacheDir "{2}" -OutDir "{3}" -Baseline skip -Runs 1 -Id one' -f $Runner, $Stub, $CacheDir, $OutDir)
            )
            $env:STUB_ACTION = $Action
            Push-Location -LiteralPath $Repo
            try {
                $Output = & $Pwsh -NoProfile -File $Start 2>&1 | Out-String
            }
            finally {
                Pop-Location
                Remove-Item -Path 'env:STUB_ACTION'
            }

            $Transcript = Get-ChildItem -Path $OutDir -Filter '*.jsonl' -Recurse | Select-Object -First 1
            $Transcript | Should -Not -BeNullOrEmpty -Because $Output
            [System.IO.File]::ReadAllText($Transcript.FullName).Contains($Text) | Should -BeTrue
        }

        It 'plans both arms in a dry run' {
            $Result = Invoke-Runner -ArgumentList '-Baseline', $OtherSpec, '-DryRun'

            $Result.ExitCode | Should -Be 0 -Because $Result.Output
            $Result.Output | Should -Match 'candidate=worktree, baseline=other@9\.9\.9#other-skill'
            Get-StubRunCount | Should -Be 0
        }

        It 'detects the baseline skill under its own name' {
            $Result = Invoke-Runner -ArgumentList '-Runs', '1', '-Baseline', $OtherSpec

            $Result.ExitCode | Should -Be 0 -Because $Result.Output
            $Baseline = $Result.Benchmark.arms | Where-Object { $_.arm -eq 'baseline' }
            $Baseline.fired_rate | Should -Be 1
            @(Get-Content -LiteralPath $env:STUB_LOG | Where-Object { $_ -eq 'other-skill' }).Count | Should -Be 2
        }

        It 'detects a baseline skill whose declared name differs from its folder' {
            Set-StubSkill -Directory $OtherSkillDir -Name 'declared-name'

            $Result = Invoke-Runner -ArgumentList '-Runs', '1', '-Baseline', $OtherSpec

            ($Result.Benchmark.arms | Where-Object { $_.arm -eq 'baseline' }).fired_rate | Should -Be 1 -Because $Result.Output
        }

        It 'names the plugin and version in the reports, not its local path' {
            $Result = Invoke-Runner -ArgumentList '-Runs', '1', '-Baseline', $OtherSpec

            $Reports = foreach ($Name in @('benchmark.json', 'benchmark.md')) {
                Get-Content -LiteralPath (Join-Path -Path $Result.OutDir -ChildPath $Name) -Raw
            }
            $Reports | Should -HaveCount 2
            foreach ($Report in $Reports) {
                $Report | Should -Match 'other@9\.9\.9#other-skill'
                $Report | Should -Not -Match 'other-plugin'
            }
        }

        It 'can measure the baseline without a candidate skill' {
            $Result = Invoke-Runner -ArgumentList '-Runs', '1', '-Candidate', 'none', '-Baseline', $OtherSpec

            $Result.ExitCode | Should -Be 0 -Because $Result.Output
            $Result.Benchmark.delta | Should -Be -0.5
        }

        It 'reuses the cache until one byte of the baseline skill changes' {
            $null = Invoke-Runner -ArgumentList '-Runs', '1', '-Baseline', $OtherSpec
            $null = Invoke-Runner -ArgumentList '-Runs', '1', '-Baseline', $OtherSpec
            $Unchanged = Get-StubRunCount
            Add-Content -LiteralPath (Join-Path -Path $OtherSkillDir -ChildPath 'SKILL.md') -Value 'x' -NoNewline

            $null = Invoke-Runner -ArgumentList '-Runs', '1', '-Baseline', $OtherSpec

            $Unchanged | Should -Be 4
            Get-StubRunCount | Should -Be 6
        }

        It 'stops before any run when <Case>' -ForEach @(
            @{ Case = 'the plugin folder is missing'; Suffix = '-missing#other-skill'; Pattern = 'has no .claude-plugin/plugin.json' }
            @{ Case = 'the plugin has no such skill'; Suffix = '#no-such-skill'; Pattern = 'has no skill named "no-such-skill"' }
            @{ Case = 'the skill name is a path'; Suffix = '#../other-skill'; Pattern = 'plugin:<path>#<skill>' }
            @{ Case = 'no skill is named'; Suffix = ''; Pattern = 'plugin:<path>#<skill>' }
        ) {
            $Result = Invoke-Runner -ArgumentList '-Baseline', ('plugin:{0}{1}' -f $OtherPlugin, $Suffix), '-DryRun'

            $Result.ExitCode | Should -Not -Be 0
            # PowerShell wraps long errors and starts each new line with a bar.
            ($Result.Output -replace '\s+(\|\s+)?', ' ') | Should -Match ([regex]::Escape($Pattern))
            Get-StubRunCount | Should -Be 0
        }
    }

    Context 'parity objective' -Tag 'Parity' {
        It '<Verdict> a candidate with <Case>' -ForEach @(
            @{ Verdict = 'passes'; Case = 'an equal score and a 30% saving'; Score = '0.8'; Cost = '0.07'; ExitCode = 0; Reason = 'gate: pass' }
            @{ Verdict = 'passes'; Case = 'a higher score at equal cost'; Score = '0.9'; Cost = '0.10'; ExitCode = 0; Reason = 'gate: pass' }
            @{ Verdict = 'fails'; Case = 'an equal score at equal cost'; Score = '0.8'; Cost = '0.10'; ExitCode = 1; Reason = 'neither better nor cheaper' }
            @{ Verdict = 'fails'; Case = 'a lower score and a 50% saving'; Score = '0.7'; Cost = '0.05'; ExitCode = 1; Reason = 'score dropped' }
        ) {
            Set-StubSkill -Directory $SkillDir -Name 'test-skill' -Score $Score -Cost $Cost
            Set-StubSkill -Directory $OtherSkillDir -Name 'other-skill' -Score '0.8' -Cost '0.10'

            $Result = Invoke-Runner -ArgumentList '-Runs', '2', '-Baseline', $OtherSpec, '-Objective', 'parity', '-Gate'

            $Result.ExitCode | Should -Be $ExitCode -Because $Result.Output
            $Report = Get-Content -LiteralPath (Join-Path -Path $Result.OutDir -ChildPath 'benchmark.md') -Raw
            ($Result.Output + $Report) | Should -Match $Reason
        }

        It 'finishes every repeat, even when scores are perfect and the gap is clear' {
            Set-StubSkill -Directory $OtherSkillDir -Name 'other-skill' -Score '0.5'

            $Result = Invoke-Runner -ArgumentList '-Runs', '3', '-Baseline', $OtherSpec, '-Objective', 'parity', '-Gate'

            $Result.Benchmark.spend.new_runs | Should -Be 12
            $Result.Benchmark.spend.stop_reason | Should -BeNullOrEmpty
        }

        It 'is refused in trigger mode' {
            $Result = Invoke-Runner -ArgumentList '-Mode', 'Trigger', '-Objective', 'parity', '-DryRun'

            $Result.ExitCode | Should -Not -Be 0
            ($Result.Output -replace '\s+', ' ') | Should -Match 'Task mode only'
        }
    }
}
