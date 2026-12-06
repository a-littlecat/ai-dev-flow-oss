# 宿主相关的做法

各宿主（T3、Claude Code 桌面和命令行、Codex）的具体写法。用到哪个读哪段；没有这个宿主或工具的，跳过，不算失败。

## T3

- **派活**：`delegate_task`。`target` 写 `providerInstanceId`（如 `codex`、`antigravity`、`claudeAgent` 或自定义 provider 实例名）、模型和选项，写代码的每项用 `isolation: "worktree"`。派前先用 `models.ps1 -Json` 查总览 `models.json`（可从项目 `.agents/local.json` 的 `overviewDir` 定位），从结果取 `Provider` 和 `Model`，`Options` 非空时完整传给 `target.options`。每个线程第一次派之前调一次 `orchestrator_capabilities`，选项参数名以该 provider 实例返回的能力为准。**短列表折叠陷阱**：`orchestrator_capabilities` 默认只返回部分模型（有 `omittedModels > 0` 时会折掉自定义实例下的部分模型）；目标模型不在默认短列表中时，必须带 `search: "<model>"` 复核，严禁只凭短列表或同名禁用 provider 判定模型不可用。跨驱动运行时也按驱动能力填写，例如 `antigravity` 驱动跑 Claude 仍用 `thought_level`。复核后仍不在目标 provider 中就告诉用户，不自己换。派完等完成通知，不轮询。任务说明照 `orchestrate.md` 第 2 节自己写全（没有 `dispatch.ps1` 的固定尾部）。
- **Antigravity 额度约束**：不要用 `agy --agent`、项目/全局自定义 Agent（`.agents/agents/*`）或第三方插件 Agent（`agy 1.5.17+` 会按约 4 倍扣额度，5 小时和每周池同受影响）。角色分工继续用默认 Agent + `AGENTS.md` + Skills + 外部调度器；T3 通过 `_meta.antigravity.systemPrompt.append` 注入的宿主指令实测仍按 1 倍标准倍率计费。
- **找别的项目的会话**：`t3_thread_list`（按项目）认出线程，`t3_thread_send` 发消息；消息第一行写"来自 <项目> 会话"。
- **开项目会话**：你在 T3 里运行时用 `t3_thread_launch` 开，不用 `launch.ps1`（它开的命令行后台会话 T3 侧栏看不到）。新开还是发消息照清单的 `wake`（发消息用上一条的 `t3_thread_send`）；新开的开在项目主检出，`message` 写 `/next`，带用户答复时写 `/next #<编号> <原话>`；用 `pwsh -NoProfile -File <skill>/scripts/models.ps1 -Role orchestrate -Config <总览>/projects.json -Json` 取首选。`modelSelection.instanceId` 填返回的 `Provider`（支持自定义 provider 实例名），`modelSelection.model` 填 `Model`，`Options` 非空时完整传给 `modelSelection.options`，选项参数名以 `orchestrator_capabilities` 返回的能力为准。开之前用 `t3_thread_list`（`allProjects`，不含子任务，`statuses` 传 preparing、queued、starting、running、waiting，沿 `nextCursor` 翻到底或数到上限）数在做的项目主线程，不算你自己这个线程；到了 `INTENT.md` 的上限（默认 3）就不开。

## Claude Code

- **后台子 agent**：Agent 工具，`isolation: "worktree"`，后台运行。worktree 默认从仓库默认分支开出（设置 `worktree.baseRef`）。
- **会话间发消息**：`ListAgents` 列出会话，`SendMessage` 发。`/next` 开的会话名字多半一样，先对上是哪个项目（看对方发来的消息，或 T3 线程列表），分不清就问用户，不猜着发。
- **开项目会话**（在终端里运行时；在 T3 里见上面 T3 一段）：`pwsh -NoProfile -File <skill>/scripts/launch.ps1 -Project '<清单里的名字>' -Config <总览>/projects.json -Max <上限>`，在 PowerShell 里运行。开的是命令行后台会话（`claude --bg`），用命令行登录的账号；退出码 3 是已有会话（发消息），4 是到了上限，5 是清单要求开在桌面应用里。第一次用前：用户级设置加 `"worktree": { "bgIsolation": "none" }`；每个项目文件夹在命令行里信任过一次。
- **会话标题**：桌面应用里可以用 `set_session_title` 把 `/next` 的标题改成 `<项目> #<编号> <短语>`。只改含 `next` 或"队列"的自动标题，用户自己起的不碰。
- **通知 hook**：用户级 `Notification` hook 接 `notify.ps1 -Hook`，等权限、等回答时弹通知。改 hook 是安全设置，用户同意才改。

## Codex

- 用它原生的子 agent，每项一个 worktree。
- 审查（单向门档请 Codex 时）：`Get-Content -Raw -Encoding UTF8 <brief.md> | codex exec --ephemeral --sandbox workspace-write -m <model> -c model_reasoning_effort=high -C <tmp> -o <out.md> -`。

## 外部 CLI agent（dispatch.ps1）

项目配了 `scripts/dispatch.json` 的，用 `<skill>/scripts/dispatch.ps1` 派写或审（`-Agent`、`-Model`、`-Review <分支>`、`-Continue <分支>`、`-Wait`、`-List`、`-CleanReviews`）。配置格式和退出码见 `scripts/README.md` 和脚本开头的注释。`-Wait` 放进后台任务，等它的完成通知。
