---
name: codex-worker
description: >-
  用 Windows PowerShell 脚本把写代码、重构、修复或代码调查的工作派给本机 Codex CLI（`codex exec`），主代理负责统筹、复核和验收。
  当用户说“让 Codex 写代码”“派发给 Codex/GPT”“用架构师+Codex 模式”或“delegate implementation to Codex”时使用。
---

# Codex Worker

默认按轻快开发推进，也就是用最快跑通、最少 token 的方式干活。除非用户明确要求跑完整测试或深度压测，否则别主动加码；该做的复核和检查仍按第 4、5 节来。

## Windows 启动

> **任务转到后台后等系统完成通知就行，别轮询进度（省 token）。** 不要用 `manage_task`、`Get-Content`、`tail` 或定时器反复查状态；出现超时、空回报或状态异常时，再按第 3 节排查。

调用终端工具时把 `WaitMsBeforeAsync` 设成 `10000`。这是外面调命令那个工具自己的参数，不是脚本参数。运行前把命令里的 `<skill-dir>`、`<workspace-abs-path>` 和 `<task-id>` 换成实际内容，目录用绝对路径。只读调查直接用第一条；已授权的写入、编译或测试用第二条，因为这台 Windows 平时是普通非管理员权限，用 `workspace-write` 沙盒会拦住编译和打补丁，所以这里传 `-Sandbox danger-full-access`。

```powershell
# 只读调查（默认）
pwsh -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>/scripts/run-codex.ps1" -WorkDir "<workspace-abs-path>" -SpecFile "<workspace-abs-path>/.codex-tasks/<task-id>-spec.md" -SummaryFile "<workspace-abs-path>/.codex-tasks/<task-id>.md"

# 已授权的写入、编译或测试
pwsh -NoProfile -ExecutionPolicy Bypass -File "<skill-dir>/scripts/run-codex.ps1" -WorkDir "<workspace-abs-path>" -SpecFile "<workspace-abs-path>/.codex-tasks/<task-id>-spec.md" -SummaryFile "<workspace-abs-path>/.codex-tasks/<task-id>.md" -Sandbox danger-full-access
```

## 常用参数

- `-Sandbox` 管 Codex 子进程的权限，可选 `read-only`、`workspace-write`、`danger-full-access`，默认是 `read-only`。只读模式仍会写日志和摘要，但不拍快照，不调用 `git`，也不创建或清理 `-DiffFile`。
- `-Model` 和 `-ReasoningEffort` 默认继承 `~/.codex/config.toml` 里的配置，想临时换一个时再传。
- `-SessionId <uuid>` 用来接着指定会话往下聊。编号从运行回执里的 `Session:` 字段拿，脚本会从日志前 80 行里提取出来。
- 非 Git 目录要加 `-SkipGitCheck`。写入模式会在系统临时目录建一个临时 Git 仓库来拍快照，不会在工作目录里建 `.git`。
- 需要附图时传 `-Image`；想自定义日志或补丁的输出路径，传 `-LogFile` 或 `-DiffFile`。

## 输出文件与快照

默认情况下，日志写到 `<task-id>.log`，Codex 的最后回复写到 `-SummaryFile`。这些输出路径不能是目录，彼此不能指向同一路径，也不能和 `-SpecFile` 相同。

写入模式靠前后对比算出改动：脚本在 Codex 开跑前和结束后各拍一次快照，有改动就导出 `<task-id>.patch`（里面会包含二进制文件）。就算 Codex 失败退出，脚本也会尝试导出。

拍照产生的临时文件都放在 `%TEMP%` 里，脚本会直接跳过 `.codex-tasks/`，不会改你项目的 `.git/info/exclude`。如果拍照失败，回执会打印 `warning`；如果跳过大于 5 MiB、还没交给 Git 管的新文件，回执会标 `patch incomplete`，这时要人工检查被跳过的文件。

## 派活与验收

- **未获授权时，在任务说明里写明让 Codex 不要执行 `git commit`、`git push`、`git reset --hard` 或 `git checkout --`。** 这些命令会打乱运行前后的快照，导出的补丁就会对不上。主代理自己未经用户要求，也不要执行 `git commit` 或 `git push`。
- **同一份工作目录里的写入任务必须排队串行。** 需要同时写的话，各自切到独立的 Git worktree 里做。
- 跑完先看回执里的 `--stat` 了解改了哪些文件，再看 `.patch` 核对具体改动，按第 4、5 节复核和验收；改动太大时可以交给独立子代理看。要返工就带上具体的 `文件:行号`，用 `-SessionId` 接着聊；卡住了就交给用户处理。
- **中途想追加或改方向**（`codex exec` 是一次性调用，不支持半路插话，也别硬塞 `codex queue` 避免退出竞态）：不急的小补充等跑完后拿回执里的 `Session:` 续聊；必须立刻改方向时，先停掉后台任务，从 `<task-id>.log` 前 80 行的 `session id:` 拿到会话编号，再传 `-SessionId` 接着发新要求。写入任务被中途停掉后，续跑前先看一眼工作区现状（`git status` / `git diff`），确认没有半截改动干扰。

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
