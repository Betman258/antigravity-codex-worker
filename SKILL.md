---
name: codex-worker
description: >-
  Delegate coding, refactoring, bug fixing, or codebase research to local OpenAI Codex CLI (`codex exec`) via a lightweight Windows PowerShell launcher while reviewing results independently.
  Activate whenever the user asks to delegate work to Codex CLI / GPT CLI (e.g., "让 Codex 写代码", "派发给 Codex/GPT", "用架构师+Codex 模式", "delegate implementation to Codex").
---

# Codex Worker

Delegate substantial work to local `codex exec` using `scripts/run-codex.ps1` and verify its output before accepting.

## How to Run (Windows)

Resolve `<skill-dir>` and `<workspace-abs-path>` to literal paths and invoke with `WaitMsBeforeAsync: 10000`. **任务转入后台后，立刻停止调用工具、等系统完成通知就行，绝对不要轮询状态或偷看 `.log`（省 token）。**

```powershell
# Read-only (default; applies to the Codex child process):
pwsh -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>/scripts/run-codex.ps1" -WorkDir "<workspace-abs-path>" -SpecFile "<workspace-abs-path>/.codex-tasks/<task-id>-spec.md" -SummaryFile "<workspace-abs-path>/.codex-tasks/<task-id>.md"

# Write / Build / Test (use danger-full-access explicitly when unelevated workspace-write blocks tools):
pwsh -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>/scripts/run-codex.ps1" -WorkDir "<workspace-abs-path>" -SpecFile "<workspace-abs-path>/.codex-tasks/<task-id>-spec.md" -SummaryFile "<workspace-abs-path>/.codex-tasks/<task-id>.md" -Sandbox danger-full-access
```

### Flags & Launcher Behavior
- `-Sandbox`: default `read-only` (`read-only|workspace-write|danger-full-access`). Applies to the Codex child process. In `read-only` mode, the launcher does **not** snapshot or touch `-DiffFile` (neither creating its parent directory nor deleting an existing file).
- `-Model`, `-ReasoningEffort`: both default to `""`, inheriting `~/.codex/config.toml`; pass explicitly only to override.
- `-SessionId <uuid>`: continue a specific previous session (use the `Session:` value printed in the receipt). Same-worktree writes must be serialized — use separate Git worktrees for concurrent write tasks.
- `-SkipGitCheck`: required for non-Git directories. Write runs still snapshot via a temporary `--git-dir` in OS temp (with zero `.git` created in `<WorkDir>`) and export `.patch`. Also supports `-Image`, `-LogFile`, `-DiffFile`.
- Outputs: raw execution log goes to `<task-id>.log`, final reply to `<SummaryFile>` via `--output-last-message`, and the receipt prints `Session: <uuid>` (best effort from the first 80 log lines). Write runs snapshot before/after (keeping temporary snapshot files in OS temp and filtering `.codex-tasks/` in code without editing `.git/info/exclude`) and export the run-window delta (with `--binary`, even when Codex exits non-zero) to `<task-id>.patch`, warning explicitly if snapshots fail or untracked files > 1 MiB are skipped. Output paths must not collide with each other or `-SpecFile`.

## Practical Guardrails
- **Keep Codex out of Git history**: Tell Codex in the spec not to run `git commit`, `git push`, `git reset --hard`, or `git checkout --`. The launcher snapshots the worktree before and after to compute `.patch`, so history mutations break diff tracking.
- **后台等通知，绝对别轮询日志（省 token）**：任务放后台跑起来之后，直接结束本轮等系统自动唤醒就行。Codex 运行期间**不要**调用 `manage_task`、`Get-Content`、`tail` 或定时器去查进度——反复轮询既浪费上下文又白烧 token，没有任何好处。
- **Verify independently via diff**: Do not rely on `<SummaryFile>` alone. Check the `--stat` and inspect `.patch` (for large diffs, delegate patch review to a subagent rather than loading the whole file into main context), then run relevant checks/tests. For rework, pass concrete `file:line` feedback with `-SessionId <uuid>` and escalate to the user if stuck.
- **No silent commits**: Do not run `git commit` or `git push` unless the user asks for it.

> **最后再强调一遍（省 token）：** 启动 Codex 后立刻停手等完成通知，**绝对不要循环轮询 `.log` 或任务状态。**
