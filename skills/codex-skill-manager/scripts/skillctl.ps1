[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Command,

    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$Arguments
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Parse-CliArguments {
    param([string[]]$Tokens)

    $switches = @('diff', 'confirm', 'continue', 'abort', 'json')
    $values = @('ref', 'name', 'message')
    $positionals = [Collections.Generic.List[string]]::new()
    $options = @{}

    for ($index = 0; $index -lt $Tokens.Count; $index++) {
        $token = $Tokens[$index]
        if ($token -match '^--?(.+)$') {
            $key = $Matches[1].ToLowerInvariant()
            if ($switches -contains $key) {
                $options[$key] = $true
                continue
            }
            if ($values -notcontains $key) {
                throw "Unknown option: $token"
            }
            $index++
            if ($index -ge $Tokens.Count) {
                throw "Option requires a value: $token"
            }
            $options[$key] = $Tokens[$index]
            continue
        }
        $positionals.Add($token)
    }

    [pscustomobject]@{
        Positionals = $positionals
        Options = $options
    }
}

function Get-Option {
    param([hashtable]$Options, [string]$Name, $Default = $null)
    if ($Options.ContainsKey($Name)) { return $Options[$Name] }
    return $Default
}

function Get-FullPath {
    param([string]$Path)
    return [IO.Path]::GetFullPath($Path)
}

$parsed = Parse-CliArguments -Tokens @($Arguments)
$defaultRepoRoot = Get-FullPath (Join-Path $PSScriptRoot '..\..\..')
$script:RepoRoot = Get-FullPath $(if ($env:CODEX_SKILL_REPO) { $env:CODEX_SKILL_REPO } else { $defaultRepoRoot })
$codexRoot = Get-FullPath $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' })
$script:SkillsHome = Get-FullPath $(if ($env:CODEX_SKILLS_HOME) { $env:CODEX_SKILLS_HOME } else { Join-Path $codexRoot 'skills' })
$script:BackupRoot = Get-FullPath $(if ($env:CODEX_SKILL_BACKUPS) { $env:CODEX_SKILL_BACKUPS } else { Join-Path (Split-Path $script:RepoRoot -Parent) 'skill-backups' })
$script:ManifestPath = Join-Path $script:RepoRoot 'manifest.json'
$script:ValidatorPath = Join-Path $script:RepoRoot 'tools\quick_validate.py'

function Assert-Repository {
    if (-not (Test-Path -LiteralPath (Join-Path $script:RepoRoot '.git') -PathType Container)) {
        throw "Not a Git repository: $script:RepoRoot"
    }
    if (-not (Test-Path -LiteralPath $script:ManifestPath -PathType Leaf)) {
        throw "Manifest not found: $script:ManifestPath"
    }
}

function Invoke-Git {
    param([string[]]$GitArguments, [switch]$AllowFailure)

    [array]$lines = & git -C $script:RepoRoot @GitArguments 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $text = ($lines -join "`n").Trim()
    if ($code -ne 0 -and -not $AllowFailure) {
        if (-not $text) { $text = "git exited with code $code" }
        throw $text
    }
    $script:LastGitExitCode = $code
    return $text
}

function Test-Git {
    param([string[]]$GitArguments)
    & git -C $script:RepoRoot @GitArguments *> $null
    return $LASTEXITCODE -eq 0
}

function Invoke-External {
    param([string]$FilePath, [string[]]$ProcessArguments)
    [array]$lines = & $FilePath @ProcessArguments 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $text = ($lines -join "`n").Trim()
    if ($code -ne 0) {
        if (-not $text) { $text = "$FilePath exited with code $code" }
        throw $text
    }
    return $text
}

function Get-Manifest {
    return Get-Content -LiteralPath $script:ManifestPath -Raw | ConvertFrom-Json
}

function Test-ObjectProperty {
    param($Object, [string]$Name)
    return $null -ne $Object.PSObject.Properties[$Name]
}

function Save-Manifest {
    param($Manifest)
    $json = $Manifest | ConvertTo-Json -Depth 8
    [IO.File]::WriteAllText($script:ManifestPath, $json + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
}

function Assert-SafeName {
    param([string]$Name)
    if ($Name -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$' -or $Name.Length -gt 64) {
        throw "Invalid skill name: $Name"
    }
}

function Get-SafeChildPath {
    param([string]$Root, [string]$RelativePath)
    $rootFull = Get-FullPath $Root
    $candidate = Get-FullPath (Join-Path $rootFull $RelativePath)
    $prefix = $rootFull.TrimEnd('\') + '\'
    if (-not $candidate.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Path escapes managed root: $RelativePath"
    }
    return $candidate
}

function Get-SkillName {
    param([string]$SkillPath)
    $skillFile = Join-Path $SkillPath 'SKILL.md'
    if (-not (Test-Path -LiteralPath $skillFile -PathType Leaf)) {
        throw "SKILL.md not found: $SkillPath"
    }
    $content = Get-Content -LiteralPath $skillFile -Raw
    $frontmatter = [regex]::Match($content, '\A---\s*\r?\n(?<body>.*?)\r?\n---', [Text.RegularExpressions.RegexOptions]::Singleline)
    if (-not $frontmatter.Success) { throw "Invalid SKILL.md frontmatter: $skillFile" }
    $nameMatch = [regex]::Match($frontmatter.Groups['body'].Value, '(?m)^\s*name:\s*["'']?(?<name>[a-z0-9-]+)["'']?\s*$')
    if (-not $nameMatch.Success) { throw "Cannot determine skill name: $skillFile" }
    $name = $nameMatch.Groups['name'].Value
    Assert-SafeName $name
    return $name
}

function Set-SkillName {
    param([string]$SkillPath, [string]$OldName, [string]$NewName)
    Assert-SafeName $NewName
    $skillFile = Join-Path $SkillPath 'SKILL.md'
    $content = Get-Content -LiteralPath $skillFile -Raw
    $regex = [regex]::new('(?m)^(\s*name:\s*)["'']?[a-z0-9-]+["'']?\s*$')
    if (-not $regex.IsMatch($content)) { throw "Cannot update skill name: $skillFile" }
    $content = $regex.Replace($content, ('$1' + $NewName), 1)
    [IO.File]::WriteAllText($skillFile, $content, [Text.UTF8Encoding]::new($false))

    $openAiYaml = Join-Path $SkillPath 'agents\openai.yaml'
    if (Test-Path -LiteralPath $openAiYaml -PathType Leaf) {
        $yaml = Get-Content -LiteralPath $openAiYaml -Raw
        $yaml = $yaml.Replace('$' + $OldName, '$' + $NewName)
        [IO.File]::WriteAllText($openAiYaml, $yaml, [Text.UTF8Encoding]::new($false))
    }
}

function Assert-ValidSkill {
    param([string]$SkillPath)
    if (-not (Test-Path -LiteralPath $script:ValidatorPath -PathType Leaf)) {
        throw "Validator not found: $script:ValidatorPath"
    }
    $result = Invoke-External -FilePath 'python' -ProcessArguments @($script:ValidatorPath, $SkillPath)
    if ($result) { Write-Host $result }
}

function Copy-SkillDirectory {
    param([string]$Source, [string]$Destination)
    if (Test-Path -LiteralPath $Destination) { throw "Destination already exists: $Destination" }
    $null = New-Item -ItemType Directory -Path $Destination
    Get-ChildItem -Force -LiteralPath $Source | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $Destination -Recurse -Force
    }
}

function Backup-SkillDirectory {
    param([string]$Source, [string]$Name)
    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmssfff'
    $backupParent = Join-Path $script:BackupRoot $timestamp
    $backup = Join-Path $backupParent $Name
    $null = New-Item -ItemType Directory -Force -Path $backupParent
    Copy-SkillDirectory -Source $Source -Destination $backup
    Write-Host "BACKUP $backup"
    return $backup
}

function Get-PortableSource {
    param([string]$Path)
    $full = Get-FullPath $Path
    $codexPrefix = $codexRoot.TrimEnd('\') + '\'
    if ($full.StartsWith($codexPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        return '$CODEX_HOME/' + ([IO.Path]::GetRelativePath($codexRoot, $full) -replace '\\', '/')
    }
    $agentsRoot = Get-FullPath (Join-Path $HOME '.agents')
    $agentsPrefix = $agentsRoot.TrimEnd('\') + '\'
    if ($full.StartsWith($agentsPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        return '$HOME/.agents/' + ([IO.Path]::GetRelativePath($agentsRoot, $full) -replace '\\', '/')
    }
    return 'local:' + (Split-Path $full -Leaf)
}

function Test-ProtectedSkill {
    param([string]$Source, [string]$Name)
    $full = Get-FullPath $Source
    if ($full -match '(?i)[\\/](\.system|plugins)[\\/]' -or $full -match '(?i)[\\/]\.agents[\\/]skills[\\/]') {
        return $true
    }
    $agentsSkill = Join-Path (Join-Path $HOME '.agents\skills') $Name
    if (Test-Path -LiteralPath (Join-Path $agentsSkill 'SKILL.md') -PathType Leaf) { return $true }

    $pluginRoot = Join-Path $codexRoot 'plugins\cache'
    if (Test-Path -LiteralPath $pluginRoot -PathType Container) {
        $match = Get-ChildItem -LiteralPath $pluginRoot -Filter SKILL.md -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Directory.Name -eq $Name } |
            Select-Object -First 1
        if ($match) { return $true }
    }
    return $false
}

function Find-SkillSource {
    param([string]$Target)
    if (Test-Path -LiteralPath $Target) {
        $item = Get-Item -LiteralPath $Target
        if (-not $item.PSIsContainer) { $item = $item.Directory }
        return Get-FullPath $item.FullName
    }

    $candidates = [Collections.Generic.List[string]]::new()
    foreach ($candidate in @(
        (Join-Path $script:SkillsHome $Target),
        (Join-Path $script:SkillsHome ".system\$Target"),
        (Join-Path (Join-Path $HOME '.agents\skills') $Target)
    )) {
        if (Test-Path -LiteralPath (Join-Path $candidate 'SKILL.md') -PathType Leaf) {
            $candidates.Add((Get-FullPath $candidate))
        }
    }

    if ($candidates.Count -eq 0) { throw "Skill not found: $Target" }
    $direct = Get-FullPath (Join-Path $script:SkillsHome $Target)
    $preferred = @($candidates | Where-Object { $_ -eq $direct })
    if ($preferred.Count -eq 1) { return $preferred[0] }
    $unique = @($candidates | Sort-Object -Unique)
    if ($unique.Count -ne 1) { throw "Ambiguous skill source: $($unique -join ', ')" }
    return $unique[0]
}

function Get-ManagedName {
    param($Manifest, [string]$RequestedName)
    if (Test-ObjectProperty -Object $Manifest.skills -Name $RequestedName) { return $RequestedName }
    $matches = @($Manifest.skills.PSObject.Properties | Where-Object {
        (Test-ObjectProperty -Object $_.Value -Name 'upstreamName') -and $_.Value.upstreamName -eq $RequestedName
    })
    if ($matches.Count -gt 1) { throw "Multiple forks map to skill: $RequestedName" }
    if ($matches.Count -eq 1) { return $matches[0].Name }
    return $null
}

function Get-ManagedSkillPath {
    param($Manifest, [string]$RequestedName)
    $managedName = Get-ManagedName -Manifest $Manifest -RequestedName $RequestedName
    if (-not $managedName) { throw "Skill is not managed: $RequestedName" }
    $entry = $Manifest.skills.PSObject.Properties[$managedName].Value
    $path = Get-SafeChildPath -Root $script:RepoRoot -RelativePath $entry.path
    return [pscustomobject]@{ Name = $managedName; Entry = $entry; Path = $path }
}

function Assert-CleanRepository {
    $dirty = Invoke-Git @('status', '--porcelain')
    if ($dirty) { throw "Repository has uncommitted changes:`n$dirty" }
}

function Add-ManifestEntry {
    param($Manifest, [string]$Name, [hashtable]$Entry)
    if (Test-ObjectProperty -Object $Manifest.skills -Name $Name) {
        throw "Manifest entry already exists: $Name"
    }
    $Manifest.skills | Add-Member -NotePropertyName $Name -NotePropertyValue ([pscustomobject]$Entry)
    Save-Manifest $Manifest
}

function Commit-Paths {
    param([string]$Name, [string]$Message)
    $manifest = Get-Manifest
    $managed = Get-ManagedSkillPath -Manifest $manifest -RequestedName $Name
    $relative = $managed.Entry.path -replace '\\', '/'
    $null = Invoke-Git @('add', '--', $relative, 'manifest.json')
    if (Test-Git @('diff', '--cached', '--quiet', '--exit-code')) {
        Write-Host "NO_CHANGES $($managed.Name)"
        return $false
    }
    $null = Invoke-Git @('commit', '-m', $Message, '--', $relative, 'manifest.json')
    Write-Host "COMMITTED $($managed.Name)"
    return $true
}

function Assert-CommitMessage {
    param([string]$Message)
    if ($Message -notmatch '^(feat|fix|docs|style|refactor|test|chore|perf|ci|revert)(\([a-z0-9-]+\))?: .+') {
        throw 'Commit message must use: <type>(<optional-skill>): <summary>'
    }
}

function Require-Confirmation {
    param([string]$Summary, [hashtable]$Options)
    Write-Host "PREVIEW $Summary"
    if (-not (Get-Option -Options $Options -Name 'confirm' -Default $false)) {
        throw 'Confirmation required; rerun with --confirm.'
    }
}

function Get-JunctionTarget {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path
    if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $null }
    $target = @($item.Target)[0]
    if (-not $target) { return $null }
    return Get-FullPath $target
}

function Mount-Skill {
    param([string]$Name, [string]$Destination, [switch]$ReplaceExisting, [string]$RecoveryBackup)
    Assert-SafeName $Name
    $active = Get-SafeChildPath -Root $script:SkillsHome -RelativePath $Name
    $destinationFull = Get-FullPath $Destination
    $null = New-Item -ItemType Directory -Force -Path $script:SkillsHome

    if (Test-Path -LiteralPath $active) {
        $target = Get-JunctionTarget $active
        if ($target -and $target -eq $destinationFull) {
            Write-Host "MOUNTED $Name -> $destinationFull"
            return
        }
        if (-not $ReplaceExisting) { throw "Installed path conflicts with managed skill: $active" }
        if ($target) { throw "Refusing to replace unrelated Junction: $active -> $target" }
        [IO.Directory]::Delete($active, $true)
    }

    try {
        $null = New-Item -ItemType Junction -Path $active -Target $destinationFull
    } catch {
        if ($RecoveryBackup -and -not (Test-Path -LiteralPath $active)) {
            Copy-SkillDirectory -Source $RecoveryBackup -Destination $active
        }
        throw
    }
    Write-Host "MOUNTED $Name -> $destinationFull"
}

function Invoke-Adopt {
    param([string]$Target)
    Assert-CleanRepository
    $manifest = Get-Manifest
    $existing = Get-ManagedName -Manifest $manifest -RequestedName $Target
    if ($existing) {
        $managed = Get-ManagedSkillPath -Manifest $manifest -RequestedName $existing
        Write-Host "MANAGED $($managed.Name) $($managed.Path)"
        return
    }

    $source = Find-SkillSource $Target
    Assert-ValidSkill $source
    $sourceName = Get-SkillName $source
    $protected = Test-ProtectedSkill -Source $source -Name $sourceName
    $managedName = if ($protected) { "custom-$sourceName" } else { $sourceName }
    Assert-SafeName $managedName

    $mapped = Get-ManagedName -Manifest $manifest -RequestedName $sourceName
    if ($mapped) {
        $entry = $manifest.skills.PSObject.Properties[$mapped].Value
        if ($mapped -ne $managedName -or -not (Test-ObjectProperty -Object $entry -Name 'upstreamSource') -or $entry.upstreamSource -ne (Get-PortableSource $source)) {
            throw "A conflicting managed fork already exists for $sourceName"
        }
        Write-Host "MANAGED $mapped"
        return
    }

    $relative = "skills/$managedName"
    $destination = Get-SafeChildPath -Root $script:RepoRoot -RelativePath $relative
    if (Test-Path -LiteralPath $destination) { throw "Managed destination already exists: $destination" }

    $backup = $null
    $activeSource = Get-FullPath (Join-Path $script:SkillsHome $sourceName)
    if (-not $protected -and (Get-FullPath $source) -eq $activeSource) {
        $backup = Backup-SkillDirectory -Source $source -Name $sourceName
    }

    try {
        Copy-SkillDirectory -Source $source -Destination $destination
        if ($protected) { Set-SkillName -SkillPath $destination -OldName $sourceName -NewName $managedName }
        Assert-ValidSkill $destination

        $entry = [ordered]@{ path = $relative; kind = $(if ($protected) { 'fork' } else { 'adopted' }); source = (Get-PortableSource $source) }
        if ($protected) {
            $entry['upstreamName'] = $sourceName
            $entry['upstreamSource'] = Get-PortableSource $source
        }
        Add-ManifestEntry -Manifest $manifest -Name $managedName -Entry $entry
        $message = if ($protected) { "chore($managedName): 接管上游 skill" } else { "chore($managedName): 接管本地 skill" }
        $null = Commit-Paths -Name $managedName -Message $message
    } catch {
        if (Test-Path -LiteralPath $destination) { Remove-Item -LiteralPath $destination -Recurse -Force }
        if (Test-Git @('show', 'HEAD:manifest.json')) { $null = Invoke-Git @('restore', '--source=HEAD', '--', 'manifest.json') }
        throw
    }

    Mount-Skill -Name $managedName -Destination $destination -ReplaceExisting:(!$protected) -RecoveryBackup $backup
    Write-Host "ADOPTED $sourceName AS $managedName $destination"
}

function Invoke-Download {
    param([string]$Source, [hashtable]$Options)
    Assert-CleanRepository
    $ref = Get-Option -Options $Options -Name 'ref' -Default 'main'
    $requestedName = Get-Option -Options $Options -Name 'name'
    $repositoryUrl = $Source
    $subPath = $null

    if ($Source -match '^https://github\.com/([^/]+)/([^/]+)/tree/([^/]+)/(.+)$') {
        $repositoryUrl = "https://github.com/$($Matches[1])/$($Matches[2] -replace '\.git$', '').git"
        if (-not $Options.ContainsKey('ref')) { $ref = $Matches[3] }
        $subPath = $Matches[4]
    } elseif ($Source -match '^([^/]+)/([^/]+)$') {
        $repositoryUrl = "https://github.com/$($Matches[1])/$($Matches[2] -replace '\.git$', '').git"
    }

    $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("codex-skill-download-" + [guid]::NewGuid().ToString('N'))
    try {
        $null = Invoke-External -FilePath 'git' -ProcessArguments @('clone', '--depth', '1', '--filter=blob:none', '--branch', $ref, $repositoryUrl, $tempRoot)
        if ($subPath) {
            $sourcePath = Get-SafeChildPath -Root $tempRoot -RelativePath $subPath
            if (-not (Test-Path -LiteralPath (Join-Path $sourcePath 'SKILL.md') -PathType Leaf)) { throw "Skill not found at repository path: $subPath" }
        } elseif (Test-Path -LiteralPath (Join-Path $tempRoot 'SKILL.md') -PathType Leaf) {
            $sourcePath = $tempRoot
        } else {
            $matches = @(Get-ChildItem -LiteralPath $tempRoot -Filter SKILL.md -Recurse -File | Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' })
            if ($matches.Count -ne 1) { throw 'Repository must contain exactly one discoverable skill, or use a GitHub /tree/<ref>/<path> URL.' }
            $sourcePath = $matches[0].Directory.FullName
            $subPath = [IO.Path]::GetRelativePath($tempRoot, $sourcePath) -replace '\\', '/'
        }

        Assert-ValidSkill $sourcePath
        $originalName = Get-SkillName $sourcePath
        $name = if ($requestedName) { $requestedName } else { $originalName }
        Assert-SafeName $name
        $manifest = Get-Manifest
        if (Get-ManagedName -Manifest $manifest -RequestedName $name) { throw "Skill is already managed: $name" }
        $relative = "skills/$name"
        $destination = Get-SafeChildPath -Root $script:RepoRoot -RelativePath $relative
        $active = Get-SafeChildPath -Root $script:SkillsHome -RelativePath $name
        if (Test-Path -LiteralPath $destination) { throw "Managed destination already exists: $destination" }
        if (Test-Path -LiteralPath $active) { throw "Installed path already exists; use adopt instead: $active" }

        Copy-SkillDirectory -Source $sourcePath -Destination $destination
        if ($name -ne $originalName) { Set-SkillName -SkillPath $destination -OldName $originalName -NewName $name }
        Assert-ValidSkill $destination
        $entry = [ordered]@{ path = $relative; kind = 'downloaded'; upstreamRepository = $repositoryUrl; upstreamRef = $ref }
        if ($subPath) { $entry['upstreamPath'] = $subPath }
        Add-ManifestEntry -Manifest $manifest -Name $name -Entry $entry
        $null = Commit-Paths -Name $name -Message "chore($name): 下载并接管 skill"
        Mount-Skill -Name $name -Destination $destination
        Write-Host "DOWNLOADED $name $destination"
    } finally {
        if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
    }
}

function Invoke-Status {
    param([string]$Target, [hashtable]$Options)
    $branchStatus = Invoke-Git @('status', '--short', '--branch')
    Write-Host $branchStatus
    if ($Target) {
        $manifest = Get-Manifest
        $managedName = Get-ManagedName -Manifest $manifest -RequestedName $Target
        if ($managedName) {
            $managed = Get-ManagedSkillPath -Manifest $manifest -RequestedName $managedName
            Write-Host "MANAGED $managedName $($managed.Path)"
            $relative = $managed.Entry.path -replace '\\', '/'
            $skillStatus = Invoke-Git @('status', '--short', '--', $relative)
            if ($skillStatus) { Write-Host $skillStatus }
            if (Get-Option -Options $Options -Name 'diff' -Default $false) {
                $diff = Invoke-Git @('diff', '--', $relative)
                if ($diff) { Write-Host $diff }
            }
        } else {
            $source = Find-SkillSource $Target
            Write-Host "UNMANAGED $Target $source"
        }
    }
}

function Invoke-Save {
    param([string]$Target, [string]$Message)
    if (-not $Message) { throw 'save requires --message <message>' }
    Assert-CommitMessage $Message
    $manifest = Get-Manifest
    $managed = Get-ManagedSkillPath -Manifest $manifest -RequestedName $Target
    Assert-ValidSkill $managed.Path
    $null = Commit-Paths -Name $managed.Name -Message $Message
}

function Invoke-Sync {
    param([hashtable]$Options)
    Assert-CleanRepository
    $null = Invoke-Git @('fetch', '--prune', 'origin')
    $branch = Invoke-Git @('branch', '--show-current')
    if (-not $branch) { throw 'Detached HEAD is not supported.' }
    $remoteRef = "origin/$branch"
    if (-not (Test-Git @('show-ref', '--verify', '--quiet', "refs/remotes/$remoteRef"))) {
        Require-Confirmation -Summary "push new branch $branch to origin" -Options $Options
        $null = Invoke-Git @('push', '-u', 'origin', $branch)
        Write-Host "SYNCED pushed-new $branch"
        return
    }
    $counts = (Invoke-Git @('rev-list', '--left-right', '--count', "HEAD...$remoteRef")) -split '\s+'
    $ahead = [int]$counts[0]
    $behind = [int]$counts[1]
    if ($ahead -eq 0 -and $behind -eq 0) { Write-Host 'SYNCED up-to-date'; return }
    if ($ahead -eq 0) {
        $null = Invoke-Git @('merge', '--ff-only', $remoteRef)
        Write-Host "SYNCED fast-forward $behind"
        return
    }
    if ($behind -eq 0) {
        Require-Confirmation -Summary "push $ahead commit(s) from $branch" -Options $Options
        $null = Invoke-Git @('push', 'origin', $branch)
        Write-Host "SYNCED pushed $ahead"
        return
    }
    throw "Branches diverged: ahead=$ahead behind=$behind. Use merge $remoteRef --confirm."
}

function Invoke-Publish {
    param([hashtable]$Options)
    Assert-CleanRepository
    $branch = Invoke-Git @('branch', '--show-current')
    if (-not $branch) { throw 'Detached HEAD is not supported.' }
    Require-Confirmation -Summary "push branch $branch and local tags to origin" -Options $Options
    $null = Invoke-Git @('push', '-u', 'origin', $branch)
    $null = Invoke-Git @('push', 'origin', '--tags')
    Write-Host "PUBLISHED $branch"
}

function Invoke-Merge {
    param([string]$Target, [hashtable]$Options)
    if (Get-Option -Options $Options -Name 'abort' -Default $false) {
        $null = Invoke-Git @('merge', '--abort')
        Write-Host 'MERGE_ABORTED'
        return
    }
    if (Get-Option -Options $Options -Name 'continue' -Default $false) {
        $manifest = Get-Manifest
        foreach ($property in $manifest.skills.PSObject.Properties) {
            $path = Get-SafeChildPath -Root $script:RepoRoot -RelativePath $property.Value.path
            if (Test-Path -LiteralPath $path) { Assert-ValidSkill $path }
        }
        $null = Invoke-Git @('-c', 'core.editor=true', 'merge', '--continue')
        Write-Host 'MERGE_CONTINUED'
        return
    }
    if (-not $Target) { throw 'merge requires a branch or ref' }
    Assert-CleanRepository
    Require-Confirmation -Summary "merge $Target into the current branch" -Options $Options
    try {
        $null = Invoke-Git @('merge', '--no-ff', '-m', "chore: 合并 $Target", $Target)
        Write-Host "MERGED $Target"
    } catch {
        $conflicts = Invoke-Git @('diff', '--name-only', '--diff-filter=U') -AllowFailure
        if ($conflicts) { Write-Host "CONFLICTS`n$conflicts" }
        throw
    }
}

function Invoke-Release {
    param([string]$Target, [string]$Version)
    if ($Version -notmatch '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$') { throw "Invalid semantic version: $Version" }
    Assert-CleanRepository
    $manifest = Get-Manifest
    $managed = Get-ManagedSkillPath -Manifest $manifest -RequestedName $Target
    Assert-ValidSkill $managed.Path
    $tag = "skill/$($managed.Name)/v$Version"
    if (Test-Git @('rev-parse', '--verify', '--quiet', "refs/tags/$tag")) { throw "Tag already exists: $tag" }
    $null = Invoke-Git @('tag', '-a', $tag, '-m', "Release $($managed.Name) v$Version")
    Write-Host "RELEASED $tag"
}

function Invoke-Rollback {
    param([string]$Target, [string]$Reference, [hashtable]$Options)
    Assert-CleanRepository
    $manifest = Get-Manifest
    $managed = Get-ManagedSkillPath -Manifest $manifest -RequestedName $Target
    $relative = $managed.Entry.path -replace '\\', '/'
    if (-not (Test-Git @('cat-file', '-e', "${Reference}:$relative"))) { throw "Skill does not exist at reference: $Reference" }
    Require-Confirmation -Summary "restore $($managed.Name) from $Reference and create a new commit" -Options $Options
    $null = Invoke-Git @('restore', "--source=$Reference", '--', $relative)
    try {
        Assert-ValidSkill $managed.Path
    } catch {
        $null = Invoke-Git @('restore', '--source=HEAD', '--', $relative)
        throw
    }
    $null = Commit-Paths -Name $managed.Name -Message "revert($($managed.Name)): 回退到 $Reference"
    Write-Host "ROLLED_BACK $($managed.Name) $Reference"
}

function Invoke-Delete {
    param([string]$Target, [hashtable]$Options)
    Assert-CleanRepository
    $manifest = Get-Manifest
    $managed = Get-ManagedSkillPath -Manifest $manifest -RequestedName $Target
    Require-Confirmation -Summary "delete managed skill $($managed.Name); Git history and tags remain" -Options $Options

    $active = Get-SafeChildPath -Root $script:SkillsHome -RelativePath $managed.Name
    if (Test-Path -LiteralPath $active) {
        $junctionTarget = Get-JunctionTarget $active
        if (-not $junctionTarget -or $junctionTarget -ne (Get-FullPath $managed.Path)) {
            throw "Installed path is not the expected managed Junction: $active"
        }
        [IO.Directory]::Delete($active)
    }
    Remove-Item -LiteralPath $managed.Path -Recurse -Force
    $manifest.skills.PSObject.Properties.Remove($managed.Name)
    Save-Manifest $manifest
    $null = Invoke-Git @('add', '-A', '--', ($managed.Entry.path -replace '\\', '/'), 'manifest.json')
    $null = Invoke-Git @('commit', '-m', "chore($($managed.Name)): 删除受管 skill", '--', ($managed.Entry.path -replace '\\', '/'), 'manifest.json')
    Write-Host "DELETED $($managed.Name)"
}

function Invoke-Mount {
    param([string]$Target)
    $manifest = Get-Manifest
    $managed = Get-ManagedSkillPath -Manifest $manifest -RequestedName $Target
    Assert-ValidSkill $managed.Path
    Mount-Skill -Name $managed.Name -Destination $managed.Path
}

function Show-Help {
    Write-Host @'
skillctl status [name] [--diff]
skillctl adopt <name-or-path>
skillctl download <github-url> [--ref <ref>] [--name <name>]
skillctl edit <name>
skillctl save <name> --message <message>
skillctl sync [--confirm]
skillctl publish --confirm
skillctl merge <ref> --confirm | merge --continue | merge --abort
skillctl release <name> <MAJOR.MINOR.PATCH>
skillctl rollback <name> <tag-or-commit> --confirm
skillctl delete <name> --confirm
skillctl mount <name> | mount-all
'@
}

try {
    Assert-Repository
    $positions = @($parsed.Positionals)
    switch ($Command.ToLowerInvariant()) {
        'status' { Invoke-Status -Target $(if ($positions.Count) { $positions[0] } else { $null }) -Options $parsed.Options }
        'adopt' { if (-not $positions.Count) { throw 'adopt requires a name or path' }; Invoke-Adopt -Target $positions[0] }
        'download' { if (-not $positions.Count) { throw 'download requires a GitHub source' }; Invoke-Download -Source $positions[0] -Options $parsed.Options }
        'edit' {
            if (-not $positions.Count) { throw 'edit requires a skill name' }
            $managed = Get-ManagedSkillPath -Manifest (Get-Manifest) -RequestedName $positions[0]
            $editor = if ($env:CODE_EDITOR) { $env:CODE_EDITOR } elseif (Get-Command code -ErrorAction SilentlyContinue) { 'code' } else { $null }
            if ($editor) { $null = Start-Process -FilePath $editor -ArgumentList @($managed.Path) }
            Write-Host "EDIT $($managed.Name) $($managed.Path)"
        }
        'save' {
            if (-not $positions.Count) { throw 'save requires a skill name' }
            Invoke-Save -Target $positions[0] -Message (Get-Option -Options $parsed.Options -Name 'message')
        }
        'sync' { Invoke-Sync -Options $parsed.Options }
        'publish' { Invoke-Publish -Options $parsed.Options }
        'merge' { Invoke-Merge -Target $(if ($positions.Count) { $positions[0] } else { $null }) -Options $parsed.Options }
        'release' { if ($positions.Count -lt 2) { throw 'release requires a skill name and version' }; Invoke-Release -Target $positions[0] -Version $positions[1] }
        'rollback' { if ($positions.Count -lt 2) { throw 'rollback requires a skill name and reference' }; Invoke-Rollback -Target $positions[0] -Reference $positions[1] -Options $parsed.Options }
        'delete' { if (-not $positions.Count) { throw 'delete requires a skill name' }; Invoke-Delete -Target $positions[0] -Options $parsed.Options }
        'mount' { if (-not $positions.Count) { throw 'mount requires a skill name' }; Invoke-Mount -Target $positions[0] }
        'mount-all' {
            $manifest = Get-Manifest
            foreach ($property in $manifest.skills.PSObject.Properties) { Invoke-Mount -Target $property.Name }
        }
        'help' { Show-Help }
        default { Show-Help; throw "Unknown command: $Command" }
    }
    exit 0
} catch {
    Write-Error $_.Exception.Message
    exit 1
}
