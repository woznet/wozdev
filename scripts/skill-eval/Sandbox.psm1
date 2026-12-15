<#
    .SYNOPSIS
    Runs a command over a copy of a small project in a throwaway Docker container.

    .DESCRIPTION
    Shared by the run-tests command an agent calls during a project eval and by graders/project.ps1. The
    container has no network, a read-only root, no capabilities, and memory, process, time, and output
    limits. The project is staged in a temp folder, mounted read-only, and copied to a tmpfs, so nothing the project's code does
    reaches the host. The result comes back only through the container's output, framed with a nonce made
    after every process the command started is killed.

    The container rules match the writing-shell grader, which keeps its own copy: changing that file would
    invalidate its measured noise floor.

    SKILL_EVAL_PROJECT_IMAGE overrides the image. It needs bash, coreutils, tar, and the project's runtime.
#>
#Requires -Version 7.3

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# node:26.15.0-bookworm-slim. The digest keeps grades comparable when the tag moves.
$DefaultImage = 'node@sha256:4a5807762790d6e489c993634938788d597859e636be4c5219f4f3690119ba2f'
# The command's output is cut to this many bytes inside the container, keeping the start and the end.
$MaxCaptureBytes = 65536
# The host reads at most this much container output, then kills the container.
$MaxStreamBytes = 4MB

function Get-ProjectImage {
    <#
        .SYNOPSIS
        Returns the image project code runs in.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($env:SKILL_EVAL_PROJECT_IMAGE) {
        $env:SKILL_EVAL_PROJECT_IMAGE
    }
    else {
        $DefaultImage
    }
}

function Test-SandboxReady {
    <#
        .SYNOPSIS
        Returns nothing when Docker and the project image are usable, otherwise the reason they are not.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if (-not (Get-Command -Name 'docker' -CommandType Application -ErrorAction SilentlyContinue)) {
        'docker is not installed'
        return
    }
    $null = & docker info --format '{{.ServerVersion}}' 2>&1
    if ($LASTEXITCODE -ne 0) {
        'the docker engine is not running'
        return
    }
    $Image = Get-ProjectImage
    $null = & docker image inspect $Image 2>&1
    if ($LASTEXITCODE -ne 0) {
        ('the image is not present; run: docker pull {0}' -f $Image)
    }
}

function Invoke-Container {
    <# Runs docker with a hard deadline and a cap on how much output the host reads. Returns what it saw. #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string[]]$ArgumentList,

        [Parameter(Mandatory)]
        [string]$ContainerName,

        [Parameter(Mandatory)]
        [int]$DeadlineSeconds
    )

    $StartInfo = [System.Diagnostics.ProcessStartInfo]::new('docker')
    foreach ($Item in $ArgumentList) {
        $StartInfo.ArgumentList.Add($Item)
    }
    $StartInfo.UseShellExecute = $false
    $StartInfo.RedirectStandardOutput = $true
    $StartInfo.RedirectStandardError = $true
    $StartInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $Process = [System.Diagnostics.Process]::Start($StartInfo)
    # The harness sends the container's stderr to stdout, so this carries only docker's own messages.
    $ErrorTask = $Process.StandardError.ReadToEndAsync()

    $Buffer = [char[]]::new(8192)
    $Output = [System.Text.StringBuilder]::new()
    $Deadline = [datetime]::UtcNow.AddSeconds($DeadlineSeconds)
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

function Invoke-ProjectSandbox {
    <#
        .SYNOPSIS
        Runs Command over a copy of ProjectDir in a container.

        .OUTPUTS
        Status, ExitCode, Output, and Detail. Status is ok (the command ended by itself), timeout, overflow
        (it wrote too much), or error (the sandbox itself failed, so the result says nothing).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })]
        [string]$ProjectDir,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Command,

        # Passed to the command as separate words, never parsed by a shell.
        [AllowEmptyString()]
        [string[]]$ArgumentList = @(),

        # A folder copied over the project first, such as held-back tests.
        [string]$OverlayDir,

        [ValidateRange(1, 600)]
        [int]$TimeoutSeconds = 60
    )

    $Box = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('skill-eval-box-{0}' -f [guid]::NewGuid().ToString('N'))
    $HarnessDir = Join-Path -Path $Box -ChildPath 'harness'
    $StageDir = Join-Path -Path $Box -ChildPath 'project'
    $null = New-Item -ItemType Directory -Path $HarnessDir, $StageDir
    if ($ArgumentList) {
        # Arguments go to the last command. A trailing separator would turn them into a command of their own.
        $Command = '{0} "$@"' -f ($Command -replace '[\s;]+$', '')
    }
    try {
        # The overlay is merged here, so the tests see one project and cannot tell that it was applied.
        foreach ($Source in @($ProjectDir, $OverlayDir) | Where-Object { $_ }) {
            Get-ChildItem -LiteralPath $Source -Force | Where-Object { $_.Name -ne '.git' } | ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination $StageDir -Recurse -Force
            }
        }

        # Trusted code. The command and everything it starts are killed before the result is written.
        $Harness = @(
            'exec 2>&1'
            'set -u'
            'res=/tmp/res'
            'mkdir -p /work/project /work/home "$res"'
            'export HOME=/work/home'
            'status=ok'
            'code='
            'set -o pipefail'
            'if ! tar -C /in/project -cf - . | tar -C /work/project --no-same-owner -xf - >"$res/output"; then'
            '    status=copy-failed'
            'else'
            '    cd /work/project'
            '    command=$RUN_COMMAND'
            '    unset RUN_COMMAND'
            ('    timeout -k 5 {0} bash -c "$command" run-tests "$@" >"$res/output" 2>&1 </dev/null' -f $TimeoutSeconds)
            '    code=$?'
            'fi'
            'kill -9 -1 2>/dev/null'
            'size=$(stat -c %s "$res/output")'
            ('if [ "$size" -gt {0} ]; then' -f $MaxCaptureBytes)
            ('    text=$(head -c {0} "$res/output"; printf "\n[... output cut ...]\n"; tail -c {0} "$res/output")' -f ($MaxCaptureBytes / 2))
            'else'
            '    text=$(cat "$res/output")'
            'fi 2>/dev/null'
            'nonce=$(od -An -N16 -tx1 /dev/urandom | tr -d " \n")'
            'printf "\n@@result %s %s\n" "$nonce" "$status"'
            'printf "@@%s exit %s\n" "$nonce" "$(printf "%s" "$code" | base64 -w0)"'
            'printf "@@%s output %s\n" "$nonce" "$(printf "%s" "$text" | base64 -w0)"'
        ) -join "`n"
        [System.IO.File]::WriteAllText((Join-Path -Path $HarnessDir -ChildPath 'harness.sh'), $Harness + "`n")

        $ContainerName = 'skill-eval-{0}' -f [guid]::NewGuid().ToString('N')
        $DockerArgs = [System.Collections.Generic.List[string]]::new()
        $DockerArgs.AddRange([string[]]@(
                'run', '--rm', '--name', $ContainerName, '--network', 'none', '--read-only', '--cap-drop', 'ALL'
                '--security-opt', 'no-new-privileges', '--pids-limit', '256', '--memory', '512m', '--memory-swap', '512m'
                '--cpus', '1', '--tmpfs', '/work:rw,exec,size=64m', '--tmpfs', '/tmp:rw,size=16m'
                '--mount', ('type=bind,source={0},target=/in/harness,readonly' -f $HarnessDir)
                '--mount', ('type=bind,source={0},target=/in/project,readonly' -f $StageDir)
            ))
        $DockerArgs.AddRange([string[]]@('-e', ('RUN_COMMAND={0}' -f $Command), '--entrypoint', 'bash', (Get-ProjectImage), '/in/harness/harness.sh'))
        $DockerArgs.AddRange([string[]]@($ArgumentList))

        $Run = Invoke-Container -ArgumentList $DockerArgs -ContainerName $ContainerName -DeadlineSeconds ($TimeoutSeconds + 60)
    }
    finally {
        Remove-Item -LiteralPath $Box -Recurse -Force -ErrorAction SilentlyContinue
    }

    $Result = [pscustomobject]@{ Status = 'ok'; ExitCode = $null; Output = ''; Detail = '' }
    if ($Run.Overflow) {
        $Result.Status = 'overflow'
        $Result.Detail = 'the container wrote more than {0} bytes' -f $MaxStreamBytes
        return $Result
    }
    if ($Run.TimedOut) {
        # The command's own limit did not end it, so the container was killed from outside.
        $Result.Status = 'timeout'
        $Result.ExitCode = 124
        $Result.Detail = 'the container was killed at its deadline'
        return $Result
    }

    # Only the last result marker counts: anything the command printed came before it.
    $Markers = [regex]::Matches($Run.StdOut, '(?m)^@@result ([0-9a-f]{32}) (\S+)\r?$')
    if ($Markers.Count -eq 0) {
        $Result.Status = 'error'
        $Result.Detail = 'no result from the container (docker exit {0}): {1}' -f $Run.ExitCode, $Run.StdErr
        return $Result
    }
    $Marker = $Markers[$Markers.Count - 1]
    $Captured = @{}
    $Pattern = '(?m)^@@{0} (\S+) ([A-Za-z0-9+/=]*)\r?$' -f $Marker.Groups[1].Value
    foreach ($Match in [regex]::Matches($Run.StdOut.Substring($Marker.Index), $Pattern)) {
        $Captured[$Match.Groups[1].Value] = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Match.Groups[2].Value))
    }
    $Result.Output = [string]$Captured['output']
    if ($Marker.Groups[2].Value -ne 'ok' -or [string]$Captured['exit'] -notmatch '^\d+$') {
        $Result.Status = 'error'
        $Result.Detail = 'the sandbox harness failed ({0}): {1}' -f $Marker.Groups[2].Value, $Result.Output
        return $Result
    }
    $Result.ExitCode = [int]$Captured['exit']
    if ($Result.ExitCode -in 124, 137) {
        $Result.Status = 'timeout'
        $Result.Detail = 'no end within {0}s, or killed' -f $TimeoutSeconds
    }
    $Result
}

Export-ModuleMember -Function 'Get-ProjectImage', 'Test-SandboxReady', 'Invoke-ProjectSandbox'
