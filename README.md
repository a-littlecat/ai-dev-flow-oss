# ai-dev-flow

[English](README.en.md)

`ai-dev-flow` 是给 AI 编程助手（Claude Code、Codex 等）用的开发流程 skill。你只管三件事：**方向**（要什么）、**品味**（需要人看的结果对不对）、**单向门**（撤不回的事做不做）。做、证明、独立审查、合并、复盘由它调度。

质量押在机器上，不押在流程和询问上：

- **项目自带 verify**：一条命令能判对错；按改动选测试，全量放到合并后机器空闲时在后台跑。
- **另一家模型审一次**：写和审不是同一个会话，最多两轮，不过就拆小重做。
- **每周量北极星**：在真实验收数据上量最终交付物，方向不对早发现。
- **推翻前提就停**：实测数字说明做法不成立时，单独通知你，不继续堆补丁。

能撤回的事不停下来问"要不要"：直接做，给出结果，你事后可以推翻。

## 结构

```
skills/ai-dev-flow/
  SKILL.md              总览（唯一入口）：定档、什么时候找你、信任等级、怎么沟通
  modules/build.md      理解 → 做 → 证明
  modules/verify.md     独立审查：谁审、说明模板、几轮、记在哪
  modules/land.md       合并、提交正文模板、合并后清理
  modules/diagnose.md   诊断：先有能判对错的信号再修
  modules/orchestrate.md 队列格式、派活、模型设置表、关联项目
  modules/harness.md    给项目搭验证：verify、对照表、后台全量、hooks、权限
  modules/garden.md     每周复盘、教训升级、清理
  modules/direction.md  原型、决定卡、北极星、多模型会诊
  modules/portfolio.md  多项目总览：项目清单、收状态、转达、通知
  modules/hosts.md      T3、Claude Code、Codex 的具体做法
  templates/            决定卡、模型设置表样例
  scripts/              PowerShell 脚本，清单见 scripts/README.md
skills/next/SKILL.md    /next：在项目里按队列一项接一项做，直到需要你
skills/next/cloud.md    在云端会话里做一项
tests/                  脚本的测试，pwsh -NoProfile -File tests/run-all.ps1 全跑
```

## 怎么用

| 你说 | 它会 |
|---|---|
| `/next`（可带答复，如 `/next #7 按你的`） | 按队列一项接一项做、审、合，直到需要你才收尾、发通知 |
| 想做 X、修 Y | 定档，做到需要你的地方 |
| 现在到哪了 | 用大白话同步进展、需要你决定的事和真风险 |
| 开始验收 / 验收结束 | 按需自动铺好/清理验收环境（只用于需要人看的项或你主动想试，机器能证的绝不打扰） |
| 可以 / 可以合并 | 合并 |
| 不对 / 报错了 | 先分类，再诊断 |
| 复盘 | 看一周合进去的东西，给你一份白话摘要 |
| 先停 | 停在安全点，写进队列 |

它只在这几种情况找你：单向门要授权、要你亲眼看、方向要选、卡住了、实测结果推翻了做法的前提。每次一次问完，附推荐答案。

| 档 | 情况 | 谁说了算 |
|---|---|---|
| 自走 | 能撤回，verify 能证明对错 | 按信任等级合并 |
| 看一眼 | 能撤回，但要人看效果 | 你说"可以"才合 |
| 单向门 | push、发版、改正式数据、删除、对外、花钱、安全设置 | 你授权才做 |

信任等级写在项目 `AGENTS.md`：L0 每次问你（默认），L1 摞好一次合一批，L2 直接合、你事后抽查。只由你改。

同时推进几个项目时，另建一个只在本地的总览仓库放项目清单、模型设置表和跨项目决定；`scripts/status.ps1` 一次收齐各项目的状态（`modules/portfolio.md`）。所有模块按需读取，单项目只用前面几个就够。

## 安装

在 Claude Code 或 Codex 里说一句：

```
按 https://github.com/a-littlecat/ai-dev-flow-oss/blob/main/INSTALL.md 安装 ai-dev-flow
```

AI 编程助手会检查环境，复制文件，接上 Claude Code，再确认装好。遇到已有文件不会直接覆盖，先问你。手机推送、权限通知、后台全量测试这几个可选功能也一次问你要不要。步骤见 [INSTALL.md](INSTALL.md)，想自己装就照着做。升级也用同一句话。

只在 Windows + PowerShell 7 上用。

## 版本

- **3.0.12**（2026-12-06）：
  - **模型设置表增强**：支持候选级附加选项（`options`）与按 `provider`/`model`/`role` 匹配的精确到小时/分钟限时覆盖（`optionOverrides`，到点自动失效恢复默认）；`models.ps1 -Json` 输出完整 `Options` 与 `ActiveOverrides`，同步更新 `templates/models.example.json`、`modules/orchestrate.md`、`modules/hosts.md` 与单元测试。
  - **纯白话汇报加固**：执行方与审查方固定回复新增「人话结果 / 人话结论」行，`SKILL.md` 第 6 节补齐 8–10 行常规篇幅约束、正反示例与发送前自检，同步更新 `modules/verify.md`、`modules/orchestrate.md`、`scripts/dispatch.ps1` 与单元测试。
- **3.0.11**（2026-11-29）：同步 3.0.1–3.0.11 全部改进：
  - **沟通与规则精简**：全场景去黑话与自然沟通规范（覆盖对话、方案对比、会诊、复盘、多项目汇总与通知），取消固定三段模板；精简审查与派活重复条款、按需建立内部记录文件；亲手改坏验证改为仅在修 bug、核心改动或改验证门禁时必做，并同步 `dispatch.ps1` 固定提示。
  - **审查收敛与多模型会诊**：新增按需 3 异构厂商「多模型会诊」协议与 `council` 角色；收紧独立审查 P0/P1 后果红线、强制封顶 P2 降级反例、高风险层 vs 普通层分层约束、R1 禁带 P2 与 R2 起默认分诊 Pass（常规修复软上限 2 轮）。
  - **按需验收与脚本加固**：新增「开始验收 / 验收结束」口令；`models.ps1` 支持按驱动/配置项解析 `EffortOption` 与自定义 provider 实例；`trunk-check.ps1` 支持可用内存检查与纯等内存超时归类；`hosts.md` 补充 T3 短列表折叠复核与额度约束说明。
- **3.0.0**：首个公开版本。

## 许可

MIT，见 [LICENSE](LICENSE)。
