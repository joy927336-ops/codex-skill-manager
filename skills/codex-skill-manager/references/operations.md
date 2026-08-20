# Operation Contract

Run commands from any directory. The script discovers its repository, or accepts test overrides through `CODEX_SKILL_REPO`, `CODEX_SKILLS_HOME`, and `CODEX_SKILL_BACKUPS`.

```powershell
& D:\about-codex\skill-repo\tools\skillctl.ps1 status [name] [--diff]
& D:\about-codex\skill-repo\tools\skillctl.ps1 adopt <name-or-path>
& D:\about-codex\skill-repo\tools\skillctl.ps1 download <github-url> [--ref <ref>] [--name <name>]
& D:\about-codex\skill-repo\tools\skillctl.ps1 edit <name>
& D:\about-codex\skill-repo\tools\skillctl.ps1 save <name> --message "feat(name): summary"
& D:\about-codex\skill-repo\tools\skillctl.ps1 sync [--confirm]
& D:\about-codex\skill-repo\tools\skillctl.ps1 publish --confirm
& D:\about-codex\skill-repo\tools\skillctl.ps1 merge <ref> --confirm
& D:\about-codex\skill-repo\tools\skillctl.ps1 merge --continue
& D:\about-codex\skill-repo\tools\skillctl.ps1 merge --abort
& D:\about-codex\skill-repo\tools\skillctl.ps1 release <name> <MAJOR.MINOR.PATCH>
& D:\about-codex\skill-repo\tools\skillctl.ps1 rollback <name> <tag-or-commit> --confirm
& D:\about-codex\skill-repo\tools\skillctl.ps1 delete <name> --confirm
```

`sync` fetches first. It fast-forwards when only the remote is ahead, pushes with confirmation when only local is ahead, and stops on divergence. `rollback` restores one skill from a historical tree and records a new revert commit. Version tags use `skill/<name>/vMAJOR.MINOR.PATCH`.

`mount` and `mount-all` are bootstrap helpers. They create missing Junctions but refuse to replace conflicting installed directories.

On merge conflicts, inspect `status`, resolve only the listed files, validate affected skills, stage the resolutions, then use `merge --continue`. Use `merge --abort` to return to the pre-merge state.
