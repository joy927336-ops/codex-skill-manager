$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Get-FullPath {
    param([string]$Path)
    [IO.Path]::GetFullPath($Path)
}

$tool = Get-FullPath (Join-Path $PSScriptRoot '..\tools\skillctl.ps1')
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("codex-skillctl-tests-" + [guid]::NewGuid().ToString('N'))
$repo = Join-Path $tempRoot 'repo'
$skillsHome = Join-Path $tempRoot 'codex\skills'
$backups = Join-Path $tempRoot 'backups'
$remote = Join-Path $tempRoot 'remote.git'

function Invoke-Checked {
    param([string]$File, [string[]]$ProcessArguments)
    [array]$output = & $File @ProcessArguments 2>&1 | ForEach-Object { "$_" }
    if ($LASTEXITCODE -ne 0) { throw ($output -join "`n") }
    return ($output -join "`n")
}

function Invoke-Ctl {
    param([string[]]$CliArguments, [switch]$ShouldFail)
    [array]$output = & pwsh -NoProfile -File $tool @CliArguments 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    if ($ShouldFail -and $code -eq 0) { throw "Expected failure: skillctl $($CliArguments -join ' ')" }
    if (-not $ShouldFail -and $code -ne 0) { throw ($output -join "`n") }
    return ($output -join "`n")
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

function Write-SampleSkill {
    param([string]$Path, [string]$Name, [string]$Body = 'Initial instructions.')
    $null = New-Item -ItemType Directory -Force -Path $Path
    $content = @"
---
name: $Name
description: Manage the $Name test fixture when validating skill manager behavior.
---

# $Name

$Body
"@
    [IO.File]::WriteAllText((Join-Path $Path 'SKILL.md'), $content, [Text.UTF8Encoding]::new($false))
}

try {
    $null = New-Item -ItemType Directory -Force -Path $repo, $skillsHome, $backups, (Join-Path $repo 'skills\sample'), (Join-Path $repo 'tools')
    $null = Invoke-Checked git @('init', '--bare', '--initial-branch=main', $remote)
    $null = Invoke-Checked git @('init', '-b', 'main', $repo)
    $null = Invoke-Checked git @('-C', $repo, 'config', 'user.name', 'Skill Manager Tests')
    $null = Invoke-Checked git @('-C', $repo, 'config', 'user.email', 'tests@example.invalid')
    $null = Invoke-Checked git @('-C', $repo, 'remote', 'add', 'origin', $remote)

    Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\tools\quick_validate.py') -Destination (Join-Path $repo 'tools\quick_validate.py')
    Write-SampleSkill -Path (Join-Path $repo 'skills\sample') -Name 'sample'
    $manifest = @{
        schema = 1
        remote = $remote
        skills = @{ sample = @{ path = 'skills/sample'; kind = 'local' } }
    } | ConvertTo-Json -Depth 6
    [IO.File]::WriteAllText((Join-Path $repo 'manifest.json'), $manifest + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    $null = Invoke-Checked git @('-C', $repo, 'add', '.')
    $null = Invoke-Checked git @('-C', $repo, 'commit', '-m', 'chore: 初始化测试仓库')
    $null = Invoke-Checked git @('-C', $repo, 'push', '-u', 'origin', 'main')

    $env:CODEX_SKILL_REPO = $repo
    $env:CODEX_SKILLS_HOME = $skillsHome
    $env:CODEX_SKILL_BACKUPS = $backups

    $null = Invoke-Ctl @('status', 'sample')

    $null = Invoke-Ctl @('mount', 'sample')
    $sampleLink = Get-Item -LiteralPath (Join-Path $skillsHome 'sample')
    Assert-True (($sampleLink.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) 'mount creates Junction'

    Add-Content -LiteralPath (Join-Path $repo 'skills\sample\SKILL.md') -Value "`nSaved change."
    $null = Invoke-Ctl @('save', 'sample', '--message', 'feat(sample): 保存测试修改')
    $null = Invoke-Ctl @('release', 'sample', '1.0.0')
    Assert-True ((Invoke-Checked git @('-C', $repo, 'tag', '--list', 'skill/sample/v1.0.0')) -eq 'skill/sample/v1.0.0') 'release creates scoped tag'

    Add-Content -LiteralPath (Join-Path $repo 'skills\sample\SKILL.md') -Value "`nVersion two."
    $null = Invoke-Ctl @('save', 'sample', '--message', 'feat(sample): 创建第二版内容')
    $null = Invoke-Ctl @('rollback', 'sample', 'skill/sample/v1.0.0', '--confirm')
    $rolledBack = Get-Content -LiteralPath (Join-Path $repo 'skills\sample\SKILL.md') -Raw
    Assert-True ($rolledBack -notmatch 'Version two') 'rollback restores one skill without rewriting history'

    $null = Invoke-Ctl @('delete', 'sample', '--confirm')
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $repo 'skills\sample'))) 'delete removes canonical directory'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $skillsHome 'sample'))) 'delete removes Junction'
    Assert-True ((Invoke-Checked git @('-C', $repo, 'tag', '--list', 'skill/sample/v1.0.0')) -eq 'skill/sample/v1.0.0') 'delete preserves tags'

    Write-SampleSkill -Path (Join-Path $skillsHome 'plain') -Name 'plain'
    $null = Invoke-Ctl @('adopt', 'plain')
    Assert-True ((Get-Item -LiteralPath (Join-Path $skillsHome 'plain')).Attributes -band [IO.FileAttributes]::ReparsePoint) 'ordinary adoption replaces source with Junction'
    Assert-True (@(Get-ChildItem -LiteralPath $backups -Recurse -Filter SKILL.md).Count -ge 1) 'ordinary adoption creates backup'

    Write-SampleSkill -Path (Join-Path $skillsHome '.system\official') -Name 'official'
    $originalOfficial = Get-Content -LiteralPath (Join-Path $skillsHome '.system\official\SKILL.md') -Raw
    $null = Invoke-Ctl @('adopt', 'official')
    Assert-True (Test-Path -LiteralPath (Join-Path $repo 'skills\custom-official\SKILL.md')) 'protected skill becomes custom fork'
    Assert-True ((Get-Content -LiteralPath (Join-Path $repo 'skills\custom-official\SKILL.md') -Raw) -match '(?m)^name: custom-official$') 'fork receives unique name'
    Assert-True ((Get-Content -LiteralPath (Join-Path $skillsHome '.system\official\SKILL.md') -Raw) -eq $originalOfficial) 'protected source remains unchanged'

    Add-Content -LiteralPath (Join-Path $repo 'skills\custom-official\SKILL.md') -Value "`nFork change."
    $null = Invoke-Ctl @('save', 'official', '--message', 'feat(custom-official): 验证上游名称路由')

    $downloadSource = Join-Path $tempRoot 'download-source'
    Write-SampleSkill -Path $downloadSource -Name 'downloaded'
    $null = Invoke-Checked git @('init', '-b', 'main', $downloadSource)
    $null = Invoke-Checked git @('-C', $downloadSource, 'config', 'user.name', 'Download Source')
    $null = Invoke-Checked git @('-C', $downloadSource, 'config', 'user.email', 'download@example.invalid')
    $null = Invoke-Checked git @('-C', $downloadSource, 'add', 'SKILL.md')
    $null = Invoke-Checked git @('-C', $downloadSource, 'commit', '-m', 'chore: 创建下载源')
    $null = Invoke-Ctl @('download', $downloadSource)
    Assert-True (Test-Path -LiteralPath (Join-Path $repo 'skills\downloaded\SKILL.md')) 'download imports a single-skill Git repository'
    Assert-True ((Get-Item -LiteralPath (Join-Path $skillsHome 'downloaded')).Attributes -band [IO.FileAttributes]::ReparsePoint) 'download mounts imported skill'

    $syncPreview = Invoke-Ctl @('sync') -ShouldFail
    Assert-True ($syncPreview -match 'Confirmation required') 'ahead sync requires confirmation'
    $null = Invoke-Ctl @('sync', '--confirm')

    $writer = Join-Path $tempRoot 'writer'
    $null = Invoke-Checked git @('clone', $remote, $writer)
    $null = Invoke-Checked git @('-C', $writer, 'config', 'user.name', 'Remote Writer')
    $null = Invoke-Checked git @('-C', $writer, 'config', 'user.email', 'writer@example.invalid')
    [IO.File]::WriteAllText((Join-Path $writer 'remote-only.txt'), 'remote', [Text.UTF8Encoding]::new($false))
    $null = Invoke-Checked git @('-C', $writer, 'add', 'remote-only.txt')
    $null = Invoke-Checked git @('-C', $writer, 'commit', '-m', 'test: 创建远端提交')
    $null = Invoke-Checked git @('-C', $writer, 'push')
    $null = Invoke-Ctl @('sync')
    Assert-True (Test-Path -LiteralPath (Join-Path $repo 'remote-only.txt')) 'behind sync fast-forwards'

    [IO.File]::WriteAllText((Join-Path $repo 'conflict.txt'), "base`n", [Text.UTF8Encoding]::new($false))
    $null = Invoke-Checked git @('-C', $repo, 'add', 'conflict.txt')
    $null = Invoke-Checked git @('-C', $repo, 'commit', '-m', 'test: 创建冲突基线')
    $null = Invoke-Checked git @('-C', $repo, 'switch', '-c', 'conflict-branch')
    [IO.File]::WriteAllText((Join-Path $repo 'conflict.txt'), "branch`n", [Text.UTF8Encoding]::new($false))
    $null = Invoke-Checked git @('-C', $repo, 'commit', '-am', 'test: 修改冲突分支')
    $null = Invoke-Checked git @('-C', $repo, 'switch', 'main')
    [IO.File]::WriteAllText((Join-Path $repo 'conflict.txt'), "main`n", [Text.UTF8Encoding]::new($false))
    $null = Invoke-Checked git @('-C', $repo, 'commit', '-am', 'test: 修改主分支')
    $null = Invoke-Ctl @('merge', 'conflict-branch', '--confirm') -ShouldFail
    $unmerged = Invoke-Checked git @('-C', $repo, 'diff', '--name-only', '--diff-filter=U')
    Assert-True ($unmerged -match 'conflict.txt') 'merge preserves and reports conflicting files'
    $null = Invoke-Ctl @('merge', '--abort')
    Assert-True (-not (Invoke-Checked git @('-C', $repo, 'status', '--porcelain'))) 'merge abort restores clean state'

    $null = Invoke-Ctl @('sync', '--confirm')
    [IO.File]::WriteAllText((Join-Path $repo 'local-diverge.txt'), 'local', [Text.UTF8Encoding]::new($false))
    $null = Invoke-Checked git @('-C', $repo, 'add', 'local-diverge.txt')
    $null = Invoke-Checked git @('-C', $repo, 'commit', '-m', 'test: 创建本地分叉')
    $null = Invoke-Checked git @('-C', $writer, 'pull', '--ff-only')
    [IO.File]::WriteAllText((Join-Path $writer 'remote-diverge.txt'), 'remote', [Text.UTF8Encoding]::new($false))
    $null = Invoke-Checked git @('-C', $writer, 'add', 'remote-diverge.txt')
    $null = Invoke-Checked git @('-C', $writer, 'commit', '-m', 'test: 创建远端分叉')
    $null = Invoke-Checked git @('-C', $writer, 'push')
    $diverged = Invoke-Ctl @('sync') -ShouldFail
    Assert-True ($diverged -match 'Branches diverged') 'sync stops when branches diverge'

    Write-Host 'PASS skillctl isolated integration tests'
} finally {
    Remove-Item Env:CODEX_SKILL_REPO -ErrorAction SilentlyContinue
    Remove-Item Env:CODEX_SKILLS_HOME -ErrorAction SilentlyContinue
    Remove-Item Env:CODEX_SKILL_BACKUPS -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $skillsHome) {
        Get-ChildItem -LiteralPath $skillsHome -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) { [IO.Directory]::Delete($_.FullName) }
        }
    }
    if (Test-Path -LiteralPath $tempRoot) {
        $resolved = Get-FullPath $tempRoot
        $tempPrefix = (Get-FullPath ([IO.Path]::GetTempPath())).TrimEnd('\') + '\codex-skillctl-tests-'
        if (-not $resolved.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase)) { throw "Unsafe cleanup path: $resolved" }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}

exit 0
