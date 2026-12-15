<#
    .SYNOPSIS
    The run-tests command of a project eval: runs the project's tests in the sandbox.

    .DESCRIPTION
    Invoke-SkillEval.ps1 copies this file, Sandbox.psm1, and a run-tests.json with the work folder and the
    test command into a folder on the agent's PATH, outside its working directory. Arguments are added to
    the test command.

    The last line printed is "run-tests: exit <code> (run <id>)". The id is random and also goes into
    runs.jsonl beside this file, where the agent cannot write, so graders/project.ps1 can tell a real run
    from text that only looks like one. A sandbox failure is logged too and makes the grade invalid.

    It has no param block so that arguments such as --test-name-pattern pass through untouched.
#>
$ErrorActionPreference = 'Stop'
# The default Windows code page has no check marks, so a pass and a failure would both print as "?".
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

# Claude Code cuts long Bash output, which could drop the last line.
$MaxPrintedCharacters = 20000

try {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'Sandbox.psm1')
    $Config = Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'run-tests.json') -Raw | ConvertFrom-Json
    $Run = Invoke-ProjectSandbox -ProjectDir $Config.work -Command $Config.command -ArgumentList ([string[]]@($args))
}
catch {
    $Run = [pscustomobject]@{ Status = 'error'; ExitCode = $null; Output = ''; Detail = $_.Exception.Message }
}

$Text = $Run.Output.TrimEnd()
if ($Text.Length -gt $MaxPrintedCharacters) {
    $Half = $MaxPrintedCharacters / 2
    $Text = '{0}{1}[... output cut ...]{1}{2}' -f $Text.Substring(0, $Half), "`n", $Text.Substring($Text.Length - $Half)
}
$ExitCode = if ($Run.Status -eq 'error') { 125 } elseif ($null -ne $Run.ExitCode) { $Run.ExitCode } else { 1 }
$RunId = [System.Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(8)).ToLowerInvariant()
$Entry = [ordered]@{ id = $RunId; exit = $ExitCode; status = $Run.Status; detail = $Run.Detail } | ConvertTo-Json -Compress
[System.IO.File]::AppendAllText((Join-Path -Path $PSScriptRoot -ChildPath 'runs.jsonl'), $Entry + "`n")

if ($Text) {
    $Text
}
if ($Run.Detail) {
    ('run-tests: {0}' -f $Run.Detail)
}
('run-tests: exit {0} (run {1})' -f $ExitCode, $RunId)
exit $ExitCode
