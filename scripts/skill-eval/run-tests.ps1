<#
    .SYNOPSIS
    The run-tests command of a project eval: runs the project's tests in the sandbox.

    .DESCRIPTION
    Invoke-SkillEval.ps1 copies this file, Sandbox.psm1, and a run-tests.json with the work folder and the
    test command into a folder on the agent's PATH, outside its working directory. Arguments are added to
    the test command.

    The last line printed is "run-tests: exit <code>", which graders/project.ps1 reads from the transcript.
    It is "run-tests: sandbox error: <reason>" when the sandbox failed, which makes the grade invalid.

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
if ($Run.Status -eq 'error') {
    ('run-tests: sandbox error: {0}' -f ($Run.Detail -replace '\s+', ' '))
    exit 125
}
if ($Text) {
    $Text
}
if ($Run.Detail) {
    ('run-tests: {0}' -f $Run.Detail)
}
$ExitCode = if ($null -ne $Run.ExitCode) { $Run.ExitCode } else { 1 }
('run-tests: exit {0}' -f $ExitCode)
exit $ExitCode
