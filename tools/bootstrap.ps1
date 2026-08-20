[CmdletBinding()]
param(
    [string]$RepoRoot = 'D:\about-codex\skill-repo',
    [string]$SkillsHome = (Join-Path $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }) 'skills')
)

$ErrorActionPreference = 'Stop'
$env:CODEX_SKILL_REPO = [IO.Path]::GetFullPath($RepoRoot)
$env:CODEX_SKILLS_HOME = [IO.Path]::GetFullPath($SkillsHome)

$tool = Join-Path $env:CODEX_SKILL_REPO 'tools\skillctl.ps1'
if (-not (Test-Path -LiteralPath $tool -PathType Leaf)) {
    throw "skillctl not found: $tool"
}

& $tool mount-all
