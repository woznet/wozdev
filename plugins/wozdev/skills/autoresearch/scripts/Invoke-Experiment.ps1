<#
    .SYNOPSIS
    Runs a metric or guard command several times and reports the measured values.

    .DESCRIPTION
    The meter for the autoresearch skill. Runs Command Runs times in a child PowerShell process, each run
    limited to TimeoutSeconds, and appends every run's output to LogPath.

    In metric mode (the default) the metric of a run is the last number inside the last match of Pattern
    in its stdout, or in its stderr when stdout has no match. The result reports every value with the median, min, max, spread
    (max - min), and spread relative to the median.

    In guard mode (-Guard) no metric is read: a run passes when its exit code is 0.

    Exit code 0 means every run exited 0 and, in metric mode, produced a metric. Exit code 1 means at least
    one run failed, timed out, or produced no metric; the result still reports what was measured. Exit
    code 2 means the arguments were invalid and nothing ran.

    .PARAMETER Command
    The command to run, as PowerShell source. It runs with -NoProfile in a new process of the same
    PowerShell edition that runs this script.

    .PARAMETER Pattern
    Metric mode only. A .NET regular expression that matches the line or text holding the metric, such as
    'mean: [0-9.]+'. It is matched one line at a time, so ^ and $ anchor to a line, as grep does in the
    bash meter. Numbers with thousands separators are not supported.

    .PARAMETER Runs
    How many times to run the command, 1 to 100. Default 5 in metric mode, 1 in guard mode.

    .PARAMETER TimeoutSeconds
    Per-run limit, 1 to 86400. A run that exceeds it is stopped and counted as a failure. Default 600.

    .PARAMETER LogPath
    File that receives every run's output. It is replaced at the start of each call; its folder is
    created when missing.

    .PARAMETER Guard
    Pass/fail mode: no Pattern, success is exit code 0.

    .PARAMETER AsJson
    Emit the result as one line of compressed JSON instead of an object.

    .EXAMPLE
    pwsh -NoProfile -File Invoke-Experiment.ps1 -Command 'npm run bench' -Pattern 'mean: [0-9.]+' -LogPath docs/woz-docs/autoresearch/demo/run.log -AsJson
    Measures the benchmark five times and prints the result as JSON.

    .EXAMPLE
    pwsh -NoProfile -File Invoke-Experiment.ps1 -Command 'npm test' -Guard -LogPath docs/woz-docs/autoresearch/demo/guard.log -AsJson
    Runs the tests once and reports whether they passed.

    .OUTPUTS
    System.Management.Automation.PSCustomObject, or System.String with -AsJson.
#>
[CmdletBinding()]
[OutputType([pscustomobject], [string])]
param(
    [string]$Command,

    [string]$Pattern,

    # Strings, validated below, so a malformed number exits 2 like any other bad argument.
    [string]$Runs = '',

    [string]$TimeoutSeconds = '600',

    [string]$LogPath,

    [switch]$Guard,

    [switch]$AsJson,

    # Catches misspelled or extra arguments so they exit 2 instead of failing parameter binding.
    [Parameter(ValueFromRemainingArguments)]
    [string[]]$UnknownArgument
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Stop-WithUsageError {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Message
    )

    [Console]::Error.WriteLine(('Invoke-Experiment: {0}' -f $Message))
    exit 2
}

function Get-LastMatch {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Text,

        [Parameter(Mandatory)]
        [regex]$Regex
    )

    # Match line by line, as grep does in the bash meter, so no pattern spans a line break.
    $LastMatch = $null
    foreach ($Line in ($Text -split '\r?\n')) {
        # Skip empty matches, as grep -o does, so a pattern such as '[0-9.]*' behaves the same in both meters.
        foreach ($Match in $Regex.Matches($Line)) {
            if ($Match.Length -gt 0) {
                $LastMatch = $Match.Value
            }
        }
    }
    $LastMatch
}

function Get-MetricValue {
    [CmdletBinding()]
    [OutputType([double])]
    param(
        [Parameter(Mandatory)]
        [string]$LastMatch
    )

    # A minus is a sign only when no letter, digit, or dot comes before it: "10-20ms" is 20, not -20.
    $Numbers = [regex]::Matches($LastMatch,'(?:(?<![0-9A-Za-z.])-)?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][-+]?[0-9]+)?')
    if ($Numbers.Count -eq 0) {
        return
    }
    # A number too large for a double is no measurement: .NET Framework (Windows PowerShell 5.1) fails
    # to parse it, and .NET Core parses it as infinity.
    $Value = 0.0
    $Parsed = [double]::TryParse($Numbers[$Numbers.Count - 1].Value, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$Value)
    if (-not $Parsed -or [double]::IsInfinity($Value) -or [double]::IsNaN($Value)) {
        return
    }
    $Value
}

function Get-Median {
    [CmdletBinding()]
    [OutputType([double])]
    param(
        [Parameter(Mandatory)]
        [double[]]$Value
    )

    $Sorted = [double[]]($Value | Sort-Object)
    $Middle = [int][math]::Floor($Sorted.Count / 2)
    if ($Sorted.Count % 2 -eq 1) {
        $Sorted[$Middle]
    }
    else {
        ($Sorted[$Middle - 1] + $Sorted[$Middle]) / 2
    }
}

function Invoke-CommandRun {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Executable,

        [Parameter(Mandatory)]
        [string]$ScriptPath,

        [Parameter(Mandatory)]
        [int]$TimeoutSeconds
    )

    $StartInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $StartInfo.FileName = $Executable
    # -File, not -EncodedCommand: with an encoded command Windows PowerShell 5.1 writes redirected errors
    # as CLIXML, which would leave unreadable XML in the log.
    $StartInfo.Arguments = ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f $ScriptPath)
    $StartInfo.UseShellExecute = $false
    # The child starts where the caller is. In a long-lived session the PowerShell location and the
    # .NET process folder differ, and the command must run against the caller's tree.
    $StartInfo.WorkingDirectory = (Get-Location -PSProvider FileSystem).ProviderPath
    $StartInfo.RedirectStandardOutput = $true
    $StartInfo.RedirectStandardError = $true
    $StartInfo.RedirectStandardInput = $true
    $StartInfo.CreateNoWindow = $true

    $LimitMs = $TimeoutSeconds * 1000
    $Watch = [System.Diagnostics.Stopwatch]::StartNew()
    $Process = [System.Diagnostics.Process]::Start($StartInfo)
    try {
        # Close input at once: a command that prompts gets end-of-input and fails instead of waiting.
        $Process.StandardInput.Close()
        # Read both streams asynchronously so a full pipe buffer cannot deadlock the child.
        $StdOutTask = $Process.StandardOutput.ReadToEndAsync()
        $StdErrTask = $Process.StandardError.ReadToEndAsync()
        # WaitForExit(int) returns when the child exits; it does not wait for the pipes to close. Wait in
        # short slices: one long blocking call would keep Ctrl+C from stopping the meter until it returned.
        $TimedOut = $false
        while (-not $Process.WaitForExit(200)) {
            if ($Watch.ElapsedMilliseconds -ge $LimitMs) {
                $TimedOut = $true
                break
            }
        }
        if ($TimedOut) {
            Stop-ProcessTree -Process $Process
            $null = $Process.WaitForExit(5000)
        }
        $ExitCode = if ($TimedOut) { -1 } else { $Process.ExitCode }

        # A grandchild that inherited the pipes (a build server, a stray node.exe) can keep them open
        # after the child exits, and nothing it writes later belongs to this run. Give the pipes a
        # short grace to drain instead of waiting for that process to end.
        $StreamsClosed = [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($StdOutTask, $StdErrTask), 5000)
        $Watch.Stop()

        $StdOut = ''
        $StdErr = ''
        $Output = if ($StreamsClosed) {
            $StdOut = $StdOutTask.Result
            $StdErr = $StdErrTask.Result
            ('{0}{1}{2}' -f $StdOut, [Environment]::NewLine, $StdErr)
        }
        else {
            '[meter] output lost: a process the command started (often a build server) still holds its output open; stop it from lingering, for example dotnet build --disable-build-servers, -nodeReuse:false, or gradle --no-daemon'
        }
        [pscustomobject]@{
            ExitCode      = $ExitCode
            TimedOut      = $TimedOut
            StreamsClosed = $StreamsClosed
            Seconds       = [math]::Round($Watch.Elapsed.TotalSeconds, 3)
            Output        = $Output
            StdOut        = $StdOut
            StdErr        = $StdErr
        }
    }
    finally {
        # A meter stopped mid-run (Ctrl+C) must not leave the command running.
        if (-not $Process.HasExited) {
            Stop-ProcessTree -Process $Process
        }
        $Process.Dispose()
    }
}

function Stop-ProcessTree {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Diagnostics.Process]$Process
    )

    try {
        # Kill(bool) stops the whole process tree on .NET Core 3 and later (PowerShell 7).
        $Process.Kill($true)
        return
    }
    catch [System.Management.Automation.MethodException] {
        # Windows PowerShell 5.1 has only Kill(), which would leave the child's children running.
        $null = $_
    }
    catch {
        # The process may already have exited between the wait and the kill.
        return
    }
    if ([Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
        # taskkill reports children that already exited on stderr. Under 'Stop', Windows PowerShell
        # 5.1 turns any native stderr line into a terminating error, so relax it for this call only.
        $ErrorActionPreference = 'Continue'
        $TaskKill = Join-Path -Path ([Environment]::SystemDirectory) -ChildPath 'taskkill.exe'
        try {
            $null = & $TaskKill /T /F /PID $Process.Id 2>&1
        }
        catch {
            $null = $_
        }
    }
    else {
        try {
            $Process.Kill()
        }
        catch {
            $null = $_
        }
    }
}

# Validate everything before running anything, so a bad call never half-runs.
if ($UnknownArgument) {
    Stop-WithUsageError -Message ('unknown or extra argument: {0}' -f ($UnknownArgument -join ' '))
}
if ([string]::IsNullOrWhiteSpace($Command)) {
    Stop-WithUsageError -Message '-Command is required.'
}
if ([string]::IsNullOrWhiteSpace($LogPath)) {
    Stop-WithUsageError -Message '-LogPath is required.'
}
$MetricRegex = $null
if ($Guard) {
    if ($Pattern) {
        Stop-WithUsageError -Message '-Pattern is not used with -Guard.'
    }
}
else {
    if ([string]::IsNullOrWhiteSpace($Pattern)) {
        Stop-WithUsageError -Message '-Pattern is required in metric mode (or pass -Guard).'
    }
    try {
        $MetricRegex = [regex]::new($Pattern)
    }
    catch {
        Stop-WithUsageError -Message ('-Pattern is not a valid regular expression: {0}' -f $_.Exception.Message)
    }
}
if ($Runs -ne '' -and $Runs -notmatch '^[0-9]{1,3}$') {
    Stop-WithUsageError -Message '-Runs must be a whole number between 1 and 100.'
}
if ($TimeoutSeconds -notmatch '^[0-9]{1,5}$') {
    Stop-WithUsageError -Message '-TimeoutSeconds must be a whole number between 1 and 86400.'
}
$RunCount = if ($Runs -ne '') { [int]$Runs } elseif ($Guard) { 1 } else { 5 }
$TimeoutLimit = [int]$TimeoutSeconds
if ($RunCount -lt 1 -or $RunCount -gt 100) {
    Stop-WithUsageError -Message '-Runs must be between 1 and 100.'
}
if ($TimeoutLimit -lt 1 -or $TimeoutLimit -gt 86400) {
    Stop-WithUsageError -Message '-TimeoutSeconds must be between 1 and 86400.'
}

# A log that cannot be created is a bad argument (exit 2), not a failed run: nothing has run yet.
try {
    $LogFullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogPath)
    $LogFolder = Split-Path -Path $LogFullPath -Parent
    if ($LogFolder -and -not (Test-Path -LiteralPath $LogFolder -PathType Container)) {
        $null = New-Item -ItemType Directory -Path $LogFolder -Force
    }
    Set-Content -LiteralPath $LogFullPath -Value ('# {0} {1}' -f (Get-Date -Format 'o'), $Command) -Encoding UTF8
}
catch {
    Stop-WithUsageError -Message ('cannot write the log {0}: {1}' -f $LogPath, $_.Exception.Message)
}

# The final statement decides, as with bash -c: success is exit 0, whatever earlier statements returned.
# A failed final statement exits with a native command's nonzero code when there is one, else 1.
# Windows PowerShell 5.1 also reports failure when a native command that exited 0 wrote to stderr under
# 2>&1; those errors (NativeCommandError for the first line, NativeCommandErrorMessage for the rest)
# alone are not a failure.
$Wrapped = @(
    '$ProgressPreference = "SilentlyContinue"'
    '$global:LASTEXITCODE = $null'
    '$Error.Clear()'
    $Command
    'if ($?) { exit 0 }'
    'if ($LASTEXITCODE) { exit $LASTEXITCODE }'
    'if ($Error.Count -gt 0 -and $Error[0].FullyQualifiedErrorId -in @("NativeCommandError", "NativeCommandErrorMessage")) { exit 0 }'
    'exit 1'
) -join [Environment]::NewLine
$Executable = (Get-Process -Id $PID).Path
# The wrapper goes to the temp folder, never the repository, and is removed when the meter ends.
# UTF-8 with a BOM so Windows PowerShell 5.1 reads non-ASCII text in the command correctly.
$WrapperPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('invoke-experiment-{0}.ps1' -f [guid]::NewGuid())
[System.IO.File]::WriteAllText($WrapperPath, $Wrapped, [System.Text.UTF8Encoding]::new($true))

$Values = [System.Collections.Generic.List[double]]::new()
$Seconds = [System.Collections.Generic.List[double]]::new()
$ExitCodes = [System.Collections.Generic.List[int]]::new()
$Failures = 0
$TimedOutCount = 0

try {
    for ($Index = 1; $Index -le $RunCount; $Index++) {
        $Run = Invoke-CommandRun -Executable $Executable -ScriptPath $WrapperPath -TimeoutSeconds $TimeoutLimit
        $Seconds.Add($Run.Seconds)
        $ExitCodes.Add($Run.ExitCode)

        $Failed = $Run.ExitCode -ne 0
        if ($Run.TimedOut) {
            $TimedOutCount++
        }
        $Note = ''
        if (-not $Failed -and -not $Guard) {
            # stdout first: the two streams cannot be put back in time order, and a benchmark
            # prints its result on stdout. stderr is the fallback for tools such as `time`, used only
            # when stdout has no match at all: a match without a usable number is no metric.
            $LastMatch = Get-LastMatch -Text $Run.StdOut -Regex $MetricRegex
            if ($null -eq $LastMatch) {
                $LastMatch = Get-LastMatch -Text $Run.StdErr -Regex $MetricRegex
            }
            $Value = if ($null -ne $LastMatch) { Get-MetricValue -LastMatch $LastMatch } else { $null }
            if ($null -eq $Value) {
                $Failed = $true
                $Note = ' metric=not-found'
            }
            else {
                $Values.Add($Value)
                $Note = (' metric={0}' -f $Value.ToString([System.Globalization.CultureInfo]::InvariantCulture))
            }
        }
        if ($Failed) {
            $Failures++
        }

        $Header = ('=== run {0}/{1} exit={2} timedOut={3} seconds={4}{5} ===' -f $Index, $RunCount, $Run.ExitCode, $Run.TimedOut.ToString().ToLowerInvariant(), $Run.Seconds.ToString([System.Globalization.CultureInfo]::InvariantCulture), $Note)
        Add-Content -LiteralPath $LogFullPath -Value @($Header, $Run.Output) -Encoding UTF8
    }
}
finally {
    Remove-Item -LiteralPath $WrapperPath -Force -ErrorAction Ignore
}

$Median = $null
$Minimum = $null
$Maximum = $null
$Spread = $null
$RelativeSpread = $null
if ($Values.Count -gt 0) {
    $Measured = $Values | Measure-Object -Minimum -Maximum
    $Median = Get-Median -Value $Values.ToArray()
    $Minimum = $Measured.Minimum
    $Maximum = $Measured.Maximum
    $Spread = $Maximum - $Minimum
    if ($Median -ne 0) {
        $RelativeSpread = [math]::Round($Spread / [math]::Abs($Median), 4)
    }
}

$Result = [pscustomobject]@{
    mode           = if ($Guard) { 'guard' } else { 'metric' }
    runs           = $RunCount
    passed         = ($Failures -eq 0)
    values         = $Values.ToArray()
    median         = $Median
    min            = $Minimum
    max            = $Maximum
    spread         = $Spread
    relativeSpread = $RelativeSpread
    seconds        = $Seconds.ToArray()
    failures       = $Failures
    timedOut       = $TimedOutCount
    exitCodes      = $ExitCodes.ToArray()
    log            = $LogFullPath
}

if ($AsJson) {
    $Result | ConvertTo-Json -Compress -Depth 3
}
else {
    $Result
}

if ($Failures -gt 0) {
    exit 1
}
exit 0
