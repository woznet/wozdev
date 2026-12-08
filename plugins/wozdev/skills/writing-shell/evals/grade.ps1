<#
    .SYNOPSIS
    Grades one writing-shell eval output with deterministic checks.

    .DESCRIPTION
    Called by scripts/skill-eval/Invoke-SkillEval.ps1 after an agent run. No model is involved: every
    check is a regex, a file comparison, a tool exit code (shfmt, bash or dash, shellcheck), or the
    observed behavior of the script when it is run in a sandbox.

    Base assertions (applied when the eval's "base" is "script", the default): file_exists, lf_endings,
    shebang, strict_mode, shfmt, syntax, shellcheck, main_entry, no_backticks. An eval can drop some with
    "skip_base", and can set "shfmt": "project" to check with plain shfmt -d, which reads the project's
    .editorconfig, instead of the house flags.

    Eval assertions:
    - regex / not_regex: a pattern that must or must not match the output file, or the file named in "path".
    - unchanged: the file in "path" must be byte-identical to the eval input in "fixture".
    - behavior: runs the script in a throwaway Docker container (no network, read-only root, all
      capabilities dropped, memory, process, and time limits, the fixture copied in read-only) and checks
      its exit code, stdout, stderr, and the files it leaves behind. Nothing in the container is writable
      from the host: results come back only through the container's output, capped in size and framed
      with a nonce made after the script's processes are killed. The host kills a container that runs past
      its deadline or writes too much. Without Docker, or without the image, behavior checks are skipped;
      they never run the script on the host.

    A check whose tool is missing is reported as skipped and does not count toward the score. A check the
    harness itself could not complete (the container crashed, setup failed) is reported as an error, and
    the output's "invalid" field says why: such a grade must not be counted.

    .PARAMETER Fingerprint
    Print the grading environment (tool versions, sandbox image) as JSON instead of grading. The runner
    folds it into its cache key, so a grade made with a check skipped is never reused once the tool exists.

    This file is part of the eval harness: the agent under test never sees it, and an improvement loop must
    never edit it.

    .PARAMETER WorkDir
    The agent's working directory, which holds the output file.

    .PARAMETER EvalJson
    One entry of evals.json, as JSON.

    .EXAMPLE
    pwsh -NoProfile -File grade.ps1 -WorkDir C:\Temp\run1\work -EvalJson '{"id":"x","dialect":"bash","output":"out.sh","assertions":[]}'

    .OUTPUTS
    System.String. One line of JSON: id, passed, failed, skipped, score, and per-assertion results.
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

    [Parameter(Mandatory, ParameterSetName = 'Fingerprint')]
    [switch]$Fingerprint
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The sandbox image needs bash, dash, coreutils, findutils, tar, gzip, curl, wget, and git.
$SandboxImage = if ($env:SKILL_EVAL_IMAGE) { $env:SKILL_EVAL_IMAGE } else { 'mcr.microsoft.com/devcontainers/base:ubuntu24.04' }
$BehaviorTimeoutSeconds = 30
# The host gives a container this long in all, then kills it: the script's own timeout plus setup.
$SandboxDeadlineSeconds = 120
# Each captured stream is cut to this many bytes inside the container.
$MaxCaptureBytes = 65536
# The host reads at most this much container output, then kills the container.
$MaxStreamBytes = 4MB

function Find-ShellTool {
    <# Returns the path of the first usable tool among Name, skipping the WSL launchers. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string[]]$Name
    )

    foreach ($Candidate in $Name) {
        $Commands = Get-Command -Name $Candidate -CommandType Application -ErrorAction SilentlyContinue
        foreach ($Command in $Commands) {
            # System32 and WindowsApps hold the WSL launchers, which cannot see Windows paths.
            if ($Command.Source -notmatch '\\Windows\\System32\\|\\WindowsApps\\') {
                $Command.Source
                return
            }
        }
    }
    if ($IsWindows) {
        # Git for Windows ships bash, sh, and dash outside the PATH that pwsh sees.
        foreach ($Candidate in $Name) {
            foreach ($Folder in @('Git\bin', 'Git\usr\bin')) {
                $GitTool = Join-Path -Path $env:ProgramFiles -ChildPath ('{0}\{1}.exe' -f $Folder, $Candidate)
                if (Test-Path -LiteralPath $GitTool) {
                    $GitTool
                    return
                }
            }
        }
    }
}

function Invoke-Tool {
    <# Runs an executable and returns its exit code and combined output. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$FilePath,

        [string[]]$ArgumentList = @(),

        [string]$WorkingDirectory
    )

    if ($WorkingDirectory) {
        Push-Location -LiteralPath $WorkingDirectory
    }
    try {
        $Output = & $FilePath @ArgumentList 2>&1 | Out-String
        [pscustomobject]@{
            ExitCode = $LASTEXITCODE
            Output   = $Output.Trim()
        }
    }
    finally {
        if ($WorkingDirectory) {
            Pop-Location
        }
    }
}

function New-Result {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Type,

        [Parameter(Mandatory)]
        [string]$Description,

        [Parameter(Mandatory)]
        [ValidateSet('pass', 'fail', 'skip', 'error')]
        [string]$Status,

        [string]$Detail = ''
    )

    if ($Detail.Length -gt 400) {
        $Detail = $Detail.Substring(0, 400)
    }
    [pscustomobject]@{
        type        = $Type
        description = $Description
        status      = $Status
        detail      = $Detail
    }
}

function Get-OptionalValue {
    <# Returns a property of a JSON object, or Default when it is absent. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$Name,

        [object]$Default = $null
    )

    if ($InputObject.PSObject.Properties[$Name]) {
        $InputObject.$Name
    }
    else {
        $Default
    }
}

function Test-SandboxReady {
    <# Returns $null when Docker and the sandbox image are usable, otherwise the reason they are not. #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $Docker = Get-Command -Name 'docker' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $Docker) {
        'docker not installed'
        return
    }
    $null = & $Docker.Source info --format '{{.ServerVersion}}' 2>&1
    if ($LASTEXITCODE -ne 0) {
        'docker engine not running'
        return
    }
    $null = & $Docker.Source image inspect $SandboxImage 2>&1
    if ($LASTEXITCODE -ne 0) {
        ('sandbox image {0} not present; run: docker pull {0}' -f $SandboxImage)
    }
}

function Invoke-SandboxContainer {
    <# Runs docker with a hard deadline and a cap on how much output the host reads. Returns what it saw. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string[]]$ArgumentList,

        [Parameter(Mandatory)]
        [string]$ContainerName
    )

    $StartInfo = [System.Diagnostics.ProcessStartInfo]::new('docker')
    foreach ($Item in $ArgumentList) {
        $StartInfo.ArgumentList.Add($Item)
    }
    $StartInfo.UseShellExecute = $false
    $StartInfo.RedirectStandardOutput = $true
    $StartInfo.RedirectStandardError = $true
    $Process = [System.Diagnostics.Process]::Start($StartInfo)
    # The harness sends the container's stderr to stdout, so this carries only docker's own messages.
    $ErrorTask = $Process.StandardError.ReadToEndAsync()

    $Buffer = [char[]]::new(8192)
    $Output = [System.Text.StringBuilder]::new()
    $Deadline = [datetime]::UtcNow.AddSeconds($SandboxDeadlineSeconds)
    $TimedOut = $false
    $Overflow = $false
    $ReadTask = $null
    while ($true) {
        if (-not $ReadTask) {
            $ReadTask = $Process.StandardOutput.ReadAsync($Buffer, 0, $Buffer.Length)
        }
        $Remaining = ($Deadline - [datetime]::UtcNow).TotalMilliseconds
        if ($Remaining -le 0) {
            $TimedOut = $true
            break
        }
        if (-not $ReadTask.Wait([int][math]::Min($Remaining, 1000))) {
            continue
        }
        $Count = $ReadTask.Result
        $ReadTask = $null
        if ($Count -eq 0) {
            break
        }
        $null = $Output.Append($Buffer, 0, $Count)
        if ($Output.Length -gt $MaxStreamBytes) {
            $Overflow = $true
            break
        }
    }

    if ($TimedOut -or $Overflow) {
        $null = & docker kill $ContainerName 2>&1
        if (-not $Process.WaitForExit(30000)) {
            $Process.Kill($true)
        }
    }
    $Process.WaitForExit()
    $ErrorText = if ($ErrorTask.Wait(5000)) { $ErrorTask.Result } else { '' }
    if ($ErrorText.Length -gt 2000) {
        $ErrorText = $ErrorText.Substring(0, 2000)
    }

    [pscustomobject]@{
        ExitCode = $Process.ExitCode
        StdOut   = $Output.ToString()
        StdErr   = $ErrorText.Trim()
        TimedOut = $TimedOut
        Overflow = $Overflow
    }
}

function Invoke-SandboxBehavior {
    <# Runs the script once in a sandbox container and checks what it did. Returns a result. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [object]$Behavior,

        [Parameter(Mandatory)]
        [string]$ScriptPath,

        [Parameter(Mandatory)]
        [string]$DefaultShell,

        [Parameter(Mandatory)]
        [string]$EvalsDir
    )

    $Description = Get-OptionalValue -InputObject $Behavior -Name 'description' -Default 'behavior'
    $Box = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('skill-eval-box-{0}' -f [guid]::NewGuid().ToString('N'))
    $InDir = Join-Path -Path $Box -ChildPath 'in'
    $DataDir = Join-Path -Path $InDir -ChildPath 'data'
    $null = New-Item -ItemType Directory -Path $DataDir -Force

    try {
        Copy-Item -LiteralPath $ScriptPath -Destination (Join-Path -Path $InDir -ChildPath 'script.sh')
        $Fixture = Get-OptionalValue -InputObject $Behavior -Name 'fixture'
        if ($Fixture) {
            Get-ChildItem -LiteralPath (Join-Path -Path $EvalsDir -ChildPath $Fixture) -Force | ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination $DataDir -Recurse
            }
        }
        $Setup = Get-OptionalValue -InputObject $Behavior -Name 'setup' -Default ''
        [System.IO.File]::WriteAllText((Join-Path -Path $InDir -ChildPath 'setup.sh'), ($Setup -replace "`r", ''))

        # The harness is trusted code; only script.sh comes from the agent under test. Nothing in the
        # container is writable from the host side: results go to tmpfs and leave only through the
        # container's stdout, framed with a nonce made after every process the script started is killed, so
        # the script can neither forge them nor grow them past the size caps.
        $Harness = @(
            'exec 2>&1'
            'set -u'
            'res=/tmp/res'
            'mkdir -p /work/data /work/home "$res"'
            'cp -a /in/data/. /work/data/'
            'export HOME=/work/home'
            'status=ok'
            'code='
            'cd /work/data'
            'if ! bash /in/setup.sh >"$res/setup.log" 2>&1; then'
            '    status=setup-failed'
            'elif ! cd "/work/data/${RUN_CWD:-}"; then'
            '    status=cwd-failed'
            'else'
            ('    timeout -k 5 {0} "$RUN_SHELL" /in/script.sh "$@" >"$res/stdout" 2>"$res/stderr" </dev/null' -f $BehaviorTimeoutSeconds)
            '    code=$?'
            'fi'
            'kill -9 -1 2>/dev/null'
            '# A script that filled the tmpfs leaves no room for the results, so cut its output first.'
            ('for name in stdout stderr setup.log; do [ -f "$res/$name" ] && truncate -s "<{0}" "$res/$name"; done' -f $MaxCaptureBytes)
            '(cd /work && find . -mindepth 1 | sed "s#^\./##" | LC_ALL=C sort) >"$res/files" 2>/dev/null'
            'printf "%s" "$code" >"$res/exit"'
            'nonce=$(od -An -N16 -tx1 /dev/urandom | tr -d " \n")'
            'printf "\n@@result %s %s\n" "$nonce" "$status"'
            'for name in exit stdout stderr files setup.log; do'
            '    [ -f "$res/$name" ] || continue'
            ('    printf "@@%s %s %s\n" "$nonce" "$name" "$(head -c {0} "$res/$name" | base64 -w0)"' -f $MaxCaptureBytes)
            'done'
        ) -join "`n"
        [System.IO.File]::WriteAllText((Join-Path -Path $InDir -ChildPath 'harness.sh'), $Harness + "`n")

        $Shell = Get-OptionalValue -InputObject $Behavior -Name 'shell' -Default $DefaultShell
        $ContainerName = 'skill-eval-{0}' -f [guid]::NewGuid().ToString('N')
        $DockerArgs = [System.Collections.Generic.List[string]]::new()
        foreach ($Item in @('run', '--rm', '--name', $ContainerName, '--network', 'none', '--read-only', '--cap-drop', 'ALL', '--security-opt', 'no-new-privileges', '--pids-limit', '256', '--memory', '512m', '--memory-swap', '512m', '--cpus', '1', '--tmpfs', '/work:rw,exec,size=64m', '--tmpfs', '/tmp:rw,size=16m')) {
            $DockerArgs.Add($Item)
        }
        $DockerArgs.Add('--mount')
        $DockerArgs.Add(('type=bind,source={0},target=/in,readonly' -f $InDir))
        $DockerArgs.Add('-e')
        $DockerArgs.Add(('RUN_SHELL={0}' -f $Shell))
        $DockerArgs.Add('-e')
        $DockerArgs.Add(('RUN_CWD={0}' -f (Get-OptionalValue -InputObject $Behavior -Name 'cwd' -Default '')))
        $Environment = Get-OptionalValue -InputObject $Behavior -Name 'env'
        if ($Environment) {
            foreach ($Property in $Environment.PSObject.Properties) {
                $DockerArgs.Add('-e')
                $DockerArgs.Add(('{0}={1}' -f $Property.Name, $Property.Value))
            }
        }
        $DockerArgs.Add($SandboxImage)
        $DockerArgs.Add('bash')
        $DockerArgs.Add('/in/harness.sh')
        foreach ($Argument in @(Get-OptionalValue -InputObject $Behavior -Name 'args' -Default @())) {
            $DockerArgs.Add([string]$Argument)
        }

        $Run = Invoke-SandboxContainer -ArgumentList $DockerArgs -ContainerName $ContainerName
        if ($Run.Overflow) {
            return (New-Result -Type 'behavior' -Description $Description -Status 'fail' -Detail ('the script wrote more than {0} bytes to the container output' -f $MaxStreamBytes))
        }
        if ($Run.TimedOut) {
            return (New-Result -Type 'behavior' -Description $Description -Status 'fail' -Detail ('the container did not finish within {0}s and was killed' -f $SandboxDeadlineSeconds))
        }

        # Only the last result marker counts: anything the script printed came before it.
        $Markers = [regex]::Matches($Run.StdOut, '(?m)^@@result ([0-9a-f]{32}) (\S+)\r?$')
        if ($Markers.Count -eq 0) {
            return (New-Result -Type 'behavior' -Description $Description -Status 'error' -Detail ('sandbox produced no result (docker exit {0}): {1}' -f $Run.ExitCode, $Run.StdErr))
        }
        $Nonce = $Markers[$Markers.Count - 1].Groups[1].Value
        $HarnessStatus = $Markers[$Markers.Count - 1].Groups[2].Value
        $Captured = @{}
        $TailText = $Run.StdOut.Substring($Markers[$Markers.Count - 1].Index)
        foreach ($Match in [regex]::Matches($TailText, ('(?m)^@@{0} (\S+) ([A-Za-z0-9+/=]*)\r?$' -f $Nonce))) {
            $Captured[$Match.Groups[1].Value] = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Match.Groups[2].Value))
        }
        if ($HarnessStatus -ne 'ok') {
            $Log = if ($Captured.ContainsKey('setup.log')) { $Captured['setup.log'] } else { '' }
            return (New-Result -Type 'behavior' -Description $Description -Status 'error' -Detail ('harness {0}: {1}' -f $HarnessStatus, $Log))
        }

        $ExitText = if ($Captured.ContainsKey('exit')) { $Captured['exit'].Trim() } else { '' }
        if ($ExitText -notmatch '^\d+$') {
            return (New-Result -Type 'behavior' -Description $Description -Status 'error' -Detail ('sandbox returned no exit code: {0}' -f $ExitText))
        }
        $ExitCode = [int]$ExitText
        $StdOut = if ($Captured.ContainsKey('stdout')) { $Captured['stdout'] } else { '' }
        $StdErr = if ($Captured.ContainsKey('stderr')) { $Captured['stderr'] } else { '' }
        $Files = if ($Captured.ContainsKey('files')) { @($Captured['files'] -split "`n" | Where-Object { $_ }) } else { @() }
        $Problems = [System.Collections.Generic.List[string]]::new()

        $Expected = Get-OptionalValue -InputObject $Behavior -Name 'expect_exit' -Default 0
        $ExitOk = if ($Expected -eq 'nonzero') {
            $ExitCode -ne 0
        }
        else {
            @($Expected) -contains $ExitCode
        }
        if ($ExitCode -eq 124 -or $ExitCode -eq 137) {
            $Problems.Add(('timed out after {0}s or was killed (exit {1})' -f $BehaviorTimeoutSeconds, $ExitCode))
        }
        elseif (-not $ExitOk) {
            $Problems.Add(('exit {0}, expected {1}' -f $ExitCode, ($Expected -join ' or ')))
        }

        $Checks = @(
            @{ Name = 'stdout'; Text = $StdOut; Want = $true }
            @{ Name = 'not_stdout'; Text = $StdOut; Want = $false }
            @{ Name = 'stderr'; Text = $StdErr; Want = $true }
            @{ Name = 'not_stderr'; Text = $StdErr; Want = $false }
            @{ Name = 'files'; Text = ($Files -join "`n"); Want = $true }
            @{ Name = 'not_files'; Text = ($Files -join "`n"); Want = $false }
        )
        foreach ($Check in $Checks) {
            foreach ($Pattern in @(Get-OptionalValue -InputObject $Behavior -Name $Check.Name -Default @())) {
                $Found = [regex]::IsMatch($Check.Text, ('(?m){0}' -f $Pattern))
                if ($Found -ne $Check.Want) {
                    $Problems.Add(('{0} {1}' -f $Check.Name, $Pattern))
                }
            }
        }
        $FileCount = Get-OptionalValue -InputObject $Behavior -Name 'file_count'
        if ($FileCount) {
            $Count = @($Files | Where-Object { $_ -match $FileCount.pattern }).Count
            if ($Count -ne [int]$FileCount.count) {
                $Problems.Add(('{0} files match {1}, expected {2}' -f $Count, $FileCount.pattern, $FileCount.count))
            }
        }

        if ($Problems.Count -eq 0) {
            New-Result -Type 'behavior' -Description $Description -Status 'pass'
        }
        else {
            $Tail = if ($StdErr.Length -gt 150) { $StdErr.Substring(0, 150) } else { $StdErr }
            New-Result -Type 'behavior' -Description $Description -Status 'fail' -Detail (('{0} | stderr: {1}' -f ($Problems -join '; '), $Tail))
        }
    }
    finally {
        Remove-Item -LiteralPath $Box -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($Fingerprint) {
    # Everything besides the files that decides which checks run and how: a cached grade is reused only
    # while this stays the same.
    $Tools = [ordered]@{}
    foreach ($Name in @('shfmt', 'shellcheck', 'bash', 'dash')) {
        $Path = Find-ShellTool -Name $Name
        $Tools[$Name] = if ($Path) { (Invoke-Tool -FilePath $Path -ArgumentList @('--version')).Output -replace '\s+', ' ' } else { 'missing' }
        if ($Name -eq 'dash' -and $Path) {
            # dash has no --version; its presence is what matters.
            $Tools[$Name] = 'present'
        }
    }
    $Problem = Test-SandboxReady
    $Tools['sandbox'] = if ($Problem) { $Problem } else { (& docker image inspect $SandboxImage --format '{{.Id}}' 2>&1 | Out-String).Trim() }
    $Tools | ConvertTo-Json -Compress
    return
}

$Eval = $EvalJson | ConvertFrom-Json
$EvalsDir = $PSScriptRoot
$Dialect = if ((Get-OptionalValue -InputObject $Eval -Name 'dialect') -eq 'posix') { 'posix' } else { 'bash' }
$OutputName = Get-OptionalValue -InputObject $Eval -Name 'output' -Default 'out.sh'
$OutputPath = Join-Path -Path $WorkDir -ChildPath $OutputName
$BaseMode = Get-OptionalValue -InputObject $Eval -Name 'base' -Default 'script'
$SkipBase = @(Get-OptionalValue -InputObject $Eval -Name 'skip_base' -Default @())
$ShfmtMode = Get-OptionalValue -InputObject $Eval -Name 'shfmt' -Default 'house'
$Results = [System.Collections.Generic.List[pscustomobject]]::new()
$OutputExists = Test-Path -LiteralPath $OutputPath -PathType Leaf

$Status = if ($OutputExists) { 'pass' } else { 'fail' }
$Results.Add((New-Result -Type 'file_exists' -Description ('{0} was written' -f $OutputName) -Status $Status))

if ($OutputExists -and $BaseMode -eq 'script') {
    $Raw = [System.IO.File]::ReadAllText($OutputPath)
    $Lines = $Raw -split "`n"
    $Code = ($Lines | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
    $BaseResults = [System.Collections.Generic.List[pscustomobject]]::new()

    $Status = if ($Raw.Contains("`r")) { 'fail' } else { 'pass' }
    $BaseResults.Add((New-Result -Type 'lf_endings' -Description 'LF line endings' -Status $Status))

    $ShebangPattern = if ($Dialect -eq 'posix') { '^#!/bin/sh\s*$' } else { '^#!/usr/bin/env bash\s*$|^#!/bin/bash\s*$' }
    $Status = if ($Lines[0].TrimEnd("`r") -match $ShebangPattern) { 'pass' } else { 'fail' }
    $BaseResults.Add((New-Result -Type 'shebang' -Description ('shebang names {0}' -f $Dialect) -Status $Status -Detail $Lines[0]))

    $StrictPattern = if ($Dialect -eq 'posix') { '(?m)^\s*set -eu\b' } else { '(?m)^\s*set -euo pipefail\b' }
    $Status = if ($Raw -match $StrictPattern) { 'pass' } else { 'fail' }
    $BaseResults.Add((New-Result -Type 'strict_mode' -Description 'strict mode set' -Status $Status))

    $Shfmt = Find-ShellTool -Name 'shfmt'
    if ($Shfmt) {
        if ($ShfmtMode -eq 'project') {
            # Plain shfmt -d reads the project's .editorconfig, as the skill says to do in such a project.
            $Run = Invoke-Tool -FilePath $Shfmt -ArgumentList @('-d', $OutputName) -WorkingDirectory $WorkDir
            $Description = 'shfmt -d (project .editorconfig) prints no diff'
        }
        else {
            $Run = Invoke-Tool -FilePath $Shfmt -ArgumentList @('-d', '-i', '4', '-ci', '-bn', '-ln', $Dialect, $OutputPath)
            $Description = 'shfmt -d (house flags) prints no diff'
        }
        $Status = if ($Run.ExitCode -eq 0) { 'pass' } else { 'fail' }
        $BaseResults.Add((New-Result -Type 'shfmt' -Description $Description -Status $Status -Detail $Run.Output))
    }
    else {
        $BaseResults.Add((New-Result -Type 'shfmt' -Description 'shfmt -d prints no diff' -Status 'skip' -Detail 'shfmt not found'))
    }

    $ShellNames = if ($Dialect -eq 'posix') { @('dash', 'sh') } else { @('bash') }
    $Shell = Find-ShellTool -Name $ShellNames
    if ($Shell) {
        # Git Bash and MSYS dash treat backslashes as escapes; forward slashes work on every platform.
        $Run = Invoke-Tool -FilePath $Shell -ArgumentList @('-n', ($OutputPath -replace '\\', '/'))
        $Status = if ($Run.ExitCode -eq 0) { 'pass' } else { 'fail' }
        $BaseResults.Add((New-Result -Type 'syntax' -Description ('{0} -n parses it' -f (Split-Path -Path $Shell -Leaf)) -Status $Status -Detail $Run.Output))
    }
    else {
        $BaseResults.Add((New-Result -Type 'syntax' -Description 'shell -n parses it' -Status 'skip' -Detail 'no shell found'))
    }

    $ShellCheck = Find-ShellTool -Name 'shellcheck'
    if ($ShellCheck) {
        $ShellCheckDialect = if ($Dialect -eq 'posix') { 'sh' } else { 'bash' }
        $Run = Invoke-Tool -FilePath $ShellCheck -ArgumentList @('-s', $ShellCheckDialect, $OutputPath)
        $Status = if ($Run.ExitCode -eq 0) { 'pass' } else { 'fail' }
        $BaseResults.Add((New-Result -Type 'shellcheck' -Description 'shellcheck is clean' -Status $Status -Detail $Run.Output))
    }
    else {
        $BaseResults.Add((New-Result -Type 'shellcheck' -Description 'shellcheck is clean' -Status 'skip' -Detail 'shellcheck not found'))
    }

    $LastLine = ($Lines | Where-Object { $_.Trim() -and $_ -notmatch '^\s*#' } | Select-Object -Last 1)
    $Status = if ($LastLine -and $LastLine.Trim() -match '^main "\$@"$') { 'pass' } else { 'fail' }
    $BaseResults.Add((New-Result -Type 'main_entry' -Description 'ends with main "$@"' -Status $Status -Detail ([string]$LastLine)))

    $Status = if ($Code.Contains('`')) { 'fail' } else { 'pass' }
    $BaseResults.Add((New-Result -Type 'no_backticks' -Description 'uses $(...) not backticks' -Status $Status))

    foreach ($Result in $BaseResults) {
        if ($SkipBase -notcontains $Result.type) {
            $Results.Add($Result)
        }
    }
}

$SandboxProblem = $null
$SandboxChecked = $false
foreach ($Assertion in $Eval.assertions) {
    $Description = Get-OptionalValue -InputObject $Assertion -Name 'description' -Default $Assertion.type
    switch ($Assertion.type) {
        { $_ -in 'regex', 'not_regex' } {
            $Target = Join-Path -Path $WorkDir -ChildPath (Get-OptionalValue -InputObject $Assertion -Name 'path' -Default $OutputName)
            if (-not (Test-Path -LiteralPath $Target -PathType Leaf)) {
                $Results.Add((New-Result -Type $Assertion.type -Description $Description -Status 'fail' -Detail 'file missing'))
                continue
            }
            $Matched = [regex]::IsMatch([System.IO.File]::ReadAllText($Target), $Assertion.pattern)
            $Status = if ($Matched -eq ($Assertion.type -eq 'regex')) { 'pass' } else { 'fail' }
            $Results.Add((New-Result -Type $Assertion.type -Description $Description -Status $Status -Detail $Assertion.pattern))
        }
        'unchanged' {
            $Target = Join-Path -Path $WorkDir -ChildPath $Assertion.path
            $Original = Join-Path -Path $EvalsDir -ChildPath $Assertion.fixture
            $Same = (Test-Path -LiteralPath $Target -PathType Leaf) -and ((Get-FileHash -LiteralPath $Target).Hash -eq (Get-FileHash -LiteralPath $Original).Hash)
            $Status = if ($Same) { 'pass' } else { 'fail' }
            $Results.Add((New-Result -Type 'unchanged' -Description $Description -Status $Status -Detail $Assertion.path))
        }
        'behavior' {
            if (-not $OutputExists) {
                $Results.Add((New-Result -Type 'behavior' -Description $Description -Status 'fail' -Detail 'no script to run'))
                continue
            }
            if (-not $SandboxChecked) {
                $SandboxProblem = Test-SandboxReady
                $SandboxChecked = $true
            }
            if ($SandboxProblem) {
                $Results.Add((New-Result -Type 'behavior' -Description $Description -Status 'skip' -Detail $SandboxProblem))
                continue
            }
            $DefaultShell = if ($Dialect -eq 'posix') { 'dash' } else { 'bash' }
            $Results.Add((Invoke-SandboxBehavior -Behavior $Assertion -ScriptPath $OutputPath -DefaultShell $DefaultShell -EvalsDir $EvalsDir))
        }
        default {
            $Results.Add((New-Result -Type ([string]$Assertion.type) -Description $Description -Status 'skip' -Detail 'unknown assertion type'))
        }
    }
}

$Passed = @($Results | Where-Object { $_.status -eq 'pass' }).Count
$Failed = @($Results | Where-Object { $_.status -eq 'fail' }).Count
$Skipped = @($Results | Where-Object { $_.status -eq 'skip' }).Count
$Errors = @($Results | Where-Object { $_.status -eq 'error' })
$Counted = $Passed + $Failed
$Score = if ($Counted -gt 0) { [math]::Round($Passed / $Counted, 4) } else { 0 }

# An error is the harness's failure, not the script's: the grade is invalid and must not be counted.
[pscustomobject]@{
    id      = $Eval.id
    passed  = $Passed
    failed  = $Failed
    skipped = $Skipped
    score   = $Score
    invalid = if ($Errors.Count) { ($Errors | ForEach-Object { '{0}: {1}' -f $_.description, $_.detail }) -join '; ' } else { $null }
    results = $Results
} | ConvertTo-Json -Depth 5 -Compress
