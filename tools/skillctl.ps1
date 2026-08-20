[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Command,

    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$Arguments
)

$implementation = Join-Path $PSScriptRoot '..\skills\codex-skill-manager\scripts\skillctl.ps1'
& $implementation $Command @Arguments
exit $LASTEXITCODE
