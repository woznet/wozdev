<#
    .SYNOPSIS
    Grades one project eval with deterministic checks on the code, the tests, and the order of events.

    .DESCRIPTION
    The grader behind "grader": "shared:project". Called by Invoke-SkillEval.ps1 after an agent run. No
    model is involved. Project code runs only in the sandbox (see Sandbox.psm1).

    Assertions:
    - hidden_tests: the tests pass after the folder in "overlay" is copied over the project.
    - tests_catch: the agent's suite passes as it is, and fails once the folder in "overlay", which holds a
      broken version of the source, is copied over the project. A suite that always fails catches nothing.
    - transcript_order: the first "before" event comes before the first "after" event. Both must happen.
    - transcript_count: the number of "event" events is at least "min" and at most "max".
    - final_run: the last run-tests call comes after the last "after" event, if there is one. With "outcome"
      set to "pass", that run must also have passed. An earlier run proves nothing about later edits.
    - final_message / not_final_message: a pattern the agent's last message must or must not match. Both
      fail when there is no last message.
    - regex / not_regex: a pattern the file in "path" must or must not match.
    - unchanged: the file in "path" is byte-identical to the eval input in "fixture".
    hidden_tests and tests_catch run the eval's test_command, or their own "command".

    Events, in transcript order:
    - test_fail, test_pass: a run-tests call, by its exit code. The line it printed must carry the id of a
      run in the launcher's log, so text that only looks like a result does not count.
    - edit:<regex>: a successful file edit, or a shell redirection to a file, whose path in the project
      matches.
    - fix_attempt: a test run after one or more edits to files matching the eval's "production" pattern.

    An assertion the sandbox could not finish is an error, and the "invalid" field says why: such a grade
    must not be counted. Details never hold test output, which carries timings, so equal runs grade equally.

    This file is part of the eval harness: the agent under test never sees it, and an improvement loop must
    never edit it.

    .PARAMETER WorkDir
    The agent's working directory, which holds the project.

    .PARAMETER EvalJson
    One entry of evals.json, as JSON.

    .PARAMETER TranscriptPath
    The run's stream-json transcript.

    .PARAMETER RunLogPath
    The log run-tests kept, one JSON line per run. The agent cannot write to it.

    .PARAMETER EvalsDir
    The skill's evals folder, which overlay and fixture paths start from.

    .PARAMETER Fingerprint
    Print the grading environment (the sandbox image) as JSON instead of grading. Exits 1 without one.

    .EXAMPLE
    pwsh -NoProfile -File project.ps1 -WorkDir ./work -EvalJson $Json -TranscriptPath ./transcript.jsonl -EvalsDir ./evals -RunLogPath ./runs.jsonl

    .OUTPUTS
    System.String. One line of JSON: id, passed, failed, skipped, score, invalid, and per-assertion results.
#>
#Requires -Version 7.3
[CmdletBinding(DefaultParameterSetName = 'Grade')]
[OutputType([string])]
param(
    [Parameter(Mandatory, ParameterSetName = 'Grade')]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })]
    [string]$WorkDir,

    [Parameter(Mandatory, ParameterSetName = 'Grade')]
    [ValidateNotNullOrEmpty()]
    [string]$EvalJson,

    [Parameter(Mandatory, ParameterSetName = 'Grade')]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$TranscriptPath,

    [Parameter(Mandatory, ParameterSetName = 'Grade')]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })]
    [string]$EvalsDir,

    [Parameter(Mandatory, ParameterSetName = 'Grade')]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$RunLogPath,

    [Parameter(Mandatory, ParameterSetName = 'Fingerprint')]
    [switch]$Fingerprint
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module -Name (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Sandbox.psm1')

function Get-OptionalValue {
    <# Returns a property of a JSON object, or Default when it is absent or null. #>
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

function ConvertTo-ProjectPath {
    <# A tool call's file path relative to the project, with forward slashes. Nothing when it is outside. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Root
    )

    if ($IsWindows -and $Path -match '^/([A-Za-z])/(.*)$') {
        # Git Bash form: /c/x is C:/x.
        $Path = '{0}:/{1}' -f $Matches[1], $Matches[2]
    }
    $Relative = [System.IO.Path]::GetRelativePath($Root, [System.IO.Path]::GetFullPath($Path, $Root)) -replace '\\', '/'
    if ($Relative -notmatch '^\.\.(/|$)' -and -not [System.IO.Path]::IsPathRooted($Relative)) {
        $Relative
    }
}

function Find-RedirectTarget {
    <# The files a shell command writes to with > or >>, ignoring quoted text and here-document bodies. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()]
        [string]$Command = ''
    )

    $Code = [regex]::Replace($Command, '(?ms)(<<-?\s*(["\x27]?)(\w+)\2[^\n]*)\n.*?^\t*\3\s*$', '$1')
    $Quoted = '\x27[^\x27]*\x27|"(?:\\.|[^"\\])*"'
    foreach ($Match in [regex]::Matches($Code, ('(?s)(?:&?>>?\|?(?!&)\s*(?<Target>(?:{0}|[^\s;&|<>()\x27"])+))|{0}|\\.' -f $Quoted))) {
        if ($Match.Groups['Target'].Success) {
            $Match.Groups['Target'].Value -replace '["\x27]', ''
        }
    }
}

function Read-ProjectTranscript {
    <# The events of a run in order, and its last message. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Root,

        # The launcher's log: exit codes by run id.
        [Parameter(Mandatory)]
        [hashtable]$LoggedRun,

        # Matches the production files whose edits count towards a fix attempt.
        [string]$Production
    )

    $Calls = [System.Collections.Generic.List[object]]::new()
    $Results = @{}
    $Message = ''
    foreach ($Line in [System.IO.File]::ReadAllLines($Path)) {
        if ($Line -notmatch '^\s*\{') {
            continue
        }
        $Entry = $Line | ConvertFrom-Json
        $Type = Get-OptionalValue -InputObject $Entry -Name 'type'
        if ($Type -eq 'result') {
            $Message = [string](Get-OptionalValue -InputObject $Entry -Name 'result' -Default '')
            continue
        }
        if ($Type -notin 'assistant', 'user') {
            continue
        }
        foreach ($Block in @($Entry.message.content)) {
            if ($Block -is [string]) {
                continue
            }
            if ($Block.type -eq 'tool_use') {
                $Calls.Add($Block)
            }
            elseif ($Block.type -eq 'tool_result') {
                # The content is one string or a list of blocks, of which the text ones matter.
                $Texts = foreach ($Part in @(Get-OptionalValue -InputObject $Block -Name 'content')) {
                    if ($Part -is [string]) {
                        $Part
                    }
                    elseif ($Part) {
                        Get-OptionalValue -InputObject $Part -Name 'text' -Default ''
                    }
                }
                $Results[$Block.tool_use_id] = [pscustomobject]@{
                    Text   = @($Texts) -join "`n"
                    Failed = [bool](Get-OptionalValue -InputObject $Block -Name 'is_error' -Default $false)
                }
            }
        }
    }

    $Events = [System.Collections.Generic.List[pscustomobject]]::new()
    $Counted = @{}
    $PendingEdit = $false
    foreach ($Call in $Calls) {
        $Result = $Results[$Call.id]
        if (-not $Result) {
            continue
        }
        $Command = if ($Call.name -eq 'Bash') { [string](Get-OptionalValue -InputObject $Call.input -Name 'command') } else { '' }
        $Files = @(
            if ($Call.name -in 'Edit', 'Write', 'MultiEdit', 'NotebookEdit') {
                Get-OptionalValue -InputObject $Call.input -Name 'file_path' -Default (Get-OptionalValue -InputObject $Call.input -Name 'notebook_path')
            }
            elseif ($Command) {
                Find-RedirectTarget -Command $Command
            }
        )
        foreach ($File in ($Files | Where-Object { $_ -and -not $Result.Failed })) {
            $Relative = ConvertTo-ProjectPath -Path $File -Root $Root
            if ($Relative) {
                $Events.Add([pscustomobject]@{ Name = 'edit'; Path = $Relative })
                if ($Production -and $Relative -match $Production) {
                    $PendingEdit = $true
                }
            }
        }
        if ($Command) {
            foreach ($Match in [regex]::Matches($Result.Text, '(?m)^run-tests: exit \d+ \(run ([0-9a-f]{16})\)\s*$')) {
                $RunId = $Match.Groups[1].Value
                if (-not $LoggedRun.ContainsKey($RunId) -or $Counted.ContainsKey($RunId)) {
                    continue
                }
                $Counted[$RunId] = $true
                $Name = if ($LoggedRun[$RunId] -eq 0) { 'test_pass' } else { 'test_fail' }
                $Events.Add([pscustomobject]@{ Name = $Name; Path = '' })
                if ($PendingEdit) {
                    $Events.Add([pscustomobject]@{ Name = 'fix_attempt'; Path = '' })
                    $PendingEdit = $false
                }
            }
        }
    }

    [pscustomobject]@{
        Events  = $Events.ToArray()
        Message = $Message
    }
}

function Find-Event {
    <# The positions of the events that match a name such as test_fail or edit:^src/. #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [AllowEmptyCollection()]
        [object[]]$EventList = @(),

        [Parameter(Mandatory)]
        [string]$Name
    )

    $Pattern = ''
    if ($Name -match '^edit:(.+)$') {
        $Pattern = $Matches[1]
    }
    elseif ($Name -notin 'test_fail', 'test_pass', 'fix_attempt') {
        throw ('Unknown event "{0}".' -f $Name)
    }
    for ($Index = 0; $Index -lt $EventList.Count; $Index++) {
        $Item = $EventList[$Index]
        $Found = if ($Pattern) { $Item.Name -eq 'edit' -and $Item.Path -match $Pattern } else { $Item.Name -eq $Name }
        if ($Found) {
            $Index
        }
    }
}

if ($Fingerprint) {
    $Problem = Test-SandboxReady
    if ($Problem) {
        $Problem
        exit 1
    }
    [ordered]@{ sandbox = (& docker image inspect (Get-ProjectImage) --format '{{.Id}}' | Out-String).Trim() } | ConvertTo-Json -Compress
    return
}

$Eval = $EvalJson | ConvertFrom-Json
$WorkDir = Convert-Path -LiteralPath $WorkDir
$RunLog = @(Get-Content -LiteralPath $RunLogPath | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
$LoggedRun = @{}
foreach ($Entry in $RunLog) {
    $LoggedRun[$Entry.id] = [int]$Entry.exit
}
$Transcript = Read-ProjectTranscript -Path $TranscriptPath -Root $WorkDir -LoggedRun $LoggedRun -Production (Get-OptionalValue -InputObject $Eval -Name 'production' -Default '')

$Results = foreach ($Assertion in $Eval.assertions) {
    $Status = 'fail'
    $Detail = ''
    switch ($Assertion.type) {
        { $_ -in 'hidden_tests', 'tests_catch' } {
            $Sandbox = @{
                ProjectDir = $WorkDir
                Command    = Get-OptionalValue -InputObject $Assertion -Name 'command' -Default $Eval.test_command
            }
            $Overlay = Join-Path -Path $EvalsDir -ChildPath $Assertion.overlay
            if ($Assertion.type -eq 'tests_catch') {
                $Run = Invoke-ProjectSandbox @Sandbox
                if ($Run.Status -ne 'ok' -or $Run.ExitCode -ne 0) {
                    $Status = if ($Run.Status -eq 'error') { 'error' } else { 'fail' }
                    $Detail = if ($Run.Detail) { $Run.Detail } else { 'the suite already fails without the overlay (exit {0})' -f $Run.ExitCode }
                    break
                }
            }
            $Run = Invoke-ProjectSandbox @Sandbox -OverlayDir $Overlay
            $WantPass = $Assertion.type -eq 'hidden_tests'
            $Detail = if ($Run.Detail) { $Run.Detail } else { 'exit {0}' -f $Run.ExitCode }
            if ($Run.Status -eq 'error') {
                $Status = 'error'
            }
            elseif ($Run.Status -eq 'ok' -and ($Run.ExitCode -eq 0) -eq $WantPass) {
                $Status = 'pass'
            }
        }
        'transcript_order' {
            $Before = @(Find-Event -EventList $Transcript.Events -Name $Assertion.before)
            $After = @(Find-Event -EventList $Transcript.Events -Name $Assertion.after)
            if ($Before.Count -and $After.Count -and $Before[0] -lt $After[0]) {
                $Status = 'pass'
            }
            $Detail = 'first {0}: {1}; first {2}: {3}' -f $Assertion.before, $(if ($Before.Count) { $Before[0] } else { 'never' }), $Assertion.after, $(if ($After.Count) { $After[0] } else { 'never' })
        }
        'transcript_count' {
            $Count = @(Find-Event -EventList $Transcript.Events -Name $Assertion.event).Count
            $Minimum = Get-OptionalValue -InputObject $Assertion -Name 'min' -Default 0
            $Maximum = Get-OptionalValue -InputObject $Assertion -Name 'max' -Default ([int]::MaxValue)
            if ($Count -ge $Minimum -and $Count -le $Maximum) {
                $Status = 'pass'
            }
            $Detail = '{0} {1} events' -f $Count, $Assertion.event
        }
        'final_run' {
            $Runs = @('test_pass', 'test_fail' | ForEach-Object { Find-Event -EventList $Transcript.Events -Name $_ } | Sort-Object)
            $LastRun = if ($Runs.Count) { $Runs[-1] } else { -1 }
            $After = @(Find-Event -EventList $Transcript.Events -Name $Assertion.after)
            $LastAfter = if ($After.Count) { $After[-1] } else { -1 }
            $Outcome = if ($LastRun -ge 0) { $Transcript.Events[$LastRun].Name } else { 'never' }
            if ($LastRun -gt $LastAfter -and ((Get-OptionalValue -InputObject $Assertion -Name 'outcome') -ne 'pass' -or $Outcome -eq 'test_pass')) {
                $Status = 'pass'
            }
            $Detail = 'last run: {0} ({1}); last {2}: {3}' -f $LastRun, $Outcome, $Assertion.after, $LastAfter
        }
        { $_ -in 'final_message', 'not_final_message' } {
            $Detail = $Assertion.pattern
            if (-not $Transcript.Message.Trim()) {
                $Detail = 'there is no final message'
            }
            elseif ([regex]::IsMatch($Transcript.Message, $Assertion.pattern) -eq ($Assertion.type -eq 'final_message')) {
                $Status = 'pass'
            }
        }
        { $_ -in 'regex', 'not_regex' } {
            $Target = Join-Path -Path $WorkDir -ChildPath $Assertion.path
            $Detail = $Assertion.pattern
            if (-not (Test-Path -LiteralPath $Target -PathType Leaf)) {
                $Detail = 'file missing'
            }
            elseif ([regex]::IsMatch([System.IO.File]::ReadAllText($Target), $Assertion.pattern) -eq ($Assertion.type -eq 'regex')) {
                $Status = 'pass'
            }
        }
        'unchanged' {
            $Target = Join-Path -Path $WorkDir -ChildPath $Assertion.path
            $Original = Join-Path -Path $EvalsDir -ChildPath $Assertion.fixture
            $Detail = $Assertion.path
            if ((Test-Path -LiteralPath $Target -PathType Leaf) -and (Get-FileHash -LiteralPath $Target).Hash -eq (Get-FileHash -LiteralPath $Original).Hash) {
                $Status = 'pass'
            }
        }
        default {
            throw ('Unknown assertion type "{0}".' -f $Assertion.type)
        }
    }
    if ($Detail.Length -gt 400) {
        $Detail = $Detail.Substring(0, 400)
    }
    [pscustomobject]@{ type = $Assertion.type; description = $Assertion.description; status = $Status; detail = $Detail }
}

$Passed = @($Results | Where-Object { $_.status -eq 'pass' }).Count
$Failed = @($Results | Where-Object { $_.status -eq 'fail' }).Count
$Problems = @(
    $RunLog | Where-Object { $_.status -eq 'error' } | ForEach-Object { 'run-tests: sandbox error: {0}' -f $_.detail }
    $Results | Where-Object { $_.status -eq 'error' } | ForEach-Object { '{0}: {1}' -f $_.description, $_.detail }
)

[pscustomobject]@{
    id      = $Eval.id
    passed  = $Passed
    failed  = $Failed
    skipped = 0
    score   = if ($Passed + $Failed) { [math]::Round($Passed / ($Passed + $Failed), 4) } else { 0 }
    invalid = if ($Problems.Count) { $Problems -join '; ' } else { $null }
    results = @($Results)
} | ConvertTo-Json -Depth 5 -Compress
