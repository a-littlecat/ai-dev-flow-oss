# ai-dev-flow

开发流程 skill 本身，也按它自己管：开发相关请求从 `skills/ai-dev-flow/SKILL.md` 进入。

- **信任等级**：L0（合并前问维护者）。
- **北极星**：无（流程 skill 本身，效果看使用它的项目）。
- **合并收口**：统一走 `pwsh -NoProfile -File skills/ai-dev-flow/scripts/land.ps1 -Branch <分支> -Verify "<验证摘要>" -Review "<自验或审查摘要>"`，合完自动清理已合并分支与 worktree。
- **高风险路径（必经独立审查）**：`AGENTS.md`、`skills/ai-dev-flow/SKILL.md`、`skills/ai-dev-flow/reference.md`、`skills/ai-dev-flow/templates/project-agents.example.md`、`skills/ai-dev-flow/scripts/land.ps1`、`models.ps1`、`cleanup.ps1`、`verify-ledger.ps1`。
- **改了哪里跑哪些**（退出码 0 才算通过）：改了 `scripts/<名字>.ps1` 跑 `tests/<名字>.tests.ps1`（`notify.ps1` 跑 `tests/status.tests.ps1`）；改了任何 `.md` 跑 `pwsh -NoProfile -File skills/ai-dev-flow/scripts/check-md.ps1`；其他或几个脚本都改了跑 `pwsh -NoProfile -File tests/run-all.ps1`。
- **不提交**：密钥、任何项目的数据、本机绝对路径。
