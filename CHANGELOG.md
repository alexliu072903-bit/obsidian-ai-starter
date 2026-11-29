# Changelog

## Unreleased

- Prepare a complete plugin/settings candidate before publishing; reject invalid JSON and missing artifacts without replacing an old plugin.
- Preserve custom fields and existing defaults; restore this run's files after ordinary publication failure without overwriting later edits.
- Preserve current Git branch and every ref; initialize main only for new repositories.
- Preview backup through a disposable index and require confirmation before vault Git writes. Refuse staged input, mismatched origin, detached/parent repositories and non-empty remotes; report push failure without claiming success.
- Replace the old smoke test's empty Node stub with real settings merge and real vault Git fixtures. Add actual macOS and Windows PowerShell 5.1/7 workflows; Windows validation remains dependent on the corresponding CI result.
- Refresh bilingual setup/recovery guidance and project cover; keep existing Codex/generic agent guidance.

## 1.0.0 — 2026-07-30

- Added native macOS installation through `scripts/setup.sh`.
- Rebuilt the Windows installer with reliable native-command exit handling.
- Migrated Pi installation to `@earendil-works/pi-coding-agent`.
- Pinned Pi, vault tools, and Obsidian plugin versions for reproducible builds.
- Added strict Obsidian vault validation and isolated temporary build directories.
- Made GitHub backup opt-in, private-first, previewed, and confirmation-gated.
- Added a cross-platform compatibility patch for the upstream Obsidian Pi plugin.
- Replaced outdated API-key instructions with Pi’s current `/login` flow.
- Removed unsupported `/plan`, `/loop`, `/swarm`, and unverified cost claims.
- Added Windows/macOS validation in GitHub Actions.
