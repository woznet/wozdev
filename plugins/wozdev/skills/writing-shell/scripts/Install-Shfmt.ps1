<#
.SYNOPSIS
    Installs shfmt from its GitHub release binary on 64-bit Windows, without admin rights.

.DESCRIPTION
    Downloads the windows_amd64 (or windows_arm64, when published) release binary of shfmt,
    verifies it against the SHA-256 digest the GitHub release API lists for the asset, saves it
    as shfmt.exe in InstallDirectory, and adds that folder to the user PATH and the current
    session PATH. Does nothing when shfmt is already on PATH unless -Force is given.
    Runs on Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER Version
    Release tag to install, such as v3.15.0. Defaults to the latest release.

.PARAMETER InstallDirectory
    Folder that receives shfmt.exe. Defaults to %LOCALAPPDATA%\Programs\shfmt.

.PARAMETER Force
    Installs even when shfmt is already on PATH.

.PARAMETER SkipPathUpdate
    Leaves the user PATH unchanged; only the current session PATH is updated.

.EXAMPLE
    pwsh -NoProfile -File .\Install-Shfmt.ps1

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-Shfmt.ps1 -Version v3.15.0 -Force

.OUTPUTS
    System.Management.Automation.PSCustomObject
#>
[CmdletBinding(SupportsShouldProcess)]
[OutputType([pscustomobject])]
param(
    [ValidatePattern('^(latest|v?\d+\.\d+\.\d+)$')]
    [string]$Version = 'latest',

    [ValidateNotNullOrEmpty()]
    [string]$InstallDirectory = (Join-Path -Path $env:LOCALAPPDATA -ChildPath 'Programs\shfmt'),

    [switch]$Force,

    [switch]$SkipPathUpdate
)

$ApiRoot = 'https://api.github.com/repos/mvdan/sh'

$Existing = Get-Command -Name 'shfmt' -CommandType Application -ErrorAction SilentlyContinue |
    Select-Object -First 1
if ($Existing -and -not $Force) {
    Write-Verbose -Message ('shfmt is already installed at {0}' -f $Existing.Source)
    [pscustomobject]@{
        Version   = (& $Existing.Source --version)
        Path      = $Existing.Source
        Installed = $false
    }
    return
}

if (-not [Environment]::Is64BitOperatingSystem) {
    $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
            [System.PlatformNotSupportedException]::new('This installer supports 64-bit Windows only.'),
            'UnsupportedPlatform',
            [System.Management.Automation.ErrorCategory]::NotImplemented,
            $null
        ))
}

# Make a relative -InstallDirectory absolute so the PATH entry works from any directory.
$InstallDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($InstallDirectory)

# Older Windows PowerShell 5.1 hosts default to TLS 1.0/1.1, which GitHub refuses; add TLS 1.2
# to whatever is already allowed (SystemDefault, value 0, is left to the OS).
if ([System.Net.ServicePointManager]::SecurityProtocol -ne 0) {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
}

$WorkDirectory = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('shfmt-{0}' -f [guid]::NewGuid())
$PreviousProgress = $ProgressPreference
$ProgressPreference = 'SilentlyContinue'

try {
    if ($Version -eq 'latest') {
        $Release = Invoke-RestMethod -Uri ('{0}/releases/latest' -f $ApiRoot) -ErrorAction Stop
    }
    else {
        if (-not $Version.StartsWith('v')) {
            $Version = 'v{0}' -f $Version
        }
        $Release = Invoke-RestMethod -Uri ('{0}/releases/tags/{1}' -f $ApiRoot, $Version) -ErrorAction Stop
    }
    $Version = $Release.tag_name

    # Prefer a native arm64 build on ARM64 Windows. Windows 11 (build 22000+) on ARM64 emulates
    # amd64; Windows 10 on ARM64 emulates only x86, so fall back to the 386 build there.
    $Architectures = @('amd64')
    $NativeArchitecture = $env:PROCESSOR_ARCHITEW6432
    if (-not $NativeArchitecture) {
        $NativeArchitecture = $env:PROCESSOR_ARCHITECTURE
    }
    if ($NativeArchitecture -eq 'ARM64') {
        if ([Environment]::OSVersion.Version.Build -ge 22000) {
            $Architectures = @('arm64', 'amd64')
        }
        else {
            $Architectures = @('arm64', '386')
        }
    }
    $Asset = $null
    foreach ($Architecture in $Architectures) {
        $Name = 'shfmt_{0}_windows_{1}.exe' -f $Version, $Architecture
        $Asset = $Release.assets | Where-Object { $_.name -eq $Name } | Select-Object -First 1
        if ($Asset) {
            break
        }
    }
    if (-not $Asset) {
        throw ('Release {0} has no shfmt binary for this Windows architecture ({1}).' -f $Version, ($Architectures -join ' or '))
    }
    if ($Asset.digest -notmatch '^sha256:(?<Hash>[0-9a-fA-F]{64})$') {
        throw ('Release {0} lists no SHA-256 digest for {1}.' -f $Version, $Asset.name)
    }
    $ExpectedHash = $Matches.Hash

    # The download and checksum run under -WhatIf too; only the install steps are guarded.
    $null = New-Item -Path $WorkDirectory -ItemType Directory -Force -WhatIf:$false -Confirm:$false -ErrorAction Stop
    $DownloadPath = Join-Path -Path $WorkDirectory -ChildPath 'shfmt.exe'
    Write-Verbose -Message ('Downloading {0}' -f $Asset.browser_download_url)
    Invoke-WebRequest -Uri $Asset.browser_download_url -OutFile $DownloadPath -UseBasicParsing -ErrorAction Stop

    $ActualHash = (Get-FileHash -LiteralPath $DownloadPath -Algorithm SHA256 -ErrorAction Stop).Hash
    if ($ActualHash -ne $ExpectedHash) {
        throw ('SHA-256 mismatch for {0} (expected {1}, got {2})' -f $Asset.name, $ExpectedHash, $ActualHash)
    }

    $ExePath = Join-Path -Path $InstallDirectory -ChildPath 'shfmt.exe'
    if (-not $PSCmdlet.ShouldProcess(
            ('Install shfmt {0} to "{1}"' -f $Version, $ExePath),
            ('Install shfmt {0} to "{1}"?' -f $Version, $ExePath),
            'Install shfmt')) {
        # Skipped by -WhatIf or declined: change no PATH and report nothing; finally still cleans up.
        return
    }
    $null = New-Item -Path $InstallDirectory -ItemType Directory -Force -ErrorAction Stop
    Copy-Item -LiteralPath $DownloadPath -Destination $ExePath -Force -ErrorAction Stop

    $UserPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $UserPathEntries = @($UserPath -split ';' | Where-Object { $_ })
    if (-not $SkipPathUpdate -and $UserPathEntries -notcontains $InstallDirectory -and
        $PSCmdlet.ShouldProcess(
            ('Add "{0}" to the user PATH' -f $InstallDirectory),
            ('Add "{0}" to the user PATH?' -f $InstallDirectory),
            'Update user PATH')) {
        [Environment]::SetEnvironmentVariable('Path', (($UserPathEntries + $InstallDirectory) -join ';'), 'User')
    }

    if (($env:Path -split ';') -notcontains $InstallDirectory) {
        $env:Path = '{0};{1}' -f $env:Path.TrimEnd(';'), $InstallDirectory
    }

    if (Test-Path -LiteralPath $ExePath) {
        [pscustomobject]@{
            Version   = (& $ExePath --version)
            Path      = $ExePath
            Installed = $true
        }
    }
}
catch {
    $PSCmdlet.ThrowTerminatingError($_)
}
finally {
    $ProgressPreference = $PreviousProgress
    Remove-Item -LiteralPath $WorkDirectory -Recurse -Force -WhatIf:$false -Confirm:$false -ErrorAction SilentlyContinue
}
