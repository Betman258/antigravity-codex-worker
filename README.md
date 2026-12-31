# antigravity-codex-worker (Windows)

A lightweight Windows-only Antigravity skill that delegates coding, refactoring, bug fixing, or codebase research to local OpenAI Codex CLI (`codex exec`) through `scripts/run-codex.ps1` — no MCP server, no daemon, no extra dependencies.

这是一个只面向 Windows 的轻量 Antigravity 技能：通过 `scripts/run-codex.ps1` 把任务交给本地 `codex exec`，无需 MCP 服务或额外依赖。

- Default `read-only` sandbox; inherits `~/.codex/config.toml` unless overridden via `-Model` / `-ReasoningEffort`.
- Pipes task specs via UTF-8 stdin, writes final reply via `--output-last-message`, and offloads raw logs to `.log`.
- Write runs export a before/after `.patch` diff (works for both Git repos and non-Git directories via a temp `--git-dir` in `%TEMP%`).
- Full flags, behavior, and guardrails live in [SKILL.md](./SKILL.md) (single source of truth).

## Install

```powershell
git clone https://github.com/Betman258/antigravity-codex-worker.git "$HOME\.gemini\config\skills\codex-worker"
```

## Example

> Use `codex-worker` to review `scripts/foo.ps1` in read-only mode, or implement the change and inspect the `.patch` diff before accepting.

## Structure

```text
codex-worker/
├── SKILL.md                # Flags, launcher behavior, and guardrails
├── scripts/
│   └── run-codex.ps1       # Windows PowerShell launcher
└── LICENSE                 # MIT License
```
