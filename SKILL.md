---
name: codex-worker
description: >-
  使用 Windows PowerShell 脚本将编码、重构、修复或代码调查委派给本机 Codex CLI（`codex exec`），并由主代理统筹复核与验收。
  当用户要求派发给 Codex CLI / GPT CLI（如“让 Codex 写代码”、“派发给 Codex/GPT”、“用架构师+Codex 模式”、“delegate implementation to Codex”）时使用。
---

# Codex Worker

本技能供主代理统筹、验收和汇报。子代理执行已分配的任务时，以交接要求为准，不因读到本技能而承担主代理职责或自行继续委派。

- **默认轻快开发（省 token）**：除非用户明确要求跑完整测试或深度压测，否则按“最快跑通、最少 token”推进；必要复核与检查仍按第 4、5 节执行。

## Windows 启动

> **任务转入后台后等系统完成通知，绝对别轮询日志或任务状态（省 token）。** 不要调用 `manage_task`、`Get-Content`、`tail` 或定时器查进度；出现超时、空回报或状态异常时按第 3 节排查。

在调用工具中设置 `WaitMsBeforeAsync: 10000`（这是宿主工具参数，不是脚本参数）。将示例中的 `<skill-dir>` 与 `<workspace-abs-path>` 换成实际绝对路径；本机 Windows `unelevated` 模式下 `workspace-write` 会拦编译或补丁，已授权的写入、编译或测试用第二条。

```powershell
# 只读调查（默认）
pwsh -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>/scripts/run-codex.ps1" -WorkDir "<workspace-abs-path>" -SpecFile "<workspace-abs-path>/.codex-tasks/<task-id>-spec.md" -SummaryFile "<workspace-abs-path>/.codex-tasks/<task-id>.md"

# 已授权的写入、编译或测试
pwsh -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>/scripts/run-codex.ps1" -WorkDir "<workspace-abs-path>" -SpecFile "<workspace-abs-path>/.codex-tasks/<task-id>-spec.md" -SummaryFile "<workspace-abs-path>/.codex-tasks/<task-id>.md" -Sandbox danger-full-access
```

## 参数与产物

- `-Sandbox` 作用于 Codex 子进程，可选 `read-only`、`workspace-write`、`danger-full-access`，默认 `read-only`。只读模式仍写日志和摘要，不做快照，不调用 `git`，也不创建或清理 `-DiffFile`。
- `-Model`、`-ReasoningEffort` 默认沿用 `~/.codex/config.toml`，需要覆盖时才传。续聊用 `-SessionId <uuid>`，取回执中的 `Session:`（从日志前 80 行提取）。
- 非 Git 目录加 `-SkipGitCheck`。写入模式用系统临时目录里的 Git 仓库做快照，不在工作目录建 `.git`。另支持 `-Image`、`-LogFile`、`-DiffFile`。
- 日志默认写到 `<task-id>.log`，最后回复写到 `-SummaryFile`。写入模式前后拍快照（临时文件放 `%TEMP%`，直接过滤 `.codex-tasks/`，不改 `.git/info/exclude`），有改动时导出 `<task-id>.patch`（含二进制；失败退出也会尝试导出）。若快照失败或跳过大于 1 MiB 的未跟踪文件（回执会标 `patch incomplete`），需人工核查被跳过的文件。输出路径不能是目录、不能互撞、也不能与 `-SpecFile` 相同。

## Codex 执行与检查

- 在任务说明里约束 Codex：未获授权不执行 `git commit`、`git push`、`git reset --hard` 或 `git checkout --`，否则会干扰前后快照计算补丁；主代理自己未经用户要求也不要 `git commit` 或 `git push`。
- 同一工作树内的写入任务必须串行；需要并行写入时使用独立 Git worktree。
- 完成后先看回执 `--stat`，再核对 `.patch`，按第 4、5 节复核和验收（大补丁可交给独立子代理审查）。需要返工时带上具体 `文件:行号`，用 `-SessionId` 续聊；卡住时上报用户处理。

## 1. 执行与授权

- **执行授权**：讨论时只读，明确要求执行或修改后推进。普通执行细节自行决定，关键方向不清或危险操作缺少授权时再确认。
- **权限边界**：委派不能扩大权限，受阻先核对范围与授权，不换工具绕过限制。

## 2. 委派与交接

- **委派时机**：单项调查量大或需要独立审查时也应委派。范围清楚、已掌握情况的简单小事可以自己做。
- **人员选择**：按任务需要和代理实际能力选人。
- **任务拆分**：先定整体交付标准，再按能独立交付和验收的结果拆分，每次委派一个明确目标；同一目标的调查、修改和测试可以一起做。
- **交接内容**：交接写清目标、范围、必要背景、产出、验收办法及验证负责人。提供准确文件路径供按需读取，读不到的关键资料附摘录。
- **协作约定**：交接注明必要的工作区、版本和授权边界。需配合的任务在派发前约定输入和输出。
- **原话转交**：用户指定转交的要求原样转交，与主代理补充说明分开。

## 3. 任务推进

- **并行安排**：两项以上能独立推进的复杂任务优先并行委派；前置结果未到，不启动依赖任务。
- **修改冲突**：并行修改范围不重叠，共享文件由一人负责，会冲突时隔离或串行。
- **会话选择**：同一项工作及依赖已有背景的后续任务优先复用原会话；无关任务或独立审查新建会话。
- **会话跟进**：记清任务对应的会话，同一任务进行中不另开一份，续聊以新增信息为主，必要时重申或纠正已有背景。
- **等待与异常**：正常等后台通知；超时、空回报或状态异常时先查状态。等待时推进其他独立工作，不无故重复已派出的调查；汇总前收齐所需结果。
- **返工接手**：返工优先找原代理，交代具体问题；主代理已掌握情况时，可在授权范围内明确交接后接手补救。

## 4. 独立复核

- **复核分工**：关键逻辑、跨模块或高风险改动，找未参与实现的子代理复核；其余简单文字、格式及明确的小修改由主代理检查。
- **审查交接**：派审查时提供必要背景、事实、标准和证据，不预先给质量结论。
- **复核完成**：需独立复核的改动，完成复核并处理已确认的阻塞问题后再验收；复核后有实质修改，再复核受影响部分。

## 5. 回报与验收

- **回报内容**：子代理按任务实际情况回报结果、实际改动、检查命令与结果、证据位置、阻塞，以及未完成和未验证的部分。
- **检查范围**：子任务检查自身交付及其直接影响，整合后检查整体。
- **检查证据**：检查证据须对应实际交付的内容，改动或同步后重跑受影响的检查，条件未变时可复用有效证据。
- **最终验收**：主代理检查漏做、越界和额外改动，不能只信子代理总结。
