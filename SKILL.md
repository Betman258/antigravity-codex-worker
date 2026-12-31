---
name: codex-worker
description: >-
  Delegate coding, refactoring, bug fixing, or codebase research to local OpenAI Codex CLI (`codex exec`) via lightweight launcher scripts while reviewing results independently.
  Activate whenever the user asks to delegate work to Codex CLI / GPT CLI (e.g., "让 Codex 写代码", "派发给 Codex/GPT", "用架构师+Codex 模式", "delegate implementation to Codex").
---

# Codex Worker

Delegate substantial work to local `codex exec` using the launcher script in `./scripts/` and verify its output before accepting. Optional task-spec templates live in `./resources/` (`implementation-task.md`, `bugfix-task.md`, `research-task.md`).

## How to Run

Resolve `<skill-dir>` and `<workspace-abs-path>` to literal paths and invoke:

```powershell
# Windows — Read-only (default; applies to the Codex child process):
pwsh -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>/scripts/run-codex.ps1" -WorkDir "<workspace-abs-path>" -SpecFile "<workspace-abs-path>/.codex-tasks/<task-id>-spec.md" -SummaryFile "<workspace-abs-path>/.codex-tasks/<task-id>-summary.md"

# Windows — Write / Build / Test (use danger-full-access explicitly when unelevated workspace-write blocks tools):
pwsh -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>/scripts/run-codex.ps1" -WorkDir "<workspace-abs-path>" -SpecFile "<workspace-abs-path>/.codex-tasks/<task-id>-spec.md" -SummaryFile "<workspace-abs-path>/.codex-tasks/<task-id>-summary.md" -Sandbox danger-full-access
```
```bash
# macOS / Linux (omit --sandbox for read-only default):
bash "<skill-dir>/scripts/run-codex.sh" --work-dir "<workspace-abs-path>" --spec-file "<workspace-abs-path>/.codex-tasks/<task-id>-spec.md" --summary-file "<workspace-abs-path>/.codex-tasks/<task-id>-summary.md" --sandbox workspace-write
```

### Flags & Launcher Behavior
- `-Sandbox` / `--sandbox`: default `read-only` (`read-only|workspace-write|danger-full-access`). Applies to the Codex child process; the launcher still creates/overwrites task artifacts under `.codex-tasks/` and appends `.codex-tasks/` to `.git/info/exclude`.
- `-Model`, `-ReasoningEffort`: both default to `""`, inheriting `~/.codex/config.toml`; pass explicitly only to override.
- `-SessionId <uuid>` (targets a specific session) or `-ResumeLast` (single-thread rework); mutually exclusive. Same-worktree writes must be serialized — use separate Git worktrees for concurrent write tasks.
- `-SkipGitCheck`: required for non-Git directories (no `.patch` snapshot is exported without Git). Also supports `-Image`, `-LogFile`, `-DiffFile`, `-StreamOutput`.
- Outputs: raw execution log goes to `.codex-tasks/<task-id>.log`, final reply to `<SummaryFile>` via `--output-last-message`, and receipt prints `Session: <uuid>` (best effort from log header). Write runs snapshot the worktree before/after and export the run-window delta to `.codex-tasks/<task-id>.patch` (warning explicitly if Git snapshot/diff fails).

## Practical Guardrails
- **Keep Codex out of Git history**: Tell Codex in the spec not to run `git commit`, `git push`, `git reset --hard`, or `git checkout --`. The launcher snapshots the worktree before and after to compute `.patch`, so history mutations break diff tracking.
- **State contracts, not full code**: Describe goals, file boundaries, interfaces, edge cases, and expected checks so you do not pay twice to write and copy the same code.
- **Do not poll while waiting**: Launch with `WaitMsBeforeAsync: 10000`. Once backgrounded, stop calling tools and wait for completion instead of tailing `.log`.
- **Verify independently**: Do not rely on `<SummaryFile>` alone. Check the `--stat` and inspect `.patch` (for large diffs, delegate patch review to a subagent rather than loading the whole file into main context), then run relevant checks/tests. For rework, pass concrete `file:line` feedback with `-SessionId <uuid>` (or `-ResumeLast`) and escalate to the user if stuck.
- **No silent commits**: Do not run `git commit` or `git push` unless the user asks for it.
