# Installing PowerShell

Get a working `pwsh` when none is present, so `Invoke-ScriptAnalyzer` and Pester can actually run. Source is the official repo: <https://github.com/PowerShell/PowerShell>. Prefer the portable extract (no admin, no system change); fall back to a package only if a system-wide install is genuinely required.

## 1. Detect First

Never install blind — check, and skip everything below if this succeeds.

```bash
command -v pwsh && pwsh -NoLogo -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'
```

```powershell
Get-Command pwsh -ErrorAction SilentlyContinue
```

On Windows, `powershell` (5.1, Desktop edition) is **not** `pwsh` (7.x, Core). Finding `powershell` does not mean the bootstrap can be skipped.

## 2. Resolve the Latest Version

Read `StableReleaseTag` from the repo's `tools/metadata.json`. It is a small static file, so the lookup needs no API token, has no rate limit, and is faster than the GitHub releases API.

No `pwsh` yet (the usual Linux/macOS bootstrap case) - use `curl` and `sed`, which needs no `jq`:

```bash
VER=$(curl -sS --fail https://raw.githubusercontent.com/PowerShell/PowerShell/master/tools/metadata.json |
    sed -n 's/.*"StableReleaseTag": *"v\([^"]*\)".*/\1/p')
```

Windows always has `powershell` 5.1 even when `pwsh` is missing, so this works there and on any machine with either shell:

```powershell
$Metadata = Invoke-RestMethod 'https://raw.githubusercontent.com/PowerShell/PowerShell/master/tools/metadata.json'
$Ver = $Metadata.StableReleaseTag -replace '^v'
```

For the LTS build, read `LTSReleaseTag` instead (it is an array).

Assets live at `https://github.com/PowerShell/PowerShell/releases/download/v$VER/<asset>`.

## 3. Portable Extract (Preferred)

Linux/macOS — pick the asset by architecture, extract, then expose it on `PATH`:

```bash
case "$(uname -m)" in
    x86_64)  ASSET="powershell-$VER-linux-x64.tar.gz" ;;
    aarch64) ASSET="powershell-$VER-linux-arm64.tar.gz" ;;
esac
curl -L --fail -o /tmp/pwsh.tar.gz \
    "https://github.com/PowerShell/PowerShell/releases/download/v$VER/$ASSET"
mkdir -p "$HOME/.local/pwsh" "$HOME/.local/bin"
tar -xzf /tmp/pwsh.tar.gz -C "$HOME/.local/pwsh"
chmod +x "$HOME/.local/pwsh/pwsh"
ln -sf "$HOME/.local/pwsh/pwsh" "$HOME/.local/bin/pwsh"
export PATH="$HOME/.local/bin:$PATH"
```

Windows — extract the zip to a user-writable location:

```powershell
$Base = 'https://github.com/PowerShell/PowerShell/releases/download/v{0}' -f $Ver
$Dest = Join-Path $env:LOCALAPPDATA 'Microsoft\PowerShell\7'
$Zip = Join-Path $env:TEMP ('PowerShell-{0}-win-x64.zip' -f $Ver)
$Url = '{0}/PowerShell-{1}-win-x64.zip' -f $Base, $Ver
Invoke-WebRequest -Uri $Url -OutFile $Zip -ErrorAction Stop
Expand-Archive -Path $Zip -DestinationPath $Dest -Force
$env:PATH = ('{0};{1}' -f $Dest, $env:PATH)
```

Substitute `win-arm64` on ARM devices.

## 3b. When GitHub Is Blocked

Sandboxes and corporate proxies often block `github.com` and
`raw.githubusercontent.com` (the version lookup returns an empty `VER` or a 403). The same build is published on `packages.microsoft.com`,
and on Debian/Ubuntu `dpkg -x` unpacks it without root or a system install:

```bash
. /etc/os-release
BASE="https://packages.microsoft.com/$ID/$VERSION_ID/prod/pool/main/p/powershell/"
DEB=$(curl -sS --fail "$BASE" | grep -o 'powershell_[0-9.]*-1\.deb_amd64\.deb' | sort -uV | tail -1)
curl -L --fail -o /tmp/pwsh.deb "$BASE$DEB"
mkdir -p /tmp/pwsh-x "$HOME/.local/bin"
dpkg -x /tmp/pwsh.deb /tmp/pwsh-x
rm -rf "$HOME/.local/pwsh"
mv /tmp/pwsh-x/opt/microsoft/powershell/7 "$HOME/.local/pwsh"
ln -sf "$HOME/.local/pwsh/pwsh" "$HOME/.local/bin/pwsh"
```

If that host is blocked too, report it to the user rather than hunting for mirrors.
The modules in step 5 come from `www.powershellgallery.com`, which is usually
reachable even when GitHub is not.

## 4. Package Fallback (Needs Elevation)

Only when the portable extract will not do — a shared machine, a service account, or a PATH you cannot alter. Both require root/admin.

```bash
curl -L --fail -o /tmp/pwsh.deb \
    "https://github.com/PowerShell/PowerShell/releases/download/v$VER/powershell_$VER-1.deb_amd64.deb"
sudo dpkg -i /tmp/pwsh.deb || sudo apt-get install -f -y
```

```powershell
$Msi = Join-Path $env:TEMP ('PowerShell-{0}-win-x64.msi' -f $Ver)
Start-Process msiexec.exe -ArgumentList @('/i', $Msi, '/qn') -Wait -NoNewWindow
```

RPM distros use `powershell-$VER-1.rh.x86_64.rpm`.

## 5. Install the Analysis Modules

`pwsh` alone cannot validate anything — add the two modules the workflow depends on with the bundled installer:

```bash
pwsh -NoProfile -File <skill-dir>/scripts/Install-AnalysisModule.ps1
```

It downloads each `.nupkg` straight from `www.powershellgallery.com` and extracts it into the user module folder. That skips PowerShellGet, PSResourceGet, the NuGet provider, and the trusted-repository prompt, so it never stalls a non-interactive shell, and it is several seconds faster than `Install-PSResource`. It runs the same under Windows `powershell` 5.1, and it skips a module that is already available (Pester only from 5.0, so the in-box Pester 3.4 does not count). Add `-Force` to update to the latest version.

### When the Gallery Is Blocked

PSScriptAnalyzer is also published on its GitHub releases: <https://github.com/PowerShell/PSScriptAnalyzer/releases/download/1.25.0/PSScriptAnalyzer.1.25.0.nupkg>. The checker needs only this module. The link is pinned to 1.25.0; for another release, change `$Version`.

```powershell
$Version = '1.25.0'
$Url = 'https://github.com/PowerShell/PSScriptAnalyzer/releases/download/{0}/PSScriptAnalyzer.{0}.nupkg' -f $Version
# The first PSModulePath entry is normally the current user's module folder.
$ModuleRoot = ($env:PSModulePath -split [System.IO.Path]::PathSeparator)[0]
$Target = Join-Path -Path $ModuleRoot -ChildPath ('PSScriptAnalyzer/{0}' -f $Version)
# Expand-Archive in 5.1 accepts only a .zip extension.
$Package = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath 'PSScriptAnalyzer.zip'
# Older 5.1 hosts default to TLS 1.0, which these sites refuse.
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
Invoke-WebRequest -Uri $Url -OutFile $Package -UseBasicParsing -ErrorAction Stop
Expand-Archive -LiteralPath $Package -DestinationPath $Target -Force -ErrorAction Stop
Remove-Item -LiteralPath $Package
```

Pester has no module on its GitHub releases, but the Pester team also publishes it to nuget.org: <https://api.nuget.org/v3-flatcontainer/pester/6.2.0/pester.6.2.0.nupkg>. Install it only when you need to run tests. The link is pinned to 6.2.0; for another release, change `$Version` (5.9.1 stays on Pester 5).

```powershell
$Version = '6.2.0'
$Url = 'https://api.nuget.org/v3-flatcontainer/pester/{0}/pester.{0}.nupkg' -f $Version
$ModuleRoot = ($env:PSModulePath -split [System.IO.Path]::PathSeparator)[0]
$Target = Join-Path -Path $ModuleRoot -ChildPath ('Pester/{0}' -f $Version)
$Package = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath 'Pester.zip'
$Staging = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('Pester-{0}' -f [guid]::NewGuid())
# Older 5.1 hosts default to TLS 1.0, which these sites refuse.
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
Invoke-WebRequest -Uri $Url -OutFile $Package -UseBasicParsing -ErrorAction Stop
Expand-Archive -LiteralPath $Package -DestinationPath $Staging -ErrorAction Stop
# The nuget.org package keeps the module in its tools folder.
$null = New-Item -Path $Target -ItemType Directory -Force -ErrorAction Stop
Get-ChildItem -LiteralPath (Join-Path -Path $Staging -ChildPath 'tools') -Force -ErrorAction Stop |
    ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $Target -Recurse -Force -ErrorAction Stop
    }
Remove-Item -LiteralPath $Package, $Staging -Recurse -Force
```

Confirm the bootstrap worked by running the real thing: the bundled checker, `scripts/Test-PowerShellStyle.ps1`.

## Gotchas

- **Asset casing differs by platform.** Linux and macOS assets are lowercase (`powershell-7.6.4-linux-x64.tar.gz`); Windows assets are `PowerShell-` with both capitals (`PowerShell-7.6.4-win-x64.zip`). Copying one pattern to the other 404s.
- **Download in the foreground.** The tarball is ~75 MB. Backgrounding it with `&` loses the process wherever the shell tears down between calls, leaving no file and no error — the transfer itself takes only seconds.
- **`export PATH` dies with the shell.** In a non-interactive or per-call shell, re-export it or invoke the absolute path (`$HOME/.local/pwsh/pwsh`) each time.
- **Never pipe a remote script straight into a shell.** Download to a file, then run it.
- **`metadata.json` can run ahead of the release.** It is bumped on `master`, so for a short window `StableReleaseTag` can name a version whose assets are not published yet. If the asset download 404s, resolve the version from the `/releases/latest` redirect instead, which only points at published releases: `curl -sSI https://github.com/PowerShell/PowerShell/releases/latest | tr -d '\r' | sed -n 's#.*/releases/tag/v##p'`.
- **Check the Gallery package URL with a GET, not a HEAD.** `curl -I https://www.powershellgallery.com/api/v2/package/PSScriptAnalyzer` returns 404 even though the download itself works.
- **Pin the version when reproducibility matters.** `StableReleaseTag` is a moving target; hardcode `VER` in CI so a new release cannot change the build.
