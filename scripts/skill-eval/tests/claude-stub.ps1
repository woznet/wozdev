<#
    .SYNOPSIS
    Stands in for the claude CLI in the runner's tests. Makes no model calls.

    .DESCRIPTION
    Invoke-SkillEval.ps1 starts this script when -ClaudePath points at it. It prints a stream-json
    transcript and writes out.txt in the current directory, which the tests' grader reads as the score.

    The loaded skill decides the outcome, through a line in its SKILL.md:
        stub: score=0.9 cost=0.10
    Without a skill, the score is 0.5 and the cost 0.10.

    Like the real CLI, it names the skill by the frontmatter name in the Skill tool call.

    STUB_LOG: every run appends one line (the skill name, or none) to this file.
    STUB_ACTION: a script to run in the current directory, with claude's arguments. Its output goes into the
    transcript, so a test can look around the workspace and script tool calls.
    STUB_FAIL_ONCE: while this file exists, the next run deletes it and ends with an API error.

    It has no param block because it must accept claude's own arguments, such as -p and --verbose.
#>
$ErrorActionPreference = 'Stop'

$PluginDir = ''
for ($Index = 0; $Index -lt $args.Count - 1; $Index++) {
    if ($args[$Index] -eq '--plugin-dir') {
        $PluginDir = $args[$Index + 1]
    }
}

'{"type":"system","subtype":"init","model":"stub-model"}'
# The runner's model probe needs only the init record.
if ($args -contains 'Reply with OK.') {
    exit 0
}

$Score = '0.5'
$Cost = '0.10'
$SkillName = 'none'
if ($PluginDir) {
    $SkillFile = Get-ChildItem -LiteralPath (Join-Path -Path $PluginDir -ChildPath 'skills') -Filter 'SKILL.md' -Recurse | Select-Object -First 1
    $Text = [System.IO.File]::ReadAllText($SkillFile.FullName)
    if ($Text -match '(?m)^name:\s*(\S+)') {
        $SkillName = $Matches[1]
    }
    if ($Text -match 'stub: score=(\S+) cost=(\S+)') {
        $Score = $Matches[1]
        $Cost = $Matches[2]
    }
}

if ($env:STUB_LOG) {
    Add-Content -LiteralPath $env:STUB_LOG -Value $SkillName
}
if ($env:STUB_FAIL_ONCE -and (Test-Path -LiteralPath $env:STUB_FAIL_ONCE)) {
    Remove-Item -LiteralPath $env:STUB_FAIL_ONCE
    '{"type":"result","subtype":"error_during_execution","is_error":true,"result":"overloaded","total_cost_usd":0}'
    exit 1
}

[System.IO.File]::WriteAllText((Join-Path -Path (Get-Location).Path -ChildPath 'out.txt'), $Score)
if ($SkillName -ne 'none') {
    ('{{"type":"assistant","message":{{"content":[{{"type":"tool_use","id":"t1","name":"Skill","input":{{"skill":"skill-eval:{0}"}}}}]}}}}' -f $SkillName)
}
if ($env:STUB_ACTION) {
    & $env:STUB_ACTION @args
}
('{{"type":"result","subtype":"success","is_error":false,"result":"done","total_cost_usd":{0},"usage":{{"input_tokens":10,"output_tokens":5}}}}' -f $Cost)
