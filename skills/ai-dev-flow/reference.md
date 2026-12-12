# ai-dev-flow：按需参考手册

日常单线开发只读 `SKILL.md`；本文件仅在碰到对应场景时按节查阅。

---

## 1. 给项目搭验证（Harness）

项目自带的客观验证是自走的前提。升级 L1 之前须具备：

1. **一键 verify**：一条命令（如 `scripts/verify.ps1`、`npm run verify`），含格式化、类型检查、lint、关键回归和 `check-md.ps1 -Repo .`，退出码 0 才算过；目标几分钟内跑完，超 10 分钟（或项目自定阈值）排"快检提速"。支持多 worktree 并行跑不互相破坏。
2. **增量快检 + 后台空闲全量**：快检超 2 分钟的，在 `AGENTS.md` 写"改了哪里跑哪些"对照表（末行"其他 → 全量"），并在总览 `projects.json` 配 `trunkVerify`（需要准备环境的配 `trunkSetup`）。合并前只跑对照表选出的测试，全量由计划任务每 15 分钟调 `watch.ps1` 拉起 `trunk-check.ps1` 在空闲/夜间低优先级单发跑最新主干；等待可用内存超时或内存不足归类为机器忙不记红，普通纯超时前两次跳过重试、同一棵树同命令连续第 3 次纯超时记红并通知，真红写 `.agents/trunk-red.json`。
3. **能操作产品与慢验证**：Web 用 Playwright 抓图；桌面/宿主软件用独立 CLI 驱动并抓日志和图；数据处理用真实样例副本对比期望输出；独占资源（宿主软件、设备、GPU）做成慢验证队列，不接管用户正在用的实例。
4. **`AGENTS.md` 目录与去耦合边界**：压在 100 行以内，写清 verify 命令、对照表、高风险路径清单、信任等级、北极星、单向门补充、验收铺场脚本和文档入口；**禁止抄写具体开发模型名、编排宿主与思考档位**，只留一句指向总览 `models.json` / `INTENT.md` 的指针及本项目特有例外（线上运行模型、数据隔离等）。
5. **hooks 与权限底线**：hooks 只放零例外规则（拦敏感路径/push、提交前扫密钥与本机绝对路径），写完实测触发一次；碰外部软件和真实数据的操作收进固定入口脚本守底线（只处理副本、不接管用户实例）。`.agents/` 写进 `.gitignore`。

---

## 2. 大方向、核心指标与多模型会诊

- **新方向先做原型**：换路线、加砍子系统或预计超 3 天的方向，先做 1～3 天可扔的端到端分支原型（不合主干），与现状或"直接给最强通用模型"同条件比质量、费用、用时；比过再由用户拍板排正式项。
- **重大决定记录**：换路线/核心做法、加砍子系统、改评分/北极星口径、改上线范围、超预算，任何信任等级都报用户定（列清背景、选项对效果/耗时/花费的差别和推荐）。用户拍板后在 `docs/decision-log.md` 记一行 `- <YYYY-MM-DD>（<类别>）：<决定> 原话："<原话>"`。
- **北极星（事件触发）**：量最终交付物，口径写进 `AGENTS.md`（无则写明原因并经用户确认），记录在 `docs/northstar.md`（`| 日期 | 分数 | 费用 | 用时 | 条件 | 一句 |`）。在重大里程碑、发版前、怀疑效果退化或用户点名时量；未达目标且连续两次无改善或一次大跌，立刻按前提不成立报用户。
- **多模型会诊（按需）**：仅用于核心蓝图定稿前、重大里程碑体检、怀疑底层前提有误或用户点名时。按第 4 节所选表展开 `council` 全部席位（单次 `models.ps1` 只返回首个可用候选），逐席过滤 `disabled` 并应用有效选项（含 `optionOverrides`），保持多厂商异构席位，席位缺席如实写明，不能用同模型补席。**只读不加 worktree 隔离、不读客户数据**，2 轮封顶：
  1. 准备半页 Brief（目标、硬约束、必读范围、只读红线）；
  2. **R1 独立盲审**：三方彼此不可见，并行输出 ① 路线判断与高危隐患（带文件行号）、② 体验断点、③ 极简务实与高上限两条备选路线、④ 最危险的 2–3 个未验证假设；
  3. **R2 匿名交叉挑刺**：脱敏标为评审 A/B/C，不重读代码、纯文本对抗（每方 ≤500 字），输出 ① 互挑软肋（允许自我修正）、② 核心分歧站队、③ 先做 Top 3 与别动 Top 2；
  4. 按 `SKILL.md` 第 6 节翻译成白话共识、核心分歧权衡、少数派警告与推荐方案交用户拍板，不和稀泥缝合。

---

## 3. 事件驱动复盘与清理

不再按 7 天日历空转；在**出现返工提交（`修复：` 兼容半角 `:`，或 `revert`）、验收/线上漏网、推进中记下工具/环境/规则卡点或用户说"复盘"**时触发：

1. 查看 `LESSONS.md` 头部 `reviewed-through` 之后的新提交，找返工、越权或薄验证，并汇总推进中记下的环境/工具/规则卡点，记为教训（`原因 / 证据 / Seen`）并更新 `reviewed-through` 与 `reviewed-on`。
2. **升级与减法纪律**：`Seen >= 2` 的教训优先升级为架构/类型、测试、lint 或 hook；**若确实要加一条文字规则，先检查能否改成机器检查，写清何时适用与为什么，或同时删掉一条对前沿模型已无用的旧文字规则**。若觉得模型产出偏浅，先调高思考强度参数而非在提示词里堆强语气词。只出现 1 次且两周未复发的教训直接删。规则大幅增删后，用后续真实任务的返工率与耗时对比效果，避免凭感觉加规则。通用流程教训提进 `ai-dev-flow/docs/requests.md`。
3. 摘要写 `.agents/digest/<日期>.md`（保留 `北极星 / 返工 / 建议` 前缀供 `status.ps1` 提取），发给用户时翻译成一屏白话。
4. 顺手跑 `cleanup.ps1` 清已合并分支和 worktree，把队列和 `AGENTS.md` 压回简洁状态。

---

## 4. 多项目总览与关联项目

- **本地总览仓库**（永不 push，不放项目代码/密钥，允许本机路径）：`AGENTS.md`、`INTENT.md`（项目优先级、关注重点、编排宿主、积极并行开关与额度规则）、`projects.json`（项目状态、分支、`modelTable`、`trunkVerify`/`trunkSetup`、`trunkMinFreeMemGB` 等空闲全量门槛）、`models.json`、`decisions.md`、`LESSONS.md`。
- **单一真源与选表**：编排宿主、开发与审查模型、思考档位、附加选项及积极并行开关统一由总览 `models.json` 与 `INTENT.md` 管控（额度紧时在总览撤掉积极并行即全局回退，不写死在项目或工具里）；各业务项目 `AGENTS.md` 禁止抄写具体开发模型名、编排宿主与档位（只留指向总览的指针及本项目特有例外，如线上运行模型、数据隔离、高风险路径与验证入口）。从目标项目原仓或 worktree（含子目录）运行 `pwsh -NoProfile -File <skill>/scripts/models.ps1 -Role <角色> -Config <总览>/projects.json [-Writer <写方模型>] -Json`：默认用清单旁的 `models.json`；若 `projects[]` 匹配到当前仓库根或 Git 公共目录所在原仓且配置了 `modelTable`（清单目录内相对路径），则自动切换该项目专表，专表缺失或无效时报错。`-Table` 仍可直接指定表，与 `-Config` 互斥。
- **派前核对**：常规与高危两档审查都传 `-Writer`，其他角色省略。默认跨厂商优先，仅在所选表的 `sameVendorFallback` 显式列出该角色且无可用异厂商候选时才返回 `SameVendorFallback=true`（允许另开不继承写方历史的同厂商独立新会话，单向门换不到仍先问用户）。退出 2 先纠正配置，退出 3 停报（不擅自换模型或额外付费）。候选支持 `vendor`、`providerDrivers`、`effortOption`、`options` 和按席位条件及 `until` 限时生效的 `optionOverrides`（格式见 `templates/models.example.json`）。
- **收状态、跨项目转达与配套联动**：收状态统一跑只读 `status.ps1`，转述给用户时翻译成白话。跨项目决定写进目标项目 `docs/requests.md`（`## <日期> <主题>`，状态"待转"）单独提交，**同一步叫醒对方会话**（消息首行写 `来自 <项目> 会话`）；在总览 `INTENT.md` 开启积极并行时，总览排活或项目间发协作请求若主线依赖配套项目，顺手核对对方是否空闲且不抢独占资源（宿主软件、大内存全量验证），空闲即默认一并拉起联动，不再只留请求单不叫人。**跨项目请求只传递需求与事实，目标项目的验收、合并与单向门授权必须由用户在目标项目会话里直接给出，总览不代转批准。**关联项目靠接口契约与带散列的冻结包衔接，不跨仓改代码。
- **通知与定时**：通知走 `notify.ps1`（本机 `%APPDATA%\ai-dev-flow\notify.json` 配 Bark，只把 `user`/`stuck` 推手机）；系统计划任务只保留一条每 15 分钟无窗跑 `watch.ps1` 拉起 `trunk-check.ps1`。

---

## 5. 宿主实战与脚本清单

当前编排宿主、各角色模型、思考档位、附加选项（如快速模式）及积极并行策略统一以总览 `INTENT.md` 与 `models.json`（经 `models.ps1 -Config <总览>/projects.json` 查表）为准；下述各宿主仅约定如何把查表结果准确落地，不写死具体模型与档位。

### T3 Code

- **派活与派审**：用 `delegate_task`（写代码或需隔离复现时加 `isolation: "worktree"`），先查 `pwsh -NoProfile -File <skill>/scripts/models.ps1 -Role <角色> -Config <总览>/projects.json [-Writer <写方模型>] -Json`（审查传 `-Writer` 并核对 `SameVendorFallback`）透传 `Provider`/`Model`/`Options`。每线程首次调用 `orchestrator_capabilities`，选项键以驱动返回为准；遇到 `omittedModels > 0` 时带 `search` 复核目标模型，不凭短列表误判不可用。跨驱动按驱动填参数（如 `providerDrivers` 指向 `antigravity` 时用 `thought_level`）。
- **Antigravity 额度红线**：不用 `agy --agent`、自定义 Agent（`.agents/agents/*`）或第三方插件 Agent（约 4 倍扣额度）；保持默认 Agent + `AGENTS.md` + Skills + T3 宿主注入（1 倍计费）。
- **项目会话**：开/找会话用 `t3_thread_launch` / `t3_thread_list` / `t3_thread_send`（不用 `launch.ps1`），不按固定项目个数卡死排队——轻量同步、汇报、查状态随开随做，仅避免多个重活同时争抢本机独占资源（宿主软件、大内存全量验证）或切碎用户注意力。

### Codex / Claude Code

- **Codex 原生派活**：按查表返回的 `Provider`、`Model` 与 `Options`（如 `reasoningEffort`、`serviceTier`）落实设置——新线程按表填 `model`、`thinking`（`serviceTier=priority` 对应快速模式），原生 `spawn_agent` 用 `fork_turns="none"` 并透传 `model` 与思考档位（速度继承根会话，表内要求快速时派前确认根会话已开快速）。宿主无法落实查表选项或额度耗尽时停报，不用提示词代替参数，不擅自换模型或额外付费。写代码或需隔离复现时用独立 worktree。
- **Claude Code**：使用原生子 agent 加 worktree 隔离，用户级 `Notification` hook 可接 `notify.ps1 -Hook`。

### 各宿主通用核对

- **原生派活/派审三项核对**：① 写方结束后核对已留下新提交且工作区干净；② 派审时确认审查方检出的正是目标提交 `head`（在目标分支上派隔离 worktree，且审查回复明报实际检出 commit）；③ 审完核对被跟踪文件零改动并确认无残留临时目录。

### 脚本清单（`skills/ai-dev-flow/scripts/`）

- **活跃维护（9 个）**：`trunk-check.ps1`（后台空闲全量）、`watch.ps1`（定时拉起全量）、`verify-ledger.ps1`（按代码树记账免重跑）、`models.ps1`（查模型与选项）、`status.ps1`（多项目只读汇总）、`notify.ps1`（系统/Bark 通知）、`cleanup.ps1`（清理已合并分支与 worktree）、`check-md.ps1`（查 Markdown 控制字符与断表）、`archive-requests.ps1`（归档已完成请求）。
- **冻结兼容（2 个）**：`dispatch.ps1`、`launch.ps1`——保留原路径供既有项目外派入口与纯命令行环境兼容使用，**不再同步规则提示词、不再新增功能**。由于旧外派脚本内嵌审查提示已冻结，主会话采纳其输出前按 `SKILL.md` 复核——若含真实样本可复现缺陷或触及授权/规则文档，按必须修处理，不沿用旧提示直接放行。
