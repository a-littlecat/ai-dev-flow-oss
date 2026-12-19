# ai-dev-flow

[中文](README.md)

`ai-dev-flow` is a development-workflow skill for AI coding agents (Claude Code, Codex, and others). You decide three things only: **direction** (what you want), **taste** (whether results that need a human eye look right), and **one-way doors** (actions that cannot be undone). Building, proving, independent review, merging, and retrospectives are orchestrated by the skill.

Quality rests on machines and script gates, not on heavy process or constant prompting:

- **Conversation-driven flow with targeted verification.** Daily work runs directly from natural language without `/next` loops or mandatory queue upkeep. Pre-merge runs targeted checks with verifiable same-tree receipts; full regression runs are triggered directly via each project's own verify command before major releases or shared-base changes.
- **Risk-tiered independent review & active parallelism.** Single low-risk changes run directly and self-verify while non-conflicting multi-item work fans out in parallel when the central model table sets `"parallel": "active"` (surfaced directly by `models.ps1`). Routine business/frontend/algorithm work uses a 1-round medium review plus targeted recheck, while security/gate/verify/rule changes use up to 2-round high-tier review. Reviewers verify same-tree test receipts instead of re-running costly tests, R1 fixes blocking issues only, and visual reviews route through `models.ps1` rather than unlisted host built-in subagents. Reviews are cross-vendor by default, falling back to a fresh same-vendor session only when explicitly allowed via `sameVendorFallback` and no other vendor is available.
- **Single merge-and-cleanup gate (`scripts/land.ps1`).** Every merge into trunk goes through `land.ps1`, verifying a clean trunk checkout (without blocking unrelated untracked files unless paths collide), rebased branch, clean `git diff --check`, and verification/review summaries, then immediately invoking `cleanup.ps1` to remove merged branches and clean worktrees.
- **On-demand multi-model councils.** Portfolio and project reviews follow [one procedure](skills/ai-dev-flow/reference.md) in section 2. Recommendations cite evidence and are checked against later outcomes.
- **Stop when the premise breaks.** When measured numbers show the approach does not work, the agent notifies you instead of piling on patches.

Reversible work is not paused to ask "should I?": the agent does it and shows the result; you can overturn it afterwards.

## How it works

| Tier | When | Who decides |
|---|---|---|
| Self-driving | Reversible, and verify can prove it | Merged according to the project's trust level |
| Take a look | Reversible, but a human must judge the result | You say "ok" before it merges |
| One-way door | Push, release, writing real data, deleting, external messages, spending, security settings | You authorize first |

Trust levels live in the project's `AGENTS.md`: L0 asks you every time (default), L1 stacks finished items for you to merge in a batch, L2 merges directly and you spot-check later. Only you change the level.

The agent comes to you only for: a one-way door, a result you need to look at, a direction choice, being stuck, or measured results that break the premise. Questions are batched into one message, each with a recommended answer.

Daily use is pure natural language: ask for features, fixes, status checks, acceptance prep, retrospectives, or merges directly without maintaining a daily queue.

## Layout

```
skills/ai-dev-flow/
  SKILL.md               core rules (the only file needed for routine work)
  reference.md           on-demand reference: harness setup, council, retrospectives, multi-project, hosts & scripts
  templates/             model table example (models.example.json) & lean project AGENTS template (project-agents.example.md)
  scripts/               PowerShell helpers (8 active)
tests/                   script tests: pwsh -NoProfile -File tests/run-all.ps1
```

The rules are written in Chinese. Modern coding agents read them fine in any conversation language; the reports they write follow your language.

## Install

Tell Claude Code or Codex:

```
Install ai-dev-flow following https://github.com/a-littlecat/ai-dev-flow-oss/blob/main/INSTALL.md
```

The agent checks your environment, copies the files, links them into Claude Code, and confirms the install. It asks before overwriting anything already there, and asks you once about the optional extras: phone push and permission-prompt notifications. The steps are in [INSTALL.md](INSTALL.md) if you prefer to install by hand. Use the same sentence to upgrade.

Scripts require Windows and PowerShell 7. The rules themselves are platform-neutral.

## License

MIT, see [LICENSE](LICENSE).
