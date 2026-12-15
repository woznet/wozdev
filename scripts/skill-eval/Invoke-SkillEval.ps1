<#
    .SYNOPSIS
    Benchmarks a wozdev skill against a baseline with repeated headless Claude Code runs, and gates the result.

    .DESCRIPTION
    Runs every eval of a skill Runs times in each arm: the candidate (by default the skill in the working
    tree) and the baseline (no skill, the skill at a git ref, or a skill from another plugin). Each run
    happens in a fresh temp
    directory outside the repository, with only the eval's prompt and input files. The skill is loaded
    through --plugin-dir as a throwaway plugin named skill-eval. --setting-sources project keeps the user's
    installed plugins and settings out of the run. Graders and expected results never enter the run
    directory.

    Task mode grades each run with the skill's evals/grade.ps1, or with graders/project.ps1 when evals.json
    names the grader shared:project. An eval with a "project" folder gives the agent a small project with
    git history and a run-tests command, which runs the tests in a Docker sandbox. Trigger mode checks whether the skill
    was invoked for each query in evals/trigger-evals.json.

    Writes benchmark.json and benchmark.md (mean, stddev, per-eval scores, skill-fired rate, tokens, time,
    cost) to OutDir, and prints "score: <candidate mean>" as the last line, so the autoresearch meter can
    read it.

    With -Gate, the candidate passes only when all three hold:
    - it beats the baseline by more than the noise floor in evals/noise-floor.json;
    - the skill fired in at least 80% of the candidate's task runs;
    - no eval's mean score dropped by more than twice the noise floor (one eval is noisier than the mean).
    The script exits 1 when the gate fails.

    With -WriteNoiseFloor, an A/A run (the candidate and the baseline are the same version) records the
    noise floor in evals/noise-floor.json. When both arms are the same skill content, only one arm runs
    and the floor is two standard errors of a difference, estimated from run-to-run variance within each
    eval. Otherwise it is the larger of the observed gap and two standard errors of the per-eval paired
    differences. Either way it is at least 0.01.

    Spending is cut in five ways, so a run never pays for an answer it already has:
    - Rounds: runs go round by round (every eval once in every arm, then again), so the early-stop rules
      below can act before all repeats are spent.
    - Saturation: once an eval has scored a perfect 1.0 in its first SaturationRuns runs in an arm, its
      remaining repeats in that arm are skipped. A perfect eval has no variance left to measure.
    - Result cache: every graded run is stored under a key made of the skill's content, the eval, the
      grader, the fixtures, the model, and the mode. Identical runs are reused instead of repeated, so an
      unchanged baseline costs nothing after the first time, two arms with the same content share runs,
      and an interrupted benchmark resumes where it stopped.
    - Decided gate: with -Gate, from round 2 on, the run stops as soon as the pass or fail verdict can no
      longer change (the gap is more than two standard errors from the noise floor).
    - Budget: new runs stop once their cost reaches MaxCostUsd. The benchmark is marked incomplete and a
      gate fails.
    The summary also prints "ceiling: true" when the candidate scored 1.0 on every eval: the evals can no
    longer show an improvement, so an improvement loop should stop instead of climbing.

    .PARAMETER Skill
    The skill folder name under <PluginPath>/skills, such as writing-shell.

    .PARAMETER Mode
    Task (default) runs evals.json; Trigger runs trigger-evals.json.

    .PARAMETER Split
    train, test, or all (default). Improvement loops climb on train and gate on test.

    .PARAMETER Runs
    Repeats per eval per arm, 1 to 20. Default 3.

    .PARAMETER Candidate
    worktree (default), none, or a git ref (branch, tag, or commit) to read the skill from.

    .PARAMETER Baseline
    none (default: no skill), skip (no baseline arm), worktree, a git ref, or plugin:<path>#<skill> for a
    skill in another plugin's folder. Only that one skill is loaded, so its references to the plugin's
    other skills, agents, and hooks do nothing. Reports name the plugin and its version, not the path.

    .PARAMETER Id
    Run only these eval IDs (Task mode) or query indexes (Trigger mode). A comma-separated string works too.

    .PARAMETER OutDir
    Where benchmark files and per-run artifacts go. Default: a new folder under the system temp directory.

    .PARAMETER Gate
    Apply the gate and exit 1 when it fails.

    .PARAMETER WriteNoiseFloor
    Record this run's candidate-vs-baseline gap as the noise floor. Use it on an A/A run.

    .PARAMETER Model
    Passed to claude --model.

    .PARAMETER TimeoutSeconds
    Per-run limit, 30 to 7200. Default 600.

    .PARAMETER ClaudePath
    The claude executable, or a .ps1 stub for testing the harness. Default claude.

    .PARAMETER PluginPath
    The plugin folder, relative to the repository root. Default plugins/wozdev.

    .PARAMETER SaturationRuns
    Skip an eval's remaining repeats in an arm once its first SaturationRuns runs all scored 1.0. 0 turns
    this off. Default 2.

    .PARAMETER MaxCostUsd
    Stop starting new runs once their total cost reaches this many US dollars. 0 means no limit. Default 25.

    .PARAMETER Objective
    What the gate rewards. score (default): a higher score. cost: a lower cost per run, the price-weighted
    token use the CLI reports, while the score holds. With cost, the gate passes when the candidate saves more
    than the cost noise floor (a fraction, averaged per eval), its score does not drop by more than the score
    noise floor, no eval regresses, and the skill fires. Raw token totals are reported but not gated on,
    because cheap cache reads dominate them. parity: as good as the baseline, and better or cheaper. It
    passes when the score does not drop by more than the score noise floor, either the score gain or the
    cost saving beats its own noise floor, no eval regresses, and the skill fires. It never stops early,
    because perfect scores still carry cost information. cost and parity apply to Task mode only.

    .PARAMETER NoiseFloorFile
    The noise-floor file to read and write. Default: the skill's evals/noise-floor.json.

    .PARAMETER NoCache
    Ignore the result cache: run everything fresh and do not store results.

    .PARAMETER CacheDir
    Where cached results live. Default: skill-eval/cache under the local application data folder.

    .PARAMETER NoEarlyStop
    Keep running every round even when the gate verdict is already decided.

    .PARAMETER DryRun
    List the planned runs and exit without calling claude.

    .EXAMPLE
    pwsh -NoProfile -File scripts/skill-eval/Invoke-SkillEval.ps1 -Skill writing-shell -DryRun
    Shows how many runs a full with-skill vs no-skill benchmark would make.

    .EXAMPLE
    pwsh -NoProfile -File scripts/skill-eval/Invoke-SkillEval.ps1 -Skill writing-shell -Candidate main -Baseline main -WriteNoiseFloor
    A/A run that records the noise floor.

    .EXAMPLE
    pwsh -NoProfile -File scripts/skill-eval/Invoke-SkillEval.ps1 -Skill writing-shell -Split test -Baseline main -Gate
    Gates the working-tree skill against main on the held-out evals.

    .EXAMPLE
    pwsh -NoProfile -File scripts/skill-eval/Invoke-SkillEval.ps1 -Skill writing-shell -Split test -Objective parity -Gate -Baseline "plugin:../other-plugin#shell-scripts"
    Gates the skill against another plugin's skill: at least as good, and better or cheaper.

    .OUTPUTS
    System.String. Summary lines ending with "score: <value>" (and "gate: pass|fail" with -Gate).
#>
#Requires -Version 7.3
[CmdletBinding()]
[OutputType([string])]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[a-z0-9][a-z0-9-]*$')]
    [string]$Skill,

    [ValidateSet('Task', 'Trigger')]
    [string]$Mode = 'Task',

    [ValidateSet('score', 'cost', 'parity')]
    [string]$Objective = 'score',

    [string]$NoiseFloorFile,

    [ValidateSet('train', 'test', 'all')]
    [string]$Split = 'all',

    [ValidateRange(1, 20)]
    [int]$Runs = 3,

    [ValidateNotNullOrEmpty()]
    [string]$Candidate = 'worktree',

    [ValidateNotNullOrEmpty()]
    [string]$Baseline = 'none',

    [string[]]$Id,

    [string]$OutDir,

    [switch]$Gate,

    [switch]$WriteNoiseFloor,

    [string]$Model,

    [ValidateRange(30, 7200)]
    [int]$TimeoutSeconds = 600,

    [ValidateNotNullOrEmpty()]
    [string]$ClaudePath = 'claude',

    [ValidateNotNullOrEmpty()]
    [string]$PluginPath = 'plugins/wozdev',

    [ValidateRange(0, 20)]
    [int]$SaturationRuns = 2,

    [ValidateRange(0, 10000)]
    [double]$MaxCostUsd = 25,

    [switch]$NoCache,

    [string]$CacheDir,

    [switch]$NoEarlyStop,

    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$InformationPreference = 'Continue'

Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'Sandbox.psm1')

$FileTools = @('Read', 'Write', 'Edit', 'Glob', 'Grep', 'Skill')
$TaskTools = $FileTools + @('Bash(shfmt:*)', 'Bash(shellcheck:*)', 'Bash(bash -n:*)', 'Bash(sh -n:*)', 'Bash(dash -n:*)', 'Bash(chmod:*)')
# bash -n +n turns syntax-only mode off again, which would run the script on the host.
$ShellDeniedTools = @('Bash(bash * +*)', 'Bash(sh * +*)', 'Bash(dash * +*)')
# A project eval allows its test command and git commands that only read, in place of the shell tools.
$ProjectTools = $FileTools + @('Bash(run-tests)', 'Bash(run-tests:*)', 'Bash(git status)', 'Bash(git status:*)', 'Bash(git log)', 'Bash(git log:*)', 'Bash(git show)', 'Bash(git show:*)', 'Bash(git diff)', 'Bash(git diff:*)')
# The git wrapper (project-git.sh) refuses the first two itself; the rules stand in case a shell finds the
# real git first. They let git write or read any file (--output, --no-index). The rest change files
# without the edit tools, which would hide the change from the grader's transcript checks. Rules do not see
# redirections, so the grader finds those in the command itself.
$ProjectDeniedTools = @('Bash(*--ou*)', 'Bash(*--no-i*)', 'PowerShell', 'Bash(sed:*)', 'Bash(tee:*)', 'Bash(cp:*)', 'Bash(mv:*)', 'Bash(rm:*)')
$DefaultMaxTurns = 30
$DefaultNoiseFloor = 0.05
$MinimumNoiseFloor = 0.01
# Cost floors are fractions of the baseline's cost per run: 0.10 is a 10% saving.
$DefaultCostFloor = 0.10
$MinimumCostFloor = 0.02
$MinimumFiredRate = 0.8
# Bump when a change to this script would make old cached results incomparable.
# 4: runs may no longer use relative paths or bash +n to get around the permission rules.
$HarnessVersion = 4

function Get-ContentHash {
    <# SHA-256 over the relative paths and bytes of the given files and folders, ignoring ExcludeName folders. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string[]]$Path = @(),

        [string[]]$Text = @(),

        [string[]]$ExcludeName = @()
    )

    $Builder = [System.Text.StringBuilder]::new()
    foreach ($Item in $Text) {
        $null = $Builder.Append($Item).Append("`n")
    }
    foreach ($Root in $Path) {
        if (Test-Path -LiteralPath $Root -PathType Leaf) {
            $Files = @(Get-Item -LiteralPath $Root)
            $Base = Split-Path -Path $Root -Parent
        }
        else {
            $Files = @(Get-ChildItem -LiteralPath $Root -File -Recurse -Force | Where-Object {
                    $Relative = [System.IO.Path]::GetRelativePath($Root, $_.FullName) -replace '\\', '/'
                    -not ($ExcludeName | Where-Object { $Relative -like ('{0}/*' -f $_) })
                })
            $Base = $Root
        }
        foreach ($File in ($Files | Sort-Object -Property FullName)) {
            $Relative = [System.IO.Path]::GetRelativePath($Base, $File.FullName) -replace '\\', '/'
            $null = $Builder.Append($Relative).Append(':').Append((Get-FileHash -LiteralPath $File.FullName).Hash).Append("`n")
        }
    }
    $Bytes = [System.Text.Encoding]::UTF8.GetBytes($Builder.ToString())
    [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Read-CacheRecord {
    <# Returns the cached run records for a key, oldest first. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string]$Directory,

        [Parameter(Mandatory)]
        [string]$Key
    )

    if (-not $Directory) {
        return
    }
    $File = Join-Path -Path $Directory -ChildPath ('{0}.jsonl' -f $Key)
    if (Test-Path -LiteralPath $File) {
        foreach ($Line in [System.IO.File]::ReadAllLines($File)) {
            if ($Line.Trim()) {
                $Line | ConvertFrom-Json
            }
        }
    }
}

function Add-CacheRecord {
    <# Appends one run record to the cache file for a key. #>
    [CmdletBinding()]
    param(
        [string]$Directory,

        [Parameter(Mandatory)]
        [string]$Key,

        [Parameter(Mandatory)]
        [pscustomobject]$Record
    )

    if (-not $Directory) {
        return
    }
    $File = Join-Path -Path $Directory -ChildPath ('{0}.jsonl' -f $Key)
    [System.IO.File]::AppendAllText($File, ($Record | ConvertTo-Json -Compress) + "`n")
}

function Get-GateDecision {
    <# Returns pass or fail once the verdict cannot change with more runs, otherwise $null. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [object[]]$Record = @(),

        [Parameter(Mandatory)]
        [double]$Floor,

        [ValidateSet('score', 'cost')]
        [string]$Objective = 'score',

        # The score floor: the cost gate's score tolerance and the per-eval regression limit (twice it).
        [double]$ScoreFloor = $Floor,

        # The candidate's skill-fired rate must reach this before a pass is called; 0 skips the check.
        [double]$MinimumFired = 0
    )

    $Gains = [System.Collections.Generic.List[double]]::new()
    $ScoreDeltas = [System.Collections.Generic.List[double]]::new()
    $WithinVariance = 0.0
    foreach ($Group in ($Record | Group-Object -Property item)) {
        $CandidateRuns = @($Group.Group | Where-Object { $_.arm -eq 'candidate' })
        $BaselineRuns = @($Group.Group | Where-Object { $_.arm -eq 'baseline' })
        if (-not ($CandidateRuns.Count -and $BaselineRuns.Count)) {
            continue
        }
        $ScoreDeltas.Add(($CandidateRuns.score | Measure-Object -Average).Average - ($BaselineRuns.score | Measure-Object -Average).Average)
        $Field = if ($Objective -eq 'cost') { 'cost' } else { 'score' }
        $CandidateStat = Get-Stat -Value ([double[]]@($CandidateRuns.$Field))
        $BaselineStat = Get-Stat -Value ([double[]]@($BaselineRuns.$Field))
        if ($Objective -eq 'cost') {
            if ($BaselineStat.mean -le 0) {
                continue
            }
            $Gains.Add(($BaselineStat.mean - $CandidateStat.mean) / $BaselineStat.mean)
            $Scale = [math]::Pow($BaselineStat.mean, 2)
        }
        else {
            $Gains.Add($ScoreDeltas[-1])
            $Scale = 1.0
        }
        # Repeat-to-repeat spread within each eval, so a few identical early runs cannot look certain.
        $WithinVariance += ([math]::Pow($CandidateStat.stddev, 2) / $CandidateStat.n + [math]::Pow($BaselineStat.stddev, 2) / $BaselineStat.n) / $Scale
    }
    if ($Gains.Count -lt 2) {
        return
    }
    $Stat = Get-Stat -Value $Gains.ToArray()
    $BetweenError = $Stat.stddev / [math]::Sqrt($Stat.n)
    $WithinError = [math]::Sqrt($WithinVariance) / $Stat.n
    $StandardError = [math]::Max($BetweenError, $WithinError)
    $ScoreDelta = ($ScoreDeltas | Measure-Object -Average).Average

    if ($Stat.mean + (2 * $StandardError) -le $Floor) {
        return 'fail'
    }
    if ($Objective -eq 'cost' -and $ScoreDelta -lt -2 * $ScoreFloor) {
        # A clear score drop fails a cost gate however much it saves.
        return 'fail'
    }

    # A pass is called only when every condition of the final gate already holds.
    $Fired = @($Record | Where-Object { $_.arm -eq 'candidate' })
    $FiredRate = if ($Fired.Count) { @($Fired | Where-Object { $_.fired }).Count / $Fired.Count } else { 0 }
    $ScoreHolds = ($Objective -ne 'cost') -or ($ScoreDelta -ge -$ScoreFloor)
    $NoRegression = ($ScoreDeltas | Measure-Object -Minimum).Minimum -ge -2 * $ScoreFloor
    if ($Stat.mean - (2 * $StandardError) -gt $Floor -and $ScoreHolds -and $NoRegression -and $FiredRate -ge $MinimumFired) {
        'pass'
    }
}

function Get-NoiseFloor {
    <# The score and cost floors for the evals and run counts at hand, from per-eval spreads in the noise file. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        # Per-eval entries from noise-floor.json: score_sd, cost_mean, cost_sd.
        [Parameter(Mandatory)]
        [hashtable]$Spread,

        # Per-eval run counts in each arm: @{ <item> = @(<candidate n>, <baseline n>) }.
        [Parameter(Mandatory)]
        [hashtable]$Count
    )

    $ScoreVariance = 0.0
    $CostVariance = 0.0
    foreach ($Key in $Count.Keys) {
        $Entry = $Spread[$Key]
        $Inverse = (1.0 / [math]::Max(1, $Count[$Key][0])) + (1.0 / [math]::Max(1, $Count[$Key][1]))
        $ScoreVariance += [math]::Pow([double]$Entry.score_sd, 2) * $Inverse
        if ([double]$Entry.cost_mean -gt 0) {
            $CostVariance += [math]::Pow([double]$Entry.cost_sd / [double]$Entry.cost_mean, 2) * $Inverse
        }
    }
    $Items = [math]::Max(1, $Count.Count)
    [pscustomobject]@{
        score = [math]::Round([math]::Max(2 * [math]::Sqrt($ScoreVariance) / $Items, $MinimumNoiseFloor), 4)
        cost  = [math]::Round([math]::Max(2 * [math]::Sqrt($CostVariance) / $Items, $MinimumCostFloor), 4)
    }
}

function Get-GateFloor {
    <# The floors for the runs recorded so far: from per-eval spreads when there are any, else the defaults. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [object[]]$Record = @(),

        [hashtable]$Spread
    )

    if (-not $Spread) {
        return [pscustomobject]@{ score = $DefaultNoiseFloor; cost = $DefaultCostFloor }
    }
    $Count = @{}
    foreach ($Group in ($Record | Group-Object -Property item)) {
        $Count[$Group.Name] = @(
            @($Group.Group | Where-Object { $_.arm -eq 'candidate' }).Count
            @($Group.Group | Where-Object { $_.arm -eq 'baseline' }).Count
        )
    }
    if ($Count.Count -eq 0) {
        return [pscustomobject]@{ score = $DefaultNoiseFloor; cost = $DefaultCostFloor }
    }
    Get-NoiseFloor -Spread $Spread -Count $Count
}

function Resolve-ModelIdentity {
    <# Starts claude just long enough to read the model its init record names, then stops it. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Executable,

        [string]$ModelName
    )

    $Probe = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('skill-eval-probe-{0}' -f [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $Probe
    try {
        $StartInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $StartInfo.WorkingDirectory = $Probe
        $StartInfo.UseShellExecute = $false
        $StartInfo.RedirectStandardOutput = $true
        $StartInfo.RedirectStandardError = $true
        $StartInfo.RedirectStandardInput = $true
        $null = $StartInfo.Environment.Remove('CLAUDECODE')
        if ($Executable -like '*.ps1') {
            $StartInfo.FileName = (Get-Process -Id $PID).Path
            foreach ($Item in @('-NoProfile', '-File', $Executable)) {
                $StartInfo.ArgumentList.Add($Item)
            }
        }
        else {
            $StartInfo.FileName = $Executable
        }
        foreach ($Item in @('-p', 'Reply with OK.', '--output-format', 'stream-json', '--verbose', '--setting-sources', 'project', '--strict-mcp-config', '--no-session-persistence', '--max-turns', '1')) {
            $StartInfo.ArgumentList.Add($Item)
        }
        if ($ModelName) {
            $StartInfo.ArgumentList.Add('--model')
            $StartInfo.ArgumentList.Add($ModelName)
        }

        $Process = [System.Diagnostics.Process]::Start($StartInfo)
        $Process.StandardInput.Close()
        $Identity = ''
        $Deadline = [datetime]::UtcNow.AddSeconds(60)
        while (-not $Identity -and [datetime]::UtcNow -lt $Deadline) {
            $LineTask = $Process.StandardOutput.ReadLineAsync()
            if (-not $LineTask.Wait(60000) -or $null -eq $LineTask.Result) {
                break
            }
            if ($LineTask.Result -match '"subtype"\s*:\s*"init"') {
                $Init = $LineTask.Result | ConvertFrom-Json
                if ($Init.PSObject.Properties['model']) {
                    $Identity = [string]$Init.model
                }
            }
        }
        if (-not $Process.HasExited) {
            $Process.Kill($true)
        }
        $Process.WaitForExit()
        $Identity
    }
    finally {
        Remove-Item -LiteralPath $Probe -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Get-EvalField {
    <# An eval's optional field, or Default when it is absent or null. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$Name,

        [object]$Default = $null
    )

    if ($InputObject.PSObject.Properties[$Name] -and $null -ne $InputObject.$Name) {
        $InputObject.$Name
    }
    else {
        $Default
    }
}

function Resolve-EvalInput {
    <# The full path of an eval input. Inputs outside evals/files/ are refused: the cache key covers only that folder. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$EvalsDir,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Path
    )

    if ($Path -notmatch '^files/.' -or $Path -match '(^|[/\\])\.\.([/\\]|$)') {
        throw ('The eval input "{0}" must be under files/.' -f $Path)
    }
    Join-Path -Path $EvalsDir -ChildPath $Path
}

function ConvertTo-RulePath {
    <# A path in the form Claude Code's permission rules match: on Windows, D:\x is /d/x. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $Posix = [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/') -replace '\\', '/'
    if ($Posix -match '^([A-Za-z]):(/.*)$') {
        $Posix = '/{0}{1}' -f $Matches[1].ToLowerInvariant(), $Matches[2]
    }
    $Posix
}

function ConvertTo-DenyRule {
    <# Permission rules that stop a run from reading Path, through the file tools or through Bash. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $Posix = ConvertTo-RulePath -Path $Path
    # A command can name the drive in several ways, so match what follows it.
    $Rest = if ($IsWindows) { $Posix -replace '^/[a-z](?=/)', '' } else { $Posix }
    ('Read(/{0}/**)' -f $Posix)
    ('Bash(*{0}*)' -f $Rest)
    if ($Rest -ne ($Rest -replace '/', '\')) {
        ('Bash(*{0}*)' -f ($Rest -replace '/', '\'))
    }
}

function Get-CostSaving {
    <# Per-eval fractional cost saving of the candidate over the baseline, as a stat (mean over evals). #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [object]$CandidateSummary,

        [Parameter(Mandatory)]
        [object]$BaselineSummary
    )

    $Savings = foreach ($Key in $BaselineSummary.per_item_cost.Keys) {
        $BaselineCost = $BaselineSummary.per_item_cost[$Key].mean
        if ($CandidateSummary.per_item_cost.Contains($Key) -and $BaselineCost -gt 0) {
            ($BaselineCost - $CandidateSummary.per_item_cost[$Key].mean) / $BaselineCost
        }
    }
    Get-Stat -Value ([double[]]@($Savings))
}

function Get-Stat {
    <# Mean, sample standard deviation, and count of a set of numbers. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [double[]]$Value = @()
    )

    $Count = $Value.Count
    $Mean = 0.0
    $StdDev = 0.0
    if ($Count -gt 0) {
        $Mean = ($Value | Measure-Object -Average).Average
    }
    if ($Count -gt 1) {
        $SumSquares = 0.0
        foreach ($Item in $Value) {
            $SumSquares += [math]::Pow($Item - $Mean, 2)
        }
        $StdDev = [math]::Sqrt($SumSquares / ($Count - 1))
    }
    [pscustomobject]@{
        mean   = [math]::Round($Mean, 4)
        stddev = [math]::Round($StdDev, 4)
        n      = $Count
    }
}

function Resolve-SkillSource {
    <# Returns a folder holding the skill for an arm spec, or $null for none. Git refs are extracted to Scratch. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Spec,

        [Parameter(Mandatory)]
        [string]$RepoRoot,

        [Parameter(Mandatory)]
        [string]$SkillRelative,

        [Parameter(Mandatory)]
        [string]$Scratch
    )

    if ($Spec -eq 'none') {
        return
    }
    if ($Spec -eq 'worktree') {
        Join-Path -Path $RepoRoot -ChildPath $SkillRelative
        return
    }

    $null = & git -C $RepoRoot rev-parse --verify --quiet ('{0}^{{commit}}' -f $Spec)
    if ($LASTEXITCODE -ne 0) {
        throw ('"{0}" is not none, skip, worktree, or a git ref in this repository.' -f $Spec)
    }
    $Target = Join-Path -Path $Scratch -ChildPath ('ref-{0}' -f [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $Target
    $Archive = Join-Path -Path $Target -ChildPath 'skill.tar'
    & git -C $RepoRoot archive --format=tar -o $Archive $Spec -- $SkillRelative
    if ($LASTEXITCODE -ne 0) {
        throw ('git archive failed for {0} at {1}.' -f $SkillRelative, $Spec)
    }
    # GNU tar from Git Bash reads "C:" as a remote host, so prefer the Windows tar when it exists.
    $TarPath = 'tar'
    if ($env:SystemRoot -and (Test-Path -LiteralPath (Join-Path -Path $env:SystemRoot -ChildPath 'System32\tar.exe'))) {
        $TarPath = Join-Path -Path $env:SystemRoot -ChildPath 'System32\tar.exe'
    }
    & $TarPath -xf $Archive -C $Target
    if ($LASTEXITCODE -ne 0) {
        throw ('Could not extract {0}.' -f $Archive)
    }
    Join-Path -Path $Target -ChildPath $SkillRelative
}

function Resolve-PluginSkill {
    <# Finds a skill in another plugin from a plugin:<path>#<skill> spec. Returns its folder, name, and label. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Spec
    )

    if ($Spec -notmatch '^plugin:(?<Path>.+)#(?<Skill>[a-z0-9][a-z0-9-]*)$') {
        throw ('"{0}" is not a plugin skill; use plugin:<path>#<skill>.' -f $Spec)
    }
    $Name = $Matches['Skill']
    $Root = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Matches['Path'])
    $ManifestPath = Join-Path -Path $Root -ChildPath '.claude-plugin/plugin.json'
    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
        throw ('The folder has no .claude-plugin/plugin.json: {0}' -f $Root)
    }
    $Source = Join-Path -Path $Root -ChildPath ('skills/{0}' -f $Name)
    if (-not (Test-Path -LiteralPath (Join-Path -Path $Source -ChildPath 'SKILL.md') -PathType Leaf)) {
        throw ('The plugin has no skill named "{0}": {1}' -f $Name, $Root)
    }

    $Manifest = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json
    $Version = if ($Manifest.PSObject.Properties['version']) { $Manifest.version } else { 'unversioned' }
    [pscustomobject]@{
        Source = $Source
        Name   = $Name
        # Reports are shared, so they carry the plugin's name and version and never its local path.
        Label  = '{0}@{1}#{2}' -f $Manifest.name, $Version, $Name
    }
}

function Remove-GitVariable {
    <# Drops inherited git settings, which can point git at another repository or start other programs. #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Changes only a dictionary in memory.')]
    param(
        [Parameter(Mandatory)]
        [System.Collections.Generic.IDictionary[string, string]]$Environment
    )

    foreach ($Name in @($Environment.Keys | Where-Object { $_ -like 'GIT_*' })) {
        $null = $Environment.Remove($Name)
    }
}

function Assert-ProjectContent {
    <# Throws when a project holds files that make git or Claude Code start programs on the host. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        # The project's own history, which the runner made.
        [string]$ExceptPath = ''
    )

    $Found = Get-ChildItem -LiteralPath $Path -Recurse -Force | Where-Object {
        $_.Name -in '.git', '.claude', '.mcp.json' -and $_.FullName -ne $ExceptPath
    } | Select-Object -First 1
    if ($Found) {
        throw ('An eval project may not contain {0}: it could start programs outside the sandbox.' -f $Found.Name)
    }
}

function Invoke-ProjectGit {
    <# Runs git for a project workspace with none of the user's configuration. Returns its output. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$WorkingDirectory,

        [Parameter(Mandatory)]
        [string[]]$ArgumentList,

        [Parameter(Mandatory)]
        [hashtable]$Environment
    )

    $StartInfo = [System.Diagnostics.ProcessStartInfo]::new('git')
    foreach ($Item in $ArgumentList) {
        $StartInfo.ArgumentList.Add($Item)
    }
    $StartInfo.WorkingDirectory = $WorkingDirectory
    $StartInfo.UseShellExecute = $false
    $StartInfo.RedirectStandardOutput = $true
    $StartInfo.RedirectStandardError = $true
    $StartInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    Remove-GitVariable -Environment $StartInfo.Environment
    foreach ($Name in $Environment.Keys) {
        $StartInfo.Environment[$Name] = $Environment[$Name]
    }
    $Process = [System.Diagnostics.Process]::Start($StartInfo)
    $ErrorTask = $Process.StandardError.ReadToEndAsync()
    $Output = $Process.StandardOutput.ReadToEnd()
    $Process.WaitForExit()
    if ($Process.ExitCode -ne 0) {
        throw ('git {0} failed in an eval project: {1}' -f ($ArgumentList -join ' '), $ErrorTask.Result.Trim())
    }
    $Output
}

function Initialize-ProjectWorkspace {
    <# Fills work/ with a project and its git history, and puts a run-tests command beside it. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Root,

        [Parameter(Mandatory)]
        [string]$Work,

        # Project, History, and TestCommand.
        [Parameter(Mandatory)]
        [pscustomobject]$Definition
    )

    Assert-ProjectContent -Path $Definition.Project
    Get-ChildItem -LiteralPath $Definition.Project -Force | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $Work -Recurse -Force
    }

    $BinDir = Join-Path -Path $Root -ChildPath 'bin'
    $null = New-Item -ItemType Directory -Path $BinDir
    foreach ($Name in @('Sandbox.psm1', 'run-tests.ps1')) {
        Copy-Item -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath $Name) -Destination $BinDir
    }
    [ordered]@{ work = $Work; command = $Definition.TestCommand } | ConvertTo-Json |
        Set-Content -LiteralPath (Join-Path -Path $BinDir -ChildPath 'run-tests.json')
    $RunLog = Join-Path -Path $BinDir -ChildPath 'runs.jsonl'
    [System.IO.File]::WriteAllText($RunLog, '')
    $Quoted = foreach ($Path in @((Get-Process -Id $PID).Path, (Join-Path -Path $BinDir -ChildPath 'run-tests.ps1'))) {
        "'{0}'" -f (($Path -replace '\\', '/') -replace "'", "'\''")
    }
    $Launcher = Join-Path -Path $BinDir -ChildPath 'run-tests'
    # Git Bash would rewrite arguments that look like paths.
    $Script = @('#!/usr/bin/env bash', 'export MSYS_NO_PATHCONV=1', ('exec {0} -NoProfile -File {1} "$@"' -f $Quoted[0], $Quoted[1]))
    [System.IO.File]::WriteAllText($Launcher, ($Script -join "`n") + "`n")
    $GitWrapper = Join-Path -Path $BinDir -ChildPath 'project-git'
    Copy-Item -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'project-git.sh') -Destination $GitWrapper
    if (-not $IsWindows) {
        & chmod +x $Launcher $GitWrapper
    }

    # The user's git settings could change what the agent sees or start other programs. A bare repository
    # inside the project could carry its own settings, so git must not pick one up.
    $GitConfig = Join-Path -Path $BinDir -ChildPath 'gitconfig'
    [System.IO.File]::WriteAllText($GitConfig, "[user]`n`tname = Eval Author`n`temail = eval@example.invalid`n[core]`n`tautocrlf = false`n[init]`n`tdefaultBranch = main`n[safe]`n`tbareRepository = explicit`n")
    $GitDir = Join-Path -Path $Root -ChildPath 'base.git'
    $RealGit = (Get-Command -Name 'git' -CommandType Application | Select-Object -First 1).Source
    $Values = [ordered]@{ REAL_GIT = $RealGit; PROJECT_GIT_DIR = $GitDir; PROJECT_WORK = $Work; PROJECT_GIT_CONFIG = $GitConfig }
    $Lines = foreach ($Name in $Values.Keys) {
        "{0}='{1}'" -f $Name, (($Values[$Name] -replace '\\', '/') -replace "'", "'\''")
    }
    [System.IO.File]::WriteAllText((Join-Path -Path $BinDir -ChildPath 'git-env.sh'), ($Lines -join "`n") + "`n")
    # A function makes git mean the wrapper in the agent's shell only. On PATH it would lose to Git Bash's own
    # git, and Claude Code itself could pick it up.
    $BashEnv = Join-Path -Path $BinDir -ChildPath 'bash-env.sh'
    $Function = "git() {{ '{0}' `"`$@`"; }}`n" -f (($GitWrapper -replace '\\', '/') -replace "'", "'\''")
    [System.IO.File]::WriteAllText($BashEnv, $Function)

    $Environment = @{ GIT_CONFIG_GLOBAL = $GitConfig; GIT_CONFIG_NOSYSTEM = '1' }

    $Git = @{ WorkingDirectory = $Work; Environment = $Environment }
    $Date = [datetime]::new(2026, 1, 5, 9, 0, 0)
    $null = Invoke-ProjectGit @Git -ArgumentList 'init', '--quiet', '--template='
    $Commits = @([pscustomobject]@{ Patch = ''; Subject = 'Initial commit' })
    foreach ($Patch in $Definition.History) {
        $Subject = [regex]::Match([System.IO.File]::ReadAllText($Patch), '(?m)^Subject: (.+?)\r?$')
        $Commits += [pscustomobject]@{
            Patch   = $Patch
            Subject = if ($Subject.Success) { $Subject.Groups[1].Value } else { [System.IO.Path]::GetFileNameWithoutExtension($Patch) }
        }
    }
    foreach ($Commit in $Commits) {
        if ($Commit.Patch) {
            $null = Invoke-ProjectGit @Git -ArgumentList 'apply', '--index', $Commit.Patch
        }
        else {
            # --force: an ignored file is still part of the project, and a later patch can change it.
            $null = Invoke-ProjectGit @Git -ArgumentList 'add', '--all', '--force'
        }
        $Stamp = '{0}Z' -f $Date.ToString('s')
        $Dated = @{ WorkingDirectory = $Work; Environment = $Environment + @{ GIT_AUTHOR_DATE = $Stamp; GIT_COMMITTER_DATE = $Stamp } }
        $null = Invoke-ProjectGit @Dated -ArgumentList 'commit', '--quiet', '--message', $Commit.Subject
        $Date = $Date.AddDays(1)
    }

    # A patch can add files too.
    Assert-ProjectContent -Path $Work -ExceptPath (Join-Path -Path $Work -ChildPath '.git')

    # The git wrapper and the runner read through this copy, so nothing the agent leaves in .git can act.
    Copy-Item -LiteralPath (Join-Path -Path $Work -ChildPath '.git') -Destination $GitDir -Recurse -Force

    $WorkRule = ConvertTo-RulePath -Path $Work
    [pscustomobject]@{
        GitDir      = $GitDir
        Environment = $Environment
        BashEnv     = $BashEnv
        BinDir      = $BinDir
        RunLog      = $RunLog
        # A changed git configuration or launcher could run a command on the host.
        DeniedTool  = @($ProjectDeniedTools) + @(
            ('Edit(/{0}/**/.git)' -f $WorkRule)
            ('Edit(/{0}/**/.git/**)' -f $WorkRule)
            ('Edit(/{0}/**/.claude/**)' -f $WorkRule)
            ('Edit(/{0}/**/.mcp.json)' -f $WorkRule)
            ('Edit(/{0}/**)' -f (ConvertTo-RulePath -Path $BinDir))
            ('Edit(/{0}/**)' -f (ConvertTo-RulePath -Path $GitDir))
        )
    }
}

function Get-ProjectChange {
    <# The agent's changes to the project since the last commit, as a patch. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Workspace
    )

    $Git = @{ WorkingDirectory = $Workspace.Work; Environment = $Workspace.Project.Environment }
    $Location = @('--git-dir', $Workspace.Project.GitDir, '--work-tree', $Workspace.Work)
    $null = Invoke-ProjectGit @Git -ArgumentList ($Location + @('add', '--all', '--force'))
    Invoke-ProjectGit @Git -ArgumentList ($Location + @('diff', '--cached', '--binary', 'HEAD'))
}

function New-RunWorkspace {
    <# Creates a temp run folder with work/ (the agent's cwd) and, when a skill is given, a one-skill plugin. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string]$SkillSource,

        [Parameter(Mandatory)]
        [string]$SkillName,

        [string[]]$InputFile = @(),

        # The eval's project, as Initialize-ProjectWorkspace takes it.
        [pscustomobject]$ProjectDefinition
    )

    $Root = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('skill-eval-{0}' -f [guid]::NewGuid().ToString('N'))
    $Work = Join-Path -Path $Root -ChildPath 'work'
    $null = New-Item -ItemType Directory -Path $Work -Force
    foreach ($File in $InputFile) {
        Copy-Item -LiteralPath $File -Destination $Work
    }
    $Project = if ($ProjectDefinition) { Initialize-ProjectWorkspace -Root $Root -Work $Work -Definition $ProjectDefinition }

    $PluginDir = $null
    if ($SkillSource) {
        $PluginDir = Join-Path -Path $Root -ChildPath 'plugin'
        $ManifestDir = Join-Path -Path $PluginDir -ChildPath '.claude-plugin'
        $SkillTarget = Join-Path -Path $PluginDir -ChildPath ('skills/{0}' -f $SkillName)
        $null = New-Item -ItemType Directory -Path $ManifestDir -Force
        $null = New-Item -ItemType Directory -Path $SkillTarget -Force
        $Manifest = [ordered]@{ name = 'skill-eval'; version = '0.0.0'; description = 'Throwaway plugin for skill evals' }
        $Manifest | ConvertTo-Json | Set-Content -LiteralPath (Join-Path -Path $ManifestDir -ChildPath 'plugin.json')
        Get-ChildItem -LiteralPath $SkillSource -Force | Where-Object { $_.Name -ne 'evals' } | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination $SkillTarget -Recurse
        }
    }

    [pscustomobject]@{
        Root      = $Root
        Work      = $Work
        PluginDir = $PluginDir
        Project   = $Project
    }
}

function Invoke-ClaudeRun {
    <# Runs claude headless in WorkDir, saves the stream-json transcript, and stops it at the timeout. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Executable,

        [Parameter(Mandatory)]
        [string]$WorkDir,

        [Parameter(Mandatory)]
        [string]$Prompt,

        [string]$PluginDir,

        [Parameter(Mandatory)]
        [string[]]$AllowedTool,

        # Permission rules the run may not use, such as reads of the repository that holds the graders.
        [string[]]$DeniedTool = @(),

        [int]$MaxTurns = 30,

        [string]$ModelName,

        # A folder to put first on the run's PATH.
        [string]$BinDir,

        [hashtable]$Environment = @{},

        # JSON for --settings.
        [string]$Settings,

        [Parameter(Mandatory)]
        [string]$TranscriptPath,

        [Parameter(Mandatory)]
        [int]$Timeout
    )

    $StartInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $StartInfo.WorkingDirectory = $WorkDir
    $StartInfo.UseShellExecute = $false
    $StartInfo.RedirectStandardOutput = $true
    $StartInfo.RedirectStandardError = $true
    $StartInfo.RedirectStandardInput = $true
    # claude writes UTF-8. The default is the console code page, which garbles the messages the grader reads.
    $StartInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $StartInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    # Run from inside Claude Code (as autoresearch does), the child would inherit the marker that makes
    # claude refuse to start a nested session. Remove it from the child's environment only.
    $null = $StartInfo.Environment.Remove('CLAUDECODE')
    # With GIT_DIR set, the run's git commands would read the caller's repository.
    Remove-GitVariable -Environment $StartInfo.Environment
    foreach ($Name in $Environment.Keys) {
        $StartInfo.Environment[$Name] = $Environment[$Name]
    }
    if ($BinDir) {
        $StartInfo.Environment['PATH'] = '{0}{1}{2}' -f $BinDir, [System.IO.Path]::PathSeparator, $env:PATH
    }

    if ($Executable -like '*.ps1') {
        $StartInfo.FileName = (Get-Process -Id $PID).Path
        foreach ($Item in @('-NoProfile', '-File', $Executable)) {
            $StartInfo.ArgumentList.Add($Item)
        }
    }
    else {
        $StartInfo.FileName = $Executable
    }

    $ClaudeArgs = [System.Collections.Generic.List[string]]::new()
    foreach ($Item in @('-p', $Prompt, '--output-format', 'stream-json', '--verbose', '--setting-sources', 'project', '--strict-mcp-config', '--no-session-persistence', '--permission-mode', 'acceptEdits', '--max-turns', [string]$MaxTurns)) {
        $ClaudeArgs.Add($Item)
    }
    $ClaudeArgs.Add('--allowedTools')
    foreach ($Tool in $AllowedTool) {
        $ClaudeArgs.Add($Tool)
    }
    if ($DeniedTool) {
        $ClaudeArgs.Add('--disallowedTools')
        foreach ($Tool in $DeniedTool) {
            $ClaudeArgs.Add($Tool)
        }
    }
    if ($PluginDir) {
        $ClaudeArgs.Add('--plugin-dir')
        $ClaudeArgs.Add($PluginDir)
    }
    if ($Settings) {
        $ClaudeArgs.Add('--settings')
        $ClaudeArgs.Add($Settings)
    }
    if ($ModelName) {
        $ClaudeArgs.Add('--model')
        $ClaudeArgs.Add($ModelName)
    }
    foreach ($Item in $ClaudeArgs) {
        $StartInfo.ArgumentList.Add($Item)
    }

    $Watch = [System.Diagnostics.Stopwatch]::StartNew()
    $Process = [System.Diagnostics.Process]::Start($StartInfo)
    $Process.StandardInput.Close()
    $StdOut = $Process.StandardOutput.ReadToEndAsync()
    $StdErr = $Process.StandardError.ReadToEndAsync()
    $TimedOut = -not $Process.WaitForExit($Timeout * 1000)
    if ($TimedOut) {
        $Process.Kill($true)
        $Process.WaitForExit()
    }
    $Watch.Stop()

    Set-Content -LiteralPath $TranscriptPath -Value $StdOut.Result -NoNewline
    [pscustomobject]@{
        ExitCode = if ($TimedOut) { -1 } else { $Process.ExitCode }
        TimedOut = $TimedOut
        Seconds  = [math]::Round($Watch.Elapsed.TotalSeconds, 1)
        StdErr   = $StdErr.Result
    }
}

function Read-Transcript {
    <# Pulls the result record, token use, cost, and whether the skill was invoked from a stream-json transcript. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        # The skill's folder name and the name its frontmatter declares, which can differ.
        [Parameter(Mandatory)]
        [string[]]$SkillName
    )

    $Raw = [System.IO.File]::ReadAllText($Path)
    $FiredPattern = ('"name"\s*:\s*"Skill"\s*,\s*"input"\s*:\s*\{{[^}}]*"(?:[a-z0-9-]+:)?(?:{0})"' -f (($SkillName | ForEach-Object { [regex]::Escape($_) }) -join '|'))
    $Fired = [regex]::IsMatch($Raw, $FiredPattern)

    $Result = $null
    $ModelUsed = ''
    foreach ($Line in ($Raw -split "`n")) {
        if ($Line -match '^\s*\{.*"type"\s*:\s*"result"') {
            $Result = $Line | ConvertFrom-Json
        }
        elseif (-not $ModelUsed -and $Line -match '^\s*\{.*"subtype"\s*:\s*"init"') {
            $Init = $Line | ConvertFrom-Json
            if ($Init.PSObject.Properties['model']) {
                $ModelUsed = [string]$Init.model
            }
        }
    }

    $Tokens = 0
    $Usage = [ordered]@{ input_tokens = [int64]0; output_tokens = [int64]0; cache_creation_input_tokens = [int64]0; cache_read_input_tokens = [int64]0 }
    $Cost = 0.0
    $ErrorText = ''
    $IsError = $false
    $Subtype = ''
    if ($Result) {
        if ($Result.PSObject.Properties['subtype']) {
            $Subtype = [string]$Result.subtype
        }
        if ($Result.PSObject.Properties['usage'] -and $Result.usage) {
            foreach ($Field in @($Usage.Keys)) {
                if ($Result.usage.PSObject.Properties[$Field]) {
                    $Usage[$Field] = [int64]$Result.usage.$Field
                    $Tokens += $Usage[$Field]
                }
            }
        }
        if ($Result.PSObject.Properties['total_cost_usd']) {
            $Cost = [double]$Result.total_cost_usd
        }
        if ($Result.PSObject.Properties['is_error'] -and $Result.is_error) {
            $IsError = $true
            # Error records such as error_max_turns can carry no result text.
            $ErrorText = if ($Result.PSObject.Properties['result']) { [string]$Result.result } else { $Subtype }
            if ($Result.PSObject.Properties['errors'] -and $Result.errors) {
                $ErrorText = ('{0} {1}' -f $ErrorText, (@($Result.errors) -join '; ')).Trim()
            }
        }
    }

    [pscustomobject]@{
        Fired     = $Fired
        Tokens    = $Tokens
        Usage     = $Usage
        Cost      = $Cost
        HasResult = [bool]$Result
        IsError   = $IsError
        Subtype   = $Subtype
        ErrorText = $ErrorText
        Model     = $ModelUsed
    }
}

function Get-ArmSummary {
    <# Aggregates one arm's run records into overall and per-item statistics. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string]$Spec,

        [object[]]$Record = @()
    )

    $PerItem = [ordered]@{}
    $PerItemCost = [ordered]@{}
    foreach ($Group in ($Record | Group-Object -Property item)) {
        $PerItem[$Group.Name] = Get-Stat -Value ([double[]]@($Group.Group.score))
        $PerItemCost[$Group.Name] = Get-Stat -Value ([double[]]@($Group.Group.cost))
    }
    $FiredCount = @($Record | Where-Object { $_.fired }).Count
    # Runs cached before the token breakdown was recorded carry only the total.
    $Broken = @($Record | Where-Object { $_.PSObject.Properties['output_tokens'] })
    $Breakdown = [ordered]@{ runs = $Broken.Count }
    foreach ($Field in @('input_tokens', 'output_tokens', 'cache_creation_input_tokens', 'cache_read_input_tokens')) {
        $Breakdown[$Field] = if ($Broken.Count) { [math]::Round(($Broken.$Field | Measure-Object -Average).Average) } else { $null }
    }

    # Evals can have different run counts (saturation, early stop), so the headline means weight every
    # eval equally: the mean of per-eval means. stddev and n describe the individual runs.
    $ScoreStat = Get-Stat -Value ([double[]]@($Record.score))
    $CostStat = Get-Stat -Value ([double[]]@($Record.cost))
    if ($PerItem.Count) {
        $ScoreStat.mean = [math]::Round((@($PerItem.Values | ForEach-Object { $_.mean }) | Measure-Object -Average).Average, 4)
        $CostStat.mean = [math]::Round((@($PerItemCost.Values | ForEach-Object { $_.mean }) | Measure-Object -Average).Average, 4)
    }

    [pscustomobject]@{
        arm           = $Name
        spec          = $Spec
        score         = $ScoreStat
        fired_rate    = if ($Record.Count) { [math]::Round($FiredCount / $Record.Count, 4) } else { 0 }
        tokens        = Get-Stat -Value ([double[]]@($Record.tokens))
        token_types   = $Breakdown
        seconds       = Get-Stat -Value ([double[]]@($Record.seconds))
        cost_usd      = [math]::Round((($Record.cost | Measure-Object -Sum).Sum), 4)
        cost_per_run  = $CostStat
        per_item      = $PerItem
        per_item_cost = $PerItemCost
    }
}

# --- Setup -------------------------------------------------------------------------------------------

$RepoRoot = (& git rev-parse --show-toplevel).Trim()
if ($LASTEXITCODE -ne 0) {
    throw 'Run this from inside the wozdev repository.'
}
$SkillRelative = ('{0}/skills/{1}' -f $PluginPath.TrimEnd('/'), $Skill)
$SkillDir = Join-Path -Path $RepoRoot -ChildPath $SkillRelative
$EvalsDir = Join-Path -Path $SkillDir -ChildPath 'evals'
if (-not (Test-Path -LiteralPath $EvalsDir -PathType Container)) {
    throw ('No evals folder for {0} at {1}.' -f $Skill, $EvalsDir)
}

# pwsh -File passes "a,b" as one string, so accept comma-separated IDs too.
$Id = @($Id | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

if ($Mode -eq 'Trigger' -and $Baseline -eq 'none') {
    Write-Information -MessageData 'Trigger mode: a no-skill baseline can never fire, so the baseline arm is skipped.'
    $Baseline = 'skip'
}
if ($Objective -ne 'score' -and $Mode -ne 'Task') {
    throw ('-Objective {0} applies to Task mode only; trigger runs are one turn and cost almost nothing.' -f $Objective)
}
if (($Gate -or $WriteNoiseFloor) -and $Baseline -eq 'skip') {
    throw '-Gate and -WriteNoiseFloor need a baseline arm; set -Baseline to none, worktree, a git ref, or plugin:<path>#<skill>.'
}

$Items = [System.Collections.Generic.List[pscustomobject]]::new()
if ($Mode -eq 'Task') {
    $Spec = Get-Content -LiteralPath (Join-Path -Path $EvalsDir -ChildPath 'evals.json') -Raw | ConvertFrom-Json
    $SharedGrader = $Spec.grader -like 'shared:*'
    if ($SharedGrader -and $Spec.grader -ne 'shared:project') {
        throw ('Unknown shared grader "{0}"; the only one is shared:project.' -f $Spec.grader)
    }
    $Grader = if ($SharedGrader) { Join-Path -Path $PSScriptRoot -ChildPath 'graders/project.ps1' } else { Join-Path -Path $EvalsDir -ChildPath $Spec.grader }
    foreach ($Eval in $Spec.evals) {
        if ($Split -ne 'all' -and $Eval.split -ne $Split) {
            continue
        }
        if ($Id -and $Id -notcontains $Eval.id) {
            continue
        }
        $InputFiles = foreach ($File in $Eval.files) {
            Join-Path -Path $EvalsDir -ChildPath $File
        }
        $Project = $null
        if (Get-EvalField -InputObject $Eval -Name 'project') {
            $Project = [pscustomobject]@{
                Project     = Resolve-EvalInput -EvalsDir $EvalsDir -Path $Eval.project
                History     = @(Get-EvalField -InputObject $Eval -Name 'history' | Where-Object { $_ } | ForEach-Object { Resolve-EvalInput -EvalsDir $EvalsDir -Path $_ })
                TestCommand = $Eval.test_command
            }
            foreach ($Assertion in $Eval.assertions) {
                foreach ($Name in @('overlay', 'fixture')) {
                    if ($Assertion.PSObject.Properties[$Name]) {
                        $null = Resolve-EvalInput -EvalsDir $EvalsDir -Path ([string]$Assertion.$Name)
                    }
                }
            }
        }
        $Items.Add([pscustomobject]@{
                Key          = $Eval.id
                Prompt       = $Eval.prompt
                Files        = @($InputFiles)
                Eval         = $Eval
                Project      = $Project
                Output       = Get-EvalField -InputObject $Eval -Name 'output' -Default ''
                MaxTurns     = Get-EvalField -InputObject $Eval -Name 'max_turns' -Default $DefaultMaxTurns
                ShouldFire   = $null
            })
    }
}
else {
    $Spec = Get-Content -LiteralPath (Join-Path -Path $EvalsDir -ChildPath 'trigger-evals.json') -Raw | ConvertFrom-Json
    $Index = 0
    foreach ($Query in $Spec.queries) {
        $Index++
        if ($Split -ne 'all' -and $Query.split -ne $Split) {
            continue
        }
        if ($Id -and $Id -notcontains [string]$Index) {
            continue
        }
        $Items.Add([pscustomobject]@{
                Key          = ('q{0:d2}' -f $Index)
                Prompt       = $Query.query
                Files        = @()
                Eval         = $null
                Project      = $null
                Output       = ''
                MaxTurns     = 1
                ShouldFire   = [bool]$Query.should_trigger
            })
    }
}
if ($Items.Count -eq 0) {
    throw ('No evals match split "{0}"{1}.' -f $Split, $(if ($Id) { ' and the given IDs' } else { '' }))
}


# What every item's results depend on besides the skill: the grader and the fixture files.
$HarnessFiles = @(Get-ChildItem -LiteralPath $EvalsDir -File | Where-Object { $_.Name -notlike '*.json' -or $_.Name -eq 'evals.json' } | ForEach-Object FullName)
$FilesDir = Join-Path -Path $EvalsDir -ChildPath 'files'
if (Test-Path -LiteralPath $FilesDir) {
    $HarnessFiles += $FilesDir
}
if ($Mode -eq 'Task' -and $SharedGrader) {
    $HarnessFiles += @($Grader; foreach ($Name in @('Sandbox.psm1', 'run-tests.ps1', 'project-git.sh')) { Join-Path -Path $PSScriptRoot -ChildPath $Name })
}
if (-not $DryRun -and @($Items | Where-Object { $_.Project })) {
    # A skipped sandbox check would leave the agent without tests, so nothing is measured without it.
    $SandboxProblem = Test-SandboxReady
    if ($SandboxProblem) {
        throw ('Project evals need the sandbox, but {0}.' -f $SandboxProblem)
    }
}
$HarnessHash = Get-ContentHash -Path $HarnessFiles
if ($Mode -eq 'Task' -and -not $DryRun) {
    # Tool versions and the sandbox image decide which checks run, so they are part of every grade's key.
    $GradingEnvironment = (& (Get-Process -Id $PID).Path -NoProfile -File $Grader -Fingerprint | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        throw ('The grader could not describe the grading environment: {0}' -f $GradingEnvironment)
    }
    Write-Information -MessageData ('Grading environment: {0}' -f $GradingEnvironment)
    $HarnessHash = Get-ContentHash -Text @($HarnessHash, $GradingEnvironment)
}
foreach ($Item in $Items) {
    $Definition = if ($Item.Eval) { $Item.Eval | ConvertTo-Json -Depth 10 -Compress } else { '{0}|{1}' -f $Item.Prompt, $Item.ShouldFire }
    $Item | Add-Member -NotePropertyName Hash -NotePropertyValue (Get-ContentHash -Text @($Definition, $HarnessHash))
}

$Scratch = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('skill-eval-src-{0}' -f [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $Scratch

$Arms = [System.Collections.Generic.List[pscustomobject]]::new()
try {
    $ArmSpecs = @([pscustomobject]@{ Name = 'candidate'; Spec = $Candidate })
    if ($Baseline -ne 'skip') {
        $ArmSpecs += [pscustomobject]@{ Name = 'baseline'; Spec = $Baseline }
    }
    foreach ($ArmSpec in $ArmSpecs) {
        $SkillName = $Skill
        $Label = $ArmSpec.Spec
        if ($ArmSpec.Spec -like 'plugin:*') {
            $PluginSkill = Resolve-PluginSkill -Spec $ArmSpec.Spec
            $Source = $PluginSkill.Source
            $SkillName = $PluginSkill.Name
            $Label = $PluginSkill.Label
        }
        else {
            $Source = Resolve-SkillSource -Spec $ArmSpec.Spec -RepoRoot $RepoRoot -SkillRelative $SkillRelative -Scratch $Scratch
        }
        $SkillHash = if ($Source) { Get-ContentHash -Path @($Source) -ExcludeName @('evals') } else { 'none' }
        if ($SkillName -ne $Skill) {
            # Whether a run counts as fired depends on the name, so it is part of the result's identity. The
            # skill's own name is left out, which keeps results cached before plugin baselines existed valid.
            $SkillHash = Get-ContentHash -Text @($SkillHash, $SkillName)
        }
        $CalledAs = @($SkillName)
        if ($Source) {
            $Declared = [regex]::Match([System.IO.File]::ReadAllText((Join-Path -Path $Source -ChildPath 'SKILL.md')), '\A---\r?\n(?:(?!---).*\n)*?name:\s*["\x27]?([A-Za-z0-9_-]+)')
            if ($Declared.Success) {
                $CalledAs += $Declared.Groups[1].Value
            }
        }
        $Arms.Add([pscustomobject]@{ Name = $ArmSpec.Name; Spec = $Label; SkillName = $SkillName; CalledAs = $CalledAs; Source = $Source; SkillHash = $SkillHash })
    }

    $SameContent = ($Arms.Count -eq 2 -and $Arms[0].SkillHash -eq $Arms[1].SkillHash)
    $UseCache = -not $NoCache
    if (-not $CacheDir) {
        $CacheDir = Join-Path -Path ([System.Environment]::GetFolderPath('LocalApplicationData')) -ChildPath 'skill-eval/cache'
    }
    # Perfect scores say nothing about cost or about run-to-run spread, so saturation is off whenever those
    # are being measured.
    $Saturate = $SaturationRuns -gt 0 -and -not $NoEarlyStop -and $Objective -eq 'score' -and -not $WriteNoiseFloor
    # Parity can pass on score or on cost, so no single gap decides it before the last round.
    $StopWhenDecided = $Gate -and -not $NoEarlyStop -and $Objective -ne 'parity'

    $PlannedRuns = $Items.Count * $Runs * $(if ($SameContent) { 1 } else { $Arms.Count })
    $ArmText = ($Arms | ForEach-Object { '{0}={1}' -f $_.Name, $_.Spec }) -join ', '
    Write-Information -MessageData ('{0} mode, split {1}: {2} items x {3} runs, arms {4}. At most {5} claude runs.' -f $Mode, $Split, $Items.Count, $Runs, $ArmText, $PlannedRuns)
    if ($SameContent) {
        Write-Information -MessageData 'Both arms are the same skill content, so they share one set of runs.'
    }
    $Limits = @(
        $(if ($Saturate) { 'skip repeats after {0} perfect runs' -f $SaturationRuns } else { 'no saturation skip' })
        $(if ($UseCache) { 'reuse cached results' } else { 'no cache' })
        $(if ($StopWhenDecided) { 'stop when the gate is decided' })
        $(if ($MaxCostUsd -gt 0) { 'budget ${0}' -f $MaxCostUsd } else { 'no budget limit' })
    ) | Where-Object { $_ }
    Write-Information -MessageData ('Early stop: {0}.' -f ($Limits -join ', '))
    if ($DryRun) {
        $Items | ForEach-Object { Write-Information -MessageData ('  {0}: {1}' -f $_.Key, $_.Prompt) }
        return
    }

    $Executable = $ClaudePath
    if ($ClaudePath -notlike '*.ps1') {
        $Command = Get-Command -Name $ClaudePath -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $Command) {
            throw ('claude executable "{0}" not found.' -f $ClaudePath)
        }
        $Executable = $Command.Source
    }
    if (-not $OutDir) {
        $OutDir = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('skill-eval-{0}-{1}' -f $Skill, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    }
    $null = New-Item -ItemType Directory -Path $OutDir -Force

    # The cache key needs the model that will actually answer, not the alias or "default" that picks it.
    $ModelKey = Resolve-ModelIdentity -Executable $Executable -ModelName $Model
    if ($ModelKey) {
        Write-Information -MessageData ('Model: {0}' -f $ModelKey)
    }
    else {
        Write-Warning -Message 'Could not read which model claude will use, so cached results are neither reused nor stored.'
        $ModelKey = if ($Model) { $Model } else { 'unknown' }
        $UseCache = $false
    }
    if ($UseCache) {
        $null = New-Item -ItemType Directory -Path $CacheDir -Force
    }

    # The run must not read the graders, the held-out evals, or earlier graded runs.
    $DeniedTools = @(foreach ($Path in @($RepoRoot, $CacheDir, $OutDir)) {
            ConvertTo-DenyRule -Path $Path
        })
    # Those rules match full paths, so a command could still reach the same files through a relative one.
    $DeniedTools += @('Bash(*../*)', 'Bash(*..\\*)') + $ShellDeniedTools

    $NoiseFile = if ($NoiseFloorFile) { $NoiseFloorFile } else { Join-Path -Path $EvalsDir -ChildPath 'noise-floor.json' }
    $NoiseKey = $Mode.ToLowerInvariant()
    $NoiseFloor = $DefaultNoiseFloor
    $NoiseSource = 'default'
    $CostFloor = $DefaultCostFloor
    $CostSource = 'default'
    $Spread = $null
    if ((Test-Path -LiteralPath $NoiseFile) -and -not $WriteNoiseFloor) {
        $NoiseEntry = (Get-Content -LiteralPath $NoiseFile -Raw | ConvertFrom-Json -AsHashtable)[$NoiseKey]
        # A floor holds only for the model and the evals it was measured on.
        $Problem = if (-not $NoiseEntry) {
            'it has no {0} entry' -f $NoiseKey
        }
        elseif ($NoiseEntry['model'] -ne $ModelKey) {
            'it was measured on model {0}, not {1}' -f $NoiseEntry['model'], $ModelKey
        }
        elseif (-not $NoiseEntry['items']) {
            'it has no per-eval spreads (an older format)'
        }
        else {
            $Missing = @($Items.Key | Where-Object { -not $NoiseEntry['items'].ContainsKey($_) })
            if ($Missing) { 'it does not cover {0}' -f ($Missing -join ', ') }
        }
        if ($Problem) {
            $Message = ('The noise floor in {0} does not apply: {1}. Re-measure it with -Candidate worktree -Baseline worktree -WriteNoiseFloor.' -f $NoiseFile, $Problem)
            if ($Gate) {
                throw $Message
            }
            Write-Warning -Message $Message
        }
        else {
            $Spread = $NoiseEntry['items']
            $NoiseSource = 'noise floor for these evals'
            $CostSource = $NoiseSource
        }
    }
    elseif ($Gate -and -not $WriteNoiseFloor) {
        throw ('No noise floor at {0}. Measure it first with -Candidate worktree -Baseline worktree -WriteNoiseFloor.' -f $NoiseFile)
    }

    # --- Runs ----------------------------------------------------------------------------------------

    $Records = [System.Collections.Generic.List[pscustomobject]]::new()
    $Store = @{}
    $NewRuns = 0
    $CachedRuns = 0
    $SkippedRuns = 0
    $SpentUsd = 0.0
    $StopReason = ''
    $InvalidRuns = [System.Collections.Generic.List[string]]::new()

    :Rounds for ($Round = 1; $Round -le $Runs; $Round++) {
        foreach ($Item in $Items) {
            $SharedRecord = $null
            foreach ($Arm in $Arms) {
                $Key = Get-ContentHash -Text @([string]$HarnessVersion, $Mode, $ModelKey, $Arm.SkillHash, $Item.Hash)
                $StoreKey = '{0}|{1}' -f $Arm.Name, $Item.Key
                if (-not $Store.ContainsKey($StoreKey)) {
                    $Store[$StoreKey] = [System.Collections.Generic.List[double]]::new()
                }
                $Scores = $Store[$StoreKey]

                # Count imperfect scores explicitly: a 0 score is falsy and would read as "none".
                if ($Saturate -and $Scores.Count -ge $SaturationRuns -and @($Scores | Select-Object -First $SaturationRuns | Where-Object { $_ -lt 1 }).Count -eq 0) {
                    $SkippedRuns++
                    continue
                }

                if ($SameContent -and $Arm.Name -eq 'baseline' -and $SharedRecord) {
                    $Record = $SharedRecord.PSObject.Copy()
                    $Record.arm = 'baseline'
                    $Record.source = 'shared'
                    $Records.Add($Record)
                    $Scores.Add($Record.score)
                    continue
                }

                $ArtifactDir = Join-Path -Path $OutDir -ChildPath ('runs/{0}/{1}/run-{2}' -f $Arm.Name, $Item.Key, $Round)
                $Cached = @(if ($UseCache) { Read-CacheRecord -Directory $CacheDir -Key $Key })
                if ($Cached.Count -ge $Round) {
                    $Hit = $Cached[$Round - 1]
                    $Record = [pscustomobject]@{
                        arm = $Arm.Name; item = $Item.Key; run = $Round; score = [double]$Hit.score; fired = [bool]$Hit.fired
                        tokens = [int64]$Hit.tokens; cost = [double]$Hit.cost; seconds = [double]$Hit.seconds; timed_out = [bool]$Hit.timed_out; source = 'cache'
                    }
                    foreach ($Field in @('input_tokens', 'output_tokens', 'cache_creation_input_tokens', 'cache_read_input_tokens')) {
                        if ($Hit.PSObject.Properties[$Field]) {
                            $Record | Add-Member -NotePropertyName $Field -NotePropertyValue ([int64]$Hit.$Field)
                        }
                    }
                    # Restore the grade and output with the numbers, so failures can be read from a cached run too.
                    $null = New-Item -ItemType Directory -Path $ArtifactDir -Force
                    if ($Hit.PSObject.Properties['grade'] -and $Hit.grade) {
                        Set-Content -LiteralPath (Join-Path -Path $ArtifactDir -ChildPath 'grade.json') -Value $Hit.grade
                    }
                    if ($Hit.PSObject.Properties['output'] -and $Hit.output -and $Item.Output) {
                        Set-Content -LiteralPath (Join-Path -Path $ArtifactDir -ChildPath (Split-Path -Path $Item.Output -Leaf)) -Value $Hit.output -NoNewline
                    }
                    if ($Hit.PSObject.Properties['changes']) {
                        Set-Content -LiteralPath (Join-Path -Path $ArtifactDir -ChildPath 'changes.patch') -Value $Hit.changes -NoNewline
                    }
                    $CachedRuns++
                }
                else {
                    if ($MaxCostUsd -gt 0 -and $SpentUsd -ge $MaxCostUsd) {
                        $StopReason = ('budget of ${0} reached' -f $MaxCostUsd)
                        break Rounds
                    }
                    $null = New-Item -ItemType Directory -Path $ArtifactDir -Force
                    $Record = $null
                    $Invalid = ''
                    # An invalid session (no result, a timeout, an API error, a broken sandbox) says nothing about
                    # the skill: it is retried once, and never scored or cached.
                    for ($Attempt = 1; $Attempt -le 2 -and -not $Record; $Attempt++) {
                        $Workspace = New-RunWorkspace -SkillSource $Arm.Source -SkillName $Arm.SkillName -InputFile $Item.Files -ProjectDefinition $Item.Project
                        try {
                            $TranscriptPath = Join-Path -Path $ArtifactDir -ChildPath ('transcript{0}.jsonl' -f $(if ($Attempt -gt 1) { '-{0}' -f $Attempt } else { '' }))
                            $RunParams = @{
                                Executable     = $Executable
                                WorkDir        = $Workspace.Work
                                Prompt         = $Item.Prompt
                                PluginDir      = $Workspace.PluginDir
                                AllowedTool    = if ($Mode -eq 'Task') { $TaskTools } else { @('Skill') }
                                DeniedTool     = $DeniedTools
                                MaxTurns       = $Item.MaxTurns
                                ModelName      = $Model
                                TranscriptPath = $TranscriptPath
                                Timeout        = $TimeoutSeconds
                            }
                            if ($Workspace.Project) {
                                # The shell tools of other evals could run or change project code on the host.
                                $RunParams.AllowedTool = $ProjectTools
                                $RunParams.Settings = '{"disableAllHooks": true}'
                                $RunParams.DeniedTool += $Workspace.Project.DeniedTool
                                $RunParams.BinDir = $Workspace.Project.BinDir
                                $RunParams.Environment = $Workspace.Project.Environment + @{ BASH_ENV = $Workspace.Project.BashEnv }
                            }
                            $Run = Invoke-ClaudeRun @RunParams
                            $Transcript = Read-Transcript -Path $TranscriptPath -SkillName $Arm.CalledAs
                            $NewRuns++
                            $SpentUsd += $Transcript.Cost
                            if ($Transcript.ErrorText -match 'authenticat|log ?in|OAuth|API key') {
                                throw ('claude is not signed in ({0}). Run claude auth login, then retry; finished runs are cached.' -f $Transcript.ErrorText)
                            }

                            # Trigger runs are cut at one turn on purpose. A task run that uses up its turns did not
                            # finish, which is a real outcome at a real cost, so it is graded on what it left behind.
                            $ExpectedEnd = $Transcript.Subtype -eq 'error_max_turns'
                            $Invalid = if ($Run.TimedOut) {
                                'timed out after {0}s' -f $TimeoutSeconds
                            }
                            elseif (-not $Transcript.HasResult) {
                                'no result record (exit {0}): {1}' -f $Run.ExitCode, $Run.StdErr.Trim()
                            }
                            elseif ($Transcript.IsError -and -not $ExpectedEnd) {
                                'error result: {0}' -f $Transcript.ErrorText
                            }
                            else {
                                ''
                            }

                            $GradeJson = ''
                            $OutputText = ''
                            $Changes = ''
                            if ($Workspace.Project) {
                                $Changes = Get-ProjectChange -Workspace $Workspace
                                Set-Content -LiteralPath (Join-Path -Path $ArtifactDir -ChildPath 'changes.patch') -Value $Changes -NoNewline
                            }
                            if (-not $Invalid -and $Mode -eq 'Task') {
                                $GraderArgs = @('-WorkDir', $Workspace.Work, '-EvalJson', ($Item.Eval | ConvertTo-Json -Depth 10 -Compress))
                                if ($SharedGrader) {
                                    $GraderArgs += @('-TranscriptPath', $TranscriptPath, '-EvalsDir', $EvalsDir, '-RunLogPath', $Workspace.Project.RunLog)
                                }
                                $GradeJson = (& (Get-Process -Id $PID).Path -NoProfile -File $Grader @GraderArgs | Out-String).Trim()
                                if ($LASTEXITCODE -ne 0) {
                                    throw ('Grader failed for {0}: {1}' -f $Item.Key, $GradeJson)
                                }
                                Set-Content -LiteralPath (Join-Path -Path $ArtifactDir -ChildPath 'grade.json') -Value $GradeJson
                                $Grade = $GradeJson | ConvertFrom-Json
                                if ($Grade.invalid) {
                                    $Invalid = 'grader: {0}' -f $Grade.invalid
                                }
                                $Score = [double]$Grade.score
                                $OutputFile = Join-Path -Path $Workspace.Work -ChildPath $Item.Output
                                if ($Item.Output -and (Test-Path -LiteralPath $OutputFile -PathType Leaf)) {
                                    Copy-Item -LiteralPath $OutputFile -Destination $ArtifactDir
                                    $OutputText = [System.IO.File]::ReadAllText($OutputFile)
                                    if ($OutputText.Length -gt 65536) {
                                        $OutputText = $OutputText.Substring(0, 65536)
                                    }
                                }
                            }
                            elseif (-not $Invalid) {
                                $Score = if ($Transcript.Fired -eq $Item.ShouldFire) { 1.0 } else { 0.0 }
                            }
                        }
                        finally {
                            Remove-Item -LiteralPath $Workspace.Root -Recurse -Force -ErrorAction SilentlyContinue
                        }

                        if ($Invalid) {
                            Write-Warning -Message ('{0} {1} run {2} attempt {3} is invalid: {4}' -f $Arm.Name, $Item.Key, $Round, $Attempt, $Invalid)
                            continue
                        }
                        $Record = [pscustomobject]@{
                            arm = $Arm.Name; item = $Item.Key; run = $Round; score = $Score; fired = $Transcript.Fired
                            tokens = $Transcript.Tokens; cost = $Transcript.Cost; seconds = $Run.Seconds; timed_out = $Run.TimedOut; source = 'new'
                        }
                        foreach ($Field in $Transcript.Usage.Keys) {
                            $Record | Add-Member -NotePropertyName $Field -NotePropertyValue $Transcript.Usage[$Field]
                        }
                        if ($UseCache) {
                            $Entry = $Record.PSObject.Copy()
                            $Entry | Add-Member -NotePropertyName 'grade' -NotePropertyValue $GradeJson
                            $Entry | Add-Member -NotePropertyName 'output' -NotePropertyValue $OutputText
                            if ($Item.Project) {
                                $Entry | Add-Member -NotePropertyName 'changes' -NotePropertyValue $Changes
                            }
                            $Entry | Add-Member -NotePropertyName 'model' -NotePropertyValue $Transcript.Model
                            Add-CacheRecord -Directory $CacheDir -Key $Key -Record $Entry
                        }
                    }
                    if (-not $Record) {
                        $InvalidRuns.Add(('{0} {1} run {2}: {3}' -f $Arm.Name, $Item.Key, $Round, $Invalid))
                        continue
                    }
                }

                $Records.Add($Record)
                $Scores.Add($Record.score)
                if ($SameContent -and $Arm.Name -eq 'candidate') {
                    $SharedRecord = $Record
                }
                Write-Information -MessageData ('[round {0}] {1} {2}: score {3}, fired {4}, {5}s, ${6:n2} ({7})' -f $Round, $Arm.Name, $Item.Key, $Record.score, $Record.fired, $Record.seconds, $Record.cost, $Record.source)
            }
        }

        if ($StopWhenDecided -and -not $SameContent -and $InvalidRuns.Count -eq 0 -and $Round -ge 2 -and $Round -lt $Runs) {
            $Floors = Get-GateFloor -Record $Records -Spread $Spread
            $DecisionFloor = if ($Objective -eq 'cost') { $Floors.cost } else { $Floors.score }
            $MinimumFired = if ($Mode -eq 'Task' -and $Candidate -ne 'none') { $MinimumFiredRate } else { 0 }
            $Decision = Get-GateDecision -Record $Records -Floor $DecisionFloor -Objective $Objective -ScoreFloor $Floors.score -MinimumFired $MinimumFired
            if ($Decision) {
                $StopReason = ('gate decided ({0}) after round {1}' -f $Decision, $Round)
                break Rounds
            }
        }
    }
}
finally {
    Remove-Item -LiteralPath $Scratch -Recurse -Force -ErrorAction SilentlyContinue
}

if ($Records.Count -eq 0) {
    $Why = if ($StopReason) { $StopReason } elseif ($InvalidRuns.Count) { 'every run was invalid: {0}' -f ($InvalidRuns -join '; ') } else { 'unknown reason' }
    throw ('No runs finished: {0}' -f $Why)
}

# --- Aggregate, gate, report -------------------------------------------------------------------------

$Summaries = foreach ($Arm in $Arms) {
    Get-ArmSummary -Name $Arm.Name -Spec $Arm.Spec -Record @($Records | Where-Object { $_.arm -eq $Arm.Name })
}
$CandidateSummary = $Summaries | Where-Object { $_.arm -eq 'candidate' }
$BaselineSummary = $Summaries | Where-Object { $_.arm -eq 'baseline' }
$Incomplete = ($StopReason -like 'budget*') -or ($InvalidRuns.Count -gt 0)
if ($InvalidRuns.Count -and -not $StopReason) {
    $StopReason = ('{0} run(s) were invalid twice and are missing' -f $InvalidRuns.Count)
}
# The floors for the evals and run counts actually measured.
$Floors = Get-GateFloor -Record $Records -Spread $Spread
$NoiseFloor = $Floors.score
$CostFloor = $Floors.cost
# A ceiling claim needs every item measured: an incomplete run proves nothing about the ones it skipped.
$Ceiling = (-not $Incomplete) -and ($CandidateSummary.per_item.Count -eq $Items.Count) -and (@($CandidateSummary.per_item.Values | Where-Object { $_.mean -lt 1 }).Count -eq 0)

$Delta = $null
$Saving = $null
$GateResult = $null
if ($BaselineSummary) {
    $Delta = [math]::Round($CandidateSummary.score.mean - $BaselineSummary.score.mean, 4)
    if ($Mode -eq 'Task') {
        $Saving = Get-CostSaving -CandidateSummary $CandidateSummary -BaselineSummary $BaselineSummary
    }

    $Reasons = [System.Collections.Generic.List[string]]::new()
    if ($Incomplete) {
        $Reasons.Add(('incomplete: {0} before the result was decided' -f $StopReason))
    }
    if ($Objective -eq 'cost' -and $Saving.mean -le $CostFloor) {
        $Reasons.Add(('cost saving {0:p1} is not above the cost noise floor {1:p1} ({2})' -f $Saving.mean, $CostFloor, $CostSource))
    }
    if ($Objective -eq 'parity' -and $Delta -le $NoiseFloor -and $Saving.mean -le $CostFloor) {
        $Reasons.Add(('neither better nor cheaper: gain {0} is not above the noise floor {1} ({2}), and cost saving {3:p1} is not above the cost noise floor {4:p1} ({5})' -f $Delta, $NoiseFloor, $NoiseSource, $Saving.mean, $CostFloor, $CostSource))
    }
    if ($Objective -ne 'score') {
        if ($Delta -lt -$NoiseFloor) {
            $Reasons.Add(('score dropped {0}, more than the noise floor {1} ({2})' -f $Delta, $NoiseFloor, $NoiseSource))
        }
    }
    elseif ($Delta -le $NoiseFloor) {
        $Reasons.Add(('gain {0} is not above the noise floor {1} ({2})' -f $Delta, $NoiseFloor, $NoiseSource))
    }
    if ($Mode -eq 'Task' -and $Candidate -ne 'none' -and $CandidateSummary.fired_rate -lt $MinimumFiredRate) {
        $Reasons.Add(('skill fired in {0} of candidate runs, below {1}' -f $CandidateSummary.fired_rate, $MinimumFiredRate))
    }
    $Regressions = foreach ($Key in $BaselineSummary.per_item.Keys) {
        if (-not $CandidateSummary.per_item.Contains($Key)) {
            continue
        }
        $Drop = $BaselineSummary.per_item[$Key].mean - $CandidateSummary.per_item[$Key].mean
        if ($Drop -gt (2 * $NoiseFloor) + 1e-9) {
            ('{0} dropped {1}' -f $Key, [math]::Round($Drop, 4))
        }
    }
    if ($Regressions) {
        $Reasons.Add(('regressions: {0}' -f ($Regressions -join '; ')))
    }
    $GateResult = [pscustomobject]@{
        passed      = ($Reasons.Count -eq 0)
        objective   = $Objective
        noise_floor = $NoiseFloor
        cost_floor  = $CostFloor
        source      = $NoiseSource
        reasons     = @($Reasons)
    }
}

if ($WriteNoiseFloor) {
    if ($Incomplete) {
        throw ('Not writing a noise floor from an incomplete run ({0}).' -f $StopReason)
    }
    if (-not $SameContent) {
        Write-Warning -Message ('-WriteNoiseFloor expects an A/A run, but candidate "{0}" differs from baseline "{1}"; the spreads pool both arms.' -f $Arms[0].Spec, $Arms[1].Spec)
    }
    # Record each eval's run-to-run spread. A gate then works out the floor for exactly the evals and run
    # counts it measures, instead of reusing one number measured on a different set.
    $SpreadOut = [ordered]@{}
    $Measured = if ($SameContent) { @($Records | Where-Object { $_.arm -eq 'candidate' }) } else { @($Records) }
    foreach ($Group in ($Measured | Group-Object -Property item | Sort-Object -Property Name)) {
        $ScoreStat = Get-Stat -Value ([double[]]@($Group.Group.score))
        $CostStat = Get-Stat -Value ([double[]]@($Group.Group.cost))
        $SpreadOut[$Group.Name] = [ordered]@{ n = $ScoreStat.n; score_sd = $ScoreStat.stddev; cost_mean = $CostStat.mean; cost_sd = $CostStat.stddev }
    }
    $FullCount = @{}
    foreach ($Key in $SpreadOut.Keys) {
        $FullCount[$Key] = @($Runs, $Runs)
    }
    $Reference = Get-NoiseFloor -Spread ([hashtable]$SpreadOut) -Count $FullCount
    $Floor = [math]::Round([math]::Max($Reference.score, [math]::Abs($Delta)), 4)
    $CostFloorValue = if ($Saving) { [math]::Round([math]::Max($Reference.cost, [math]::Abs($Saving.mean)), 4) } else { $Reference.cost }
    $NoiseData = if (Test-Path -LiteralPath $NoiseFile) { Get-Content -LiteralPath $NoiseFile -Raw | ConvertFrom-Json -AsHashtable } else { [ordered]@{} }
    $NoiseData[$NoiseKey] = [ordered]@{
        score_delta = $Floor
        cost_delta  = if ($Mode -eq 'Task') { $CostFloorValue } else { $null }
        note        = ('Reference floors for all {0} evals at {1} runs per arm; a gate recomputes them for its own evals and run counts from items.' -f $SpreadOut.Count, $Runs)
        aa_delta    = $Delta
        method      = if ($SameContent) { 'within-eval variance' } else { 'pooled arms' }
        runs        = $Runs
        split       = $Split
        version     = $Arms[0].Spec
        model       = $ModelKey
        measured_at = (Get-Date -Format 'yyyy-MM-dd')
        items       = $SpreadOut
    }
    $NoiseData | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $NoiseFile
    Write-Information -MessageData ('Noise floor for {0} mode written to {1}: score {2}{3}' -f $NoiseKey, $NoiseFile, $Floor, $(if ($Mode -eq 'Task') { ', cost {0:p1}' -f $CostFloorValue } else { '' }))
}

$Spend = [ordered]@{
    new_runs       = $NewRuns
    cached_runs    = $CachedRuns
    saturated_skip = $SkippedRuns
    spent_usd      = [math]::Round($SpentUsd, 4)
    stop_reason    = $StopReason
}
$Benchmark = [ordered]@{
    skill      = $Skill
    mode       = $Mode
    split      = $Split
    runs       = $Runs
    model      = $ModelKey
    created_at = (Get-Date -Format 'o')
    objective  = $Objective
    arms       = @($Summaries)
    delta      = $Delta
    saving     = $Saving
    ceiling    = $Ceiling
    incomplete = $Incomplete
    spend      = $Spend
    gate       = $GateResult
    records    = @($Records)
}
$Benchmark | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path -Path $OutDir -ChildPath 'benchmark.json')

$Markdown = [System.Collections.Generic.List[string]]::new()
$Markdown.Add(('# Skill eval: {0} ({1} mode, {2} split)' -f $Skill, $Mode, $Split))
$Markdown.Add('')
$Markdown.Add(('Up to {0} runs per item, model {1}. {2} new runs (${3:n2}), {4} from cache, {5} skipped as saturated.{6}' -f $Runs, $ModelKey, $NewRuns, $SpentUsd, $CachedRuns, $SkippedRuns, $(if ($StopReason) { (' Stopped early: {0}.' -f $StopReason) } else { '' })))
$Markdown.Add('')
$Markdown.Add('| Arm | Version | Score (mean +/- sd) | Runs | Skill fired | Cost per run (USD) | Tokens (mean) | Output tokens (mean) | Seconds (mean) | Total cost (USD) |')
$Markdown.Add('| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |')
foreach ($Summary in $Summaries) {
    $OutputTokens = if ($null -ne $Summary.token_types.output_tokens) { $Summary.token_types.output_tokens } else { '-' }
    $Markdown.Add(('| {0} | {1} | {2} +/- {3} | {4} | {5} | {6:n3} +/- {7:n3} | {8} | {9} | {10} | {11} |' -f $Summary.arm, $Summary.spec, $Summary.score.mean, $Summary.score.stddev, $Summary.score.n, $Summary.fired_rate, $Summary.cost_per_run.mean, $Summary.cost_per_run.stddev, [math]::Round($Summary.tokens.mean), $OutputTokens, $Summary.seconds.mean, $Summary.cost_usd))
}
if ($null -ne $Delta) {
    $Markdown.Add('')
    $Markdown.Add(('Objective: {0}. Score delta (candidate - baseline): **{1}**, noise floor {2} ({3}).' -f $Objective, $Delta, $NoiseFloor, $NoiseSource))
    if ($Saving) {
        $Markdown.Add(('Cost saving (mean per eval): **{0:p1}**, cost noise floor {1:p1} ({2}).' -f $Saving.mean, $CostFloor, $CostSource))
    }
}
if ($Ceiling) {
    $Markdown.Add('')
    $Markdown.Add('**Ceiling:** the candidate scored 1.0 on every eval, so these evals cannot show an improvement.')
}
$Markdown.Add('')
$Markdown.Add('| Item | Candidate score | Baseline score | Candidate cost | Baseline cost |')
$Markdown.Add('| --- | --- | --- | --- | --- |')
foreach ($Key in $CandidateSummary.per_item.Keys) {
    $HasBase = $BaselineSummary -and $BaselineSummary.per_item.Contains($Key)
    $BaseValue = if ($HasBase) { $BaselineSummary.per_item[$Key].mean } else { '-' }
    $BaseCost = if ($HasBase) { '{0:n3}' -f $BaselineSummary.per_item_cost[$Key].mean } else { '-' }
    $Markdown.Add(('| {0} | {1} | {2} | {3:n3} | {4} |' -f $Key, $CandidateSummary.per_item[$Key].mean, $BaseValue, $CandidateSummary.per_item_cost[$Key].mean, $BaseCost))
}
if ($GateResult) {
    $Markdown.Add('')
    $Verdict = if ($GateResult.passed) { 'PASS' } else { 'FAIL' }
    $Markdown.Add(('Gate: **{0}**' -f $Verdict))
    foreach ($Reason in $GateResult.reasons) {
        $Markdown.Add(('- {0}' -f $Reason))
    }
}
$Markdown | Set-Content -LiteralPath (Join-Path -Path $OutDir -ChildPath 'benchmark.md')

# Machine-read lines use the invariant culture, so a comma-decimal locale cannot turn 0.996 into 0,996.
$Invariant = [System.Globalization.CultureInfo]::InvariantCulture
('benchmark: {0}' -f (Join-Path -Path $OutDir -ChildPath 'benchmark.md'))
[string]::Format($Invariant, 'runs: {0} new, {1} cached, {2} skipped, {3} invalid; spent ${4:0.00}', $NewRuns, $CachedRuns, $SkippedRuns, $InvalidRuns.Count, $SpentUsd)
foreach ($Line in $InvalidRuns) {
    ('invalid: {0}' -f $Line)
}
if ($StopReason) {
    ('stopped: {0}' -f $StopReason)
}
if ($null -ne $Delta) {
    [string]::Format($Invariant, 'delta: {0}', $Delta)
}
if ($Saving) {
    [string]::Format($Invariant, 'saving: {0}', [math]::Round($Saving.mean, 4))
}
('ceiling: {0}' -f $Ceiling.ToString().ToLowerInvariant())
if ($Mode -eq 'Task') {
    [string]::Format($Invariant, 'cost: {0}', [math]::Round($CandidateSummary.cost_per_run.mean, 4))
}
if ($Spread) {
    # The floors a meter comparison of two runs like this one needs, in the meter's own units: score, and
    # dollars per run (the cost floor is a fraction of this run's cost).
    $SelfCount = @{}
    foreach ($Group in (@($Records | Where-Object { $_.arm -eq 'candidate' }) | Group-Object -Property item)) {
        $SelfCount[$Group.Name] = @($Group.Count, $Group.Count)
    }
    $SelfFloor = Get-NoiseFloor -Spread $Spread -Count $SelfCount
    [string]::Format($Invariant, 'noise-floor: {0}', $SelfFloor.score)
    if ($Mode -eq 'Task') {
        [string]::Format($Invariant, 'cost-floor: {0}', [math]::Round($SelfFloor.cost * $CandidateSummary.cost_per_run.mean, 4))
    }
}
if ($Gate) {
    ('gate: {0}' -f $(if ($GateResult.passed) { 'pass' } else { 'fail' }))
}
[string]::Format($Invariant, 'score: {0}', $CandidateSummary.score.mean)

if ($Gate -and -not $GateResult.passed) {
    exit 1
}
