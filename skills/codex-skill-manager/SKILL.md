---
name: codex-skill-manager
description: Manage, adopt, modify, version, synchronize, merge, roll back, and delete personal Codex skills. Use whenever the user asks to change a skill so unmanaged skills are adopted or safely forked before editing.
---

# Codex Skill Manager

Use `scripts/skillctl.ps1` for deterministic repository, manifest, backup, and Junction operations. The canonical repository is `D:\about-codex\skill-repo`; installed paths under `~/.codex/skills` are only entrypoints.

## Required edit workflow

Before modifying any skill:

1. Run `status <name>` and resolve the skill through `manifest.json`.
2. If it is unmanaged, run `adopt <name-or-path>` automatically. The user has pre-authorized this adoption step.
3. Modify the managed path returned by the command, validate it, then run `save <name> -Message "<type>(<name>): <Chinese summary>"`.
4. Do not publish merely because the user requested a modification. Push only when the user explicitly asks to sync, upload, publish, or push.

Ordinary local skills retain their name and are backed up before their installed directory becomes a Junction. System and plugin-managed skills are never moved or edited in place; `adopt` creates a `custom-<name>` fork and records the mapping. Future edits to the upstream name target that fork.

Stop and ask only when the source is ambiguous, a conflicting fork already has a different upstream, a safe backup cannot be made, or the skill identity cannot be validated.

## Language default

- Write new personal skill prose and newly added instructions in Simplified Chinese by default.
- Keep skill names, frontmatter keys, command names, code, API identifiers, file paths, schemas, and exact protocol or tool text in their required original form.
- For an existing English or upstream skill, translate only new or intentionally changed prose unless the user requests a full translation; this keeps diffs small and future merges practical.
- Use English by default only when the skill explicitly targets an international audience or must mirror upstream documentation.

## Safety

- Preview and require `--confirm` for delete, rollback, merge, publish, or any push.
- Never force-push, hard-reset, silently overwrite a directory, or resolve merge conflicts by guessing.
- Keep adoption and subsequent edits in separate commits.
- Stage only the selected skill and `manifest.json`.
- Preserve tags and Git history when deleting or rolling back.

Read [references/operations.md](references/operations.md) when exact command behavior, recovery, or conflict handling is needed.
