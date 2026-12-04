<#
.SYNOPSIS
    Switches Claude Code toolsets (Home Assistant, TypeScript, Python, YAML) on or off for one project.

.DESCRIPTION
    Each toolset is one or more plugins from the woznet/wozdev marketplace. From the project folder the script
    declares the marketplace in the project's committed .claude/settings.json
    ('claude plugin marketplace add <source> --scope project'), so anyone who clones the project is offered it,
    then runs 'claude plugin install <name> --marketplace <source> --scope project' for each plugin.
    The wozdev plugin itself is not needed.

    It also checks that each toolset's language server is on PATH and installs it with npm when it is missing,
    and disables older plugins that would start a second server for the same language
    (typescript-lsp@claude-plugins-official, pyright-lsp@claude-plugins-official, yaml-lsp-local@local-ha-plugins).

    HomeAssistant includes Yaml.

.PARAMETER Toolset
    One or more of HomeAssistant, TypeScript, Python, Yaml.

.PARAMETER Path
    The project root. Defaults to the current directory.

.PARAMETER Disable
    Disable the toolsets' plugins in the project instead of enabling them. Language servers are left alone.

.PARAMETER SkipInstall
    Do not install missing language servers; report the install command instead.

.PARAMETER Marketplace
    The marketplace source. By default the script reuses the source this machine already has for the
    marketplace (from ~/.claude/plugins/known_marketplaces.json), because Claude Code refuses to declare a
    marketplace from a different source than the one your user settings list; with none known it uses
    woznet/wozdev. Pass it only for a fork or a local test copy.

.PARAMETER MarketplaceName
    The marketplace's name, as its marketplace.json declares it. Defaults to wozdev.

.EXAMPLE
    ./Enable-ClaudeToolset.ps1 -Toolset Python, Yaml

    Enables python-toolset and yaml-toolset in the current project and installs missing language servers.

.EXAMPLE
    ./Enable-ClaudeToolset.ps1 -Toolset HomeAssistant -Path D:\src\ha -WhatIf

    Shows what enabling home-assistant-skills and yaml-toolset in D:\src\ha would do.

.OUTPUTS
    System.Management.Automation.PSCustomObject, one per toolset.
#>
[CmdletBinding(SupportsShouldProcess)]
[OutputType([pscustomobject])]
param(
    [Parameter(Mandatory, Position = 0)]
    [ValidateSet('HomeAssistant', 'TypeScript', 'Python', 'Yaml')]
    [string[]]$Toolset,

    [Parameter()]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })]
    [string]$Path = (Get-Location).Path,

    [Parameter()]
    [switch]$Disable,

    [Parameter()]
    [switch]$SkipInstall,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$Marketplace,

    [Parameter()]
    [ValidatePattern('^[A-Za-z0-9._-]+$')]
    [string]$MarketplaceName = 'wozdev'
)

$ToolsetMap = @{
    HomeAssistant = @{
        Plugins  = @('home-assistant-skills')
        Includes = @('Yaml')
        Binary   = $null
        Install  = $null
        Legacy   = @('home-assistant-skills@home-assistant-skills')
    }
    TypeScript    = @{
        Plugins  = @('typescript-toolset')
        Includes = @()
        Binary   = 'tsc'
        Install  = @('install', '-g', 'typescript@latest')
        Legacy   = @('typescript-lsp@claude-plugins-official')
    }
    Python        = @{
        Plugins  = @('python-toolset')
        Includes = @()
        Binary   = 'pyright-langserver'
        Install  = @('install', '-g', 'pyright')
        Legacy   = @('pyright-lsp@claude-plugins-official')
    }
    Yaml          = @{
        Plugins  = @('yaml-toolset')
        Includes = @()
        Binary   = 'yaml-language-server'
        Install  = @('install', '-g', 'yaml-language-server')
        Legacy   = @('yaml-lsp-local@local-ha-plugins')
    }
}

function Invoke-Claude {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string[]]$ArgumentList
    )

    $Output = & claude @ArgumentList 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw ('claude {0} failed (exit {1}): {2}' -f ($ArgumentList -join ' '), $LASTEXITCODE, ($Output -join ' '))
    }
    Write-Verbose ($Output -join [Environment]::NewLine)
}

function Get-KnownMarketplaceSource {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    $KnownPath = Join-Path -Path $HOME -ChildPath '.claude\plugins\known_marketplaces.json'
    if (-not (Test-Path -LiteralPath $KnownPath)) {
        return
    }
    $Known = Get-Content -LiteralPath $KnownPath -Raw | ConvertFrom-Json
    $Entry = $Known.PSObject.Properties | Where-Object { $_.Name -eq $Name } | Select-Object -First 1
    if ($null -eq $Entry) {
        return
    }
    $Source = $Entry.Value.source
    switch ($Source.source) {
        'github' { $Source.repo }
        'git' { $Source.url }
        'url' { $Source.url }
        'directory' { $Source.path }
    }
}

function Get-EnabledPlugin {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$ProjectPath
    )

    $SettingsPath = Join-Path -Path $ProjectPath -ChildPath '.claude\settings.json'
    if (-not (Test-Path -LiteralPath $SettingsPath)) {
        return
    }
    $Settings = Get-Content -LiteralPath $SettingsPath -Raw | ConvertFrom-Json
    if ($null -eq $Settings.enabledPlugins) {
        return
    }
    foreach ($Property in $Settings.enabledPlugins.PSObject.Properties) {
        if ($Property.Value -eq $true) {
            $Property.Name
        }
    }
}

if (-not (Get-Command -Name 'claude' -ErrorAction SilentlyContinue)) {
    throw 'The claude CLI is not on PATH. Install Claude Code first: https://code.claude.com/docs'
}

if (-not $Marketplace) {
    $Marketplace = Get-KnownMarketplaceSource -Name $MarketplaceName
    if (-not $Marketplace) {
        $Marketplace = 'woznet/wozdev'
    }
    Write-Verbose ('Marketplace source: {0}' -f $Marketplace)
}

# Expand includes (HomeAssistant -> Yaml) and drop duplicates, keeping order.
$Selected = [System.Collections.Generic.List[string]]::new()
foreach ($Name in $Toolset) {
    foreach ($Item in @($Name) + $ToolsetMap[$Name].Includes) {
        if (-not $Selected.Contains($Item)) {
            $Selected.Add($Item)
        }
    }
}

$ProjectPath = (Resolve-Path -LiteralPath $Path).Path
$Enabled = @(Get-EnabledPlugin -ProjectPath $ProjectPath)
$Verb = if ($Disable) { 'disable' } else { 'enable' }

Push-Location -LiteralPath $ProjectPath
try {
    # Declare the marketplace in project settings so a fresh clone is offered it. A failure here is not fatal:
    # the plugins below still install, the project just does not carry the declaration.
    if (-not $Disable) {
        $Description = ('declare marketplace {0} in {1}' -f $Marketplace, $ProjectPath)
        if ($PSCmdlet.ShouldProcess($Description, ('Are you sure you want to {0}?' -f $Description), 'Toolset')) {
            try {
                Invoke-Claude -ArgumentList @('plugin', 'marketplace', 'add', $Marketplace, '--scope', 'project')
            }
            catch {
                Write-Warning ('Could not declare the marketplace in project settings: {0}' -f $_.Exception.Message)
            }
        }
    }

    foreach ($Name in $Selected) {
        $Entry = $ToolsetMap[$Name]
        $Actions = [System.Collections.Generic.List[string]]::new()

        foreach ($Plugin in $Entry.Plugins) {
            $PluginId = '{0}@{1}' -f $Plugin, $MarketplaceName
            if ($Disable) {
                if ($Enabled -notcontains $PluginId) {
                    $Actions.Add(('{0} not enabled' -f $PluginId))
                    continue
                }
                $ClaudeArgs = @('plugin', 'disable', $PluginId, '--scope', 'project')
            }
            else {
                $ClaudeArgs = @('plugin', 'install', $Plugin, '--marketplace', $Marketplace, '--scope', 'project')
            }

            $Description = ('{0} {1} in {2}' -f $Verb, $PluginId, $ProjectPath)
            if ($PSCmdlet.ShouldProcess($Description, ('Are you sure you want to {0}?' -f $Description), 'Toolset')) {
                Invoke-Claude -ArgumentList $ClaudeArgs
                $Actions.Add(('{0}d {1}' -f $Verb, $PluginId))
            }
        }

        # Turn off older plugins that would run a second server for the same language.
        if (-not $Disable) {
            foreach ($LegacyId in $Entry.Legacy) {
                if ($Enabled -notcontains $LegacyId) {
                    continue
                }
                $Description = ('disable {0} in {1} (replaced by {2})' -f $LegacyId, $ProjectPath, ($Entry.Plugins -join ', '))
                if ($PSCmdlet.ShouldProcess($Description, ('Are you sure you want to {0}?' -f $Description), 'Toolset')) {
                    Invoke-Claude -ArgumentList @('plugin', 'disable', $LegacyId, '--scope', 'project')
                    $Actions.Add(('disabled {0}' -f $LegacyId))
                }
            }
        }

        $BinaryStatus = 'n/a'
        if ($Entry.Binary) {
            if (Get-Command -Name $Entry.Binary -CommandType Application -ErrorAction SilentlyContinue) {
                $BinaryStatus = 'installed'
            }
            elseif ($Disable) {
                $BinaryStatus = 'missing'
            }
            elseif ($SkipInstall) {
                $BinaryStatus = 'missing'
                Write-Warning ('{0} is not on PATH. Install it with: npm {1}' -f $Entry.Binary, ($Entry.Install -join ' '))
            }
            elseif (-not (Get-Command -Name 'npm' -ErrorAction SilentlyContinue)) {
                $BinaryStatus = 'missing'
                Write-Warning ('{0} is not on PATH and npm is not available. Install Node.js, then run: npm {1}' -f $Entry.Binary, ($Entry.Install -join ' '))
            }
            else {
                $Description = ('npm {0}' -f ($Entry.Install -join ' '))
                if ($PSCmdlet.ShouldProcess($Description, ('Are you sure you want to run {0}?' -f $Description), 'Language server')) {
                    $NpmArgs = $Entry.Install
                    $NpmOutput = & npm @NpmArgs 2>&1
                    if ($LASTEXITCODE -ne 0) {
                        Write-Warning ('npm failed (exit {0}): {1}' -f $LASTEXITCODE, ($NpmOutput -join ' '))
                        $BinaryStatus = 'install failed'
                    }
                    else {
                        $BinaryStatus = 'installed now'
                        $Actions.Add(('installed {0}' -f $Entry.Binary))
                    }
                }
                else {
                    $BinaryStatus = 'missing'
                }
            }
        }

        [pscustomobject]@{
            Toolset      = $Name
            Plugins      = ($Entry.Plugins | ForEach-Object { '{0}@{1}' -f $_, $MarketplaceName }) -join ', '
            Binary       = $Entry.Binary
            BinaryStatus = $BinaryStatus
            Action       = $Actions -join '; '
        }
    }
}
catch {
    $PSCmdlet.ThrowTerminatingError($_)
}
finally {
    Pop-Location
}
