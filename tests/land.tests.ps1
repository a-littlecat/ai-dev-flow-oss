param(
    [string]$Script = (Join-Path $PSScriptRoot '../skills/ai-dev-flow/scripts/land.ps1'),
    [switch]$Keep
)
# land.ps1 的检查：在系统临时目录建一次性仓库与模拟仓库外 ~/.t3/worktrees 隔离目录，
# 断言前置校验（主干、干净工作区、基线、diff --check、摘要必填、防脚下目录）、no-ff/ff-only 合并与自动清场。
#   pwsh -NoProfile -File tests/land.tests.ps1
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$Script = [IO.Path]::GetFullPath($Script)
$pwsh = (Get-Process -Id $PID).Path
$root = Join-Path ([IO.Path]::GetTempPath()) ("land-fixture-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$repo = Join-Path $root '项目 主仓'
$t3Base = Join-Path $root '.t3/worktrees/proj'
$null = New-Item -ItemType Directory -Force -Path $repo, $t3Base
$fail = 0
function Check($name, $cond) { if ($cond) { "ok   $name" } else { "FAIL $name"; $script:fail++ } }
function G {
    $o = git -C $repo -c user.name=t -c user.email=t@t -c init.defaultBranch=main -c core.autocrlf=false @args 2>&1
    if ($LASTEXITCODE) { throw "git $args`n$o" }
    $o
}
function WtG([string]$dir) {
    $a = @($args | Select-Object -Skip 0)
    $o = git -C $dir -c user.name=t -c user.email=t@t -c core.autocrlf=false @a 2>&1
    if ($LASTEXITCODE) { throw "git -C $dir $a`n$o" }
    $o
}
function Put([string]$dir, [string]$rel, [string]$text) {
    $p = Join-Path $dir $rel
    $null = New-Item -ItemType Directory -Force -Path (Split-Path $p)
    [IO.File]::WriteAllText($p, $text, [Text.UTF8Encoding]::new($false))
}
function Run([string[]]$Extra, [string]$WorkDir = $repo) {
    Push-Location -LiteralPath $WorkDir
    try {
        $o = @(& $pwsh -NoProfile -File $Script @Extra 2>&1 | ForEach-Object { "$_" })
        [pscustomobject]@{ Out = $o; Text = ($o -join "`n"); Code = $LASTEXITCODE }
    } finally { Pop-Location }
}
function HasBranch([string]$n) { [bool](git -C $repo branch --list $n) }

try {
    $null = G init -q
    $null = G config user.name 't'
    $null = G config user.email 't@t'
    Put $repo 'base.txt' "base`n"
    $null = G add base.txt
    $null = G commit -qm 'init'

    # 1. 摘要必填校验
    $null = G branch empty-branch
    $r = Run @('-Branch', 'empty-branch', '-Review', '低风险自验')
    Check 'missing -Verify exits 2' ($r.Code -eq 2 -and $r.Text -match '-Verify')
    $r = Run @('-Branch', 'empty-branch', '-Verify', 'tests green')
    Check 'missing -Review exits 2' ($r.Code -eq 2 -and $r.Text -match '-Review')
    $r = Run @('-Branch', 'empty-branch', '-Verify', '   ', '-Review', '低风险自验')
    Check 'blank -Verify exits 2' ($r.Code -eq 2 -and $r.Text -match '-Verify')
    $r = Run @('-Branch', 'main', '-Verify', 'tests green', '-Review', '低风险自验')
    Check 'branch equals trunk exits 2' ($r.Code -eq 2 -and $r.Text -match '主干本身')
    $r = Run @('-Branch', 'empty-branch', '-Verify', 'tests green', '-Review', '低风险自验')
    Check 'branch with no new commits exits 2' ($r.Code -eq 2 -and $r.Text -match '没有新提交')
    $null = G branch -d empty-branch

    # 2. 仓库外模拟 ~/.t3/worktrees/<proj>/t3-noff 分支：测试各种前置拦阻、DryRun 与 no-ff 合并＋自动清场
    $wtNoFf = Join-Path $t3Base 't3-noff-01'
    $null = G worktree add -q -b 'feat/noff-demo' $wtNoFf
    Put $wtNoFf 'feature.txt' "hello`n"
    $null = git -C $wtNoFf add feature.txt
    $null = git -C $wtNoFf -c user.name=t -c user.email=t@t commit -qm 'add feature'

    # 2a. 在待合并 worktree 内部运行被拦截
    $r = Run @('-Branch', 'feat/noff-demo', '-Verify', 'run-all exit 0', '-Review', '独立审查：Astra high，1 轮 Pass') $wtNoFf
    Check 'running inside target worktree exits 2 and points to main repo' ($r.Code -eq 2 -and $r.Text -match '隔离 worktree' -and $r.Text -match 'Set-Location')

    # 2b. 分支 worktree 有未提交改动时拦截
    Put $wtNoFf 'untracked.tmp' 'wip'
    $r = Run @('-Branch', 'feat/noff-demo', '-Verify', 'run-all exit 0', '-Review', '低风险自验')
    Check 'dirty branch worktree exits 2' ($r.Code -eq 2 -and $r.Text -match 'worktree 不干净')
    Remove-Item -LiteralPath (Join-Path $wtNoFf 'untracked.tmp') -Force

    # 2c. 主工作区存在已跟踪文件未提交改动（未暂存修改或已暂存新文件）时拦截
    Put $repo 'base.txt' "base modified`n"
    $r = Run @('-Branch', 'feat/noff-demo', '-Verify', 'run-all exit 0', '-Review', '低风险自验')
    Check 'dirty main checkout (modified tracked file) exits 2' ($r.Code -eq 2 -and $r.Text -match '主工作区不干净')
    $null = G checkout -- base.txt

    Put $repo 'staged-only.txt' "staged`n"
    $null = G add 'staged-only.txt'
    $r = Run @('-Branch', 'feat/noff-demo', '-Verify', 'run-all exit 0', '-Review', '低风险自验')
    Check 'dirty main checkout (staged new file) exits 2' ($r.Code -eq 2 -and $r.Text -match '主工作区不干净')
    $null = G reset -q HEAD -- 'staged-only.txt'
    Remove-Item -LiteralPath (Join-Path $repo 'staged-only.txt') -Force

    # 2c-2. 主工作区存在无冲突未跟踪文件时放行（DryRun 与正式合并均不误拦，合并后原未跟踪文件完好保留）
    Put $repo 'scratch.txt' "keep-untracked-root`n"
    Put $repo 'local-notes/note.md' "keep-untracked-nested`n"

    # 2d. 主工作区停在非主干分支或分离头时拦截并输出准确切回命令
    $null = G checkout -q -b 'side-work'
    $r = Run @('-Branch', 'feat/noff-demo', '-Trunk', 'main', '-Verify', 'run-all exit 0', '-Review', '低风险自验')
    Check 'main checkout off trunk exits 2 with switch command' ($r.Code -eq 2 -and $r.Text -match '不在主干 main' -and $r.Text -match 'git -C .* switch main')
    $null = G checkout -q --detach HEAD
    $r = Run @('-Branch', 'feat/noff-demo', '-Trunk', 'main', '-Verify', 'run-all exit 0', '-Review', '低风险自验')
    Check 'main checkout detached exits 2 with switch command' ($r.Code -eq 2 -and $r.Text -match '分离头 HEAD' -and $r.Text -match 'switch main')
    $null = G switch -q main
    $null = G branch -d 'side-work'

    # 2e. DryRun 不修改仓库
    $beforeHead = (G rev-parse HEAD)
    $r = Run @('-Branch', 'feat/noff-demo', '-Verify', 'run-all exit 0', '-Review', '独立审查：Astra high，1 轮 Pass', '-Title', 'feat: add demo', '-DryRun')
    Check 'dry run exits 0, previews merge and cleanup, changes nothing' (
        $r.Code -eq 0 -and $r.Text -match 'DryRun 通过.*--no-ff' -and $r.Text -match 'cleanup\.ps1 -Branch feat/noff-demo' -and
        (G rev-parse HEAD) -eq $beforeHead -and (Test-Path -LiteralPath $wtNoFf) -and (HasBranch 'feat/noff-demo'))

    # 2f. 正式 --no-ff 合并＋自动清理仓库外 worktree 与分支
    $r = Run @('-Branch', 'feat/noff-demo', '-Verify', 'run-all exit 0', '-Review', '独立审查：Astra high，1 轮 Pass @abc1234', '-Title', 'feat: add demo')
    $parents = @((G rev-list --parents -n 1 HEAD) -split ' ')
    $msg = (G log -1 --format=%B) -join "`n"
    Check 'no-ff land succeeds, writes merge commit with verify and review summary' (
        $r.Code -eq 0 -and $parents.Count -eq 3 -and
        $msg -match '^feat: add demo' -and $msg -match '验证：run-all exit 0' -and $msg -match '审查：独立审查：Astra high，1 轮 Pass @abc1234')
    Check 'no-ff land removes external t3 worktree and branch without orphan parent removal' (
        -not (Test-Path -LiteralPath $wtNoFf) -and -not (HasBranch 'feat/noff-demo') -and
        ((G worktree list --porcelain) -join "`n") -notmatch 't3-noff-01' -and (Test-Path -LiteralPath $t3Base))
    Check 'no-ff land preserves non-conflicting untracked files in main checkout' (
        (Get-Content -LiteralPath (Join-Path $repo 'scratch.txt') -Raw) -eq "keep-untracked-root`n" -and
        (Get-Content -LiteralPath (Join-Path $repo 'local-notes/note.md') -Raw) -eq "keep-untracked-nested`n")

    # 3. 主干前进后，旧基线分支被拦并提示 rebase
    $wtBehind = Join-Path $t3Base 't3-behind-02'
    $null = G worktree add -q -b 'feat/behind' $wtBehind
    Put $wtBehind 'behind.txt' "behind`n"
    $null = git -C $wtBehind add behind.txt
    $null = git -C $wtBehind -c user.name=t -c user.email=t@t commit -qm 'behind commit'
    Put $repo 'trunk-advance.txt' "adv`n"
    $null = G add trunk-advance.txt
    $null = G commit -qm 'advance trunk'
    $r = Run @('-Branch', 'feat/behind', '-Verify', 'ok', '-Review', '低风险自验')
    Check 'branch behind trunk exits 2 with rebase command' ($r.Code -eq 2 -and $r.Text -match '未基于最新主干 main' -and $r.Text -match 'rebase main')

    # rebase 后再测 git diff --check 拦截（行尾空白）
    $null = git -C $wtBehind -c user.name=t -c user.email=t@t rebase -q main
    Put $wtBehind 'trailing.txt' "bad trailing space   `n"
    $null = git -C $wtBehind add trailing.txt
    $null = git -C $wtBehind -c user.name=t -c user.email=t@t commit -qm 'trailing whitespace'
    $r = Run @('-Branch', 'feat/behind', '-Verify', 'ok', '-Review', '低风险自验')
    Check 'diff --check failure exits 2' ($r.Code -eq 2 -and $r.Text -match 'diff --check 未通过')

    # 修复空白后测 --ff-only 合并＋自动清理外部 worktree 与分支
    Put $wtBehind 'trailing.txt' "clean line`n"
    $null = git -C $wtBehind add trailing.txt
    $null = git -C $wtBehind -c user.name=t -c user.email=t@t commit -qm 'fix whitespace'
    $expectedSha = (git -C $wtBehind rev-parse HEAD).Trim()
    $r = Run @('-Branch', 'feat/behind', '-Mode', 'ff-only', '-Verify', 'unit tests pass', '-Review', '低风险自验')
    Check 'ff-only land keeps exact commit sha and cleans up external worktree and branch' (
        $r.Code -eq 0 -and (G rev-parse HEAD) -eq $expectedSha -and
        $r.Text -match '模式：--ff-only' -and $r.Text -match '验证：unit tests pass' -and
        -not (Test-Path -LiteralPath $wtBehind) -and -not (HasBranch 'feat/behind'))
    Check 'ff-only land preserves non-conflicting untracked files in main checkout' (
        (Get-Content -LiteralPath (Join-Path $repo 'scratch.txt') -Raw) -eq "keep-untracked-root`n" -and
        (Get-Content -LiteralPath (Join-Path $repo 'local-notes/note.md') -Raw) -eq "keep-untracked-nested`n")

    # 4. -NoCleanup 保留分支与 worktree
    $wtKeep = Join-Path $t3Base 't3-keep-03'
    $null = G worktree add -q -b 'feat/keep' $wtKeep
    Put $wtKeep 'keep.txt' "keep`n"
    $null = git -C $wtKeep add keep.txt
    $null = git -C $wtKeep -c user.name=t -c user.email=t@t commit -qm 'keep commit'
    $r = Run @('-Branch', 'feat/keep', '-Verify', 'ok', '-Review', '低风险自验', '-NoCleanup')
    Check 'NoCleanup merges but keeps worktree and branch' ($r.Code -eq 0 -and (Test-Path -LiteralPath $wtKeep) -and (HasBranch 'feat/keep'))
    $null = G worktree remove $wtKeep
    $null = G branch -d 'feat/keep'

    # 5. B1 回归：候选分支新增路径（含开头带空格的合法文件名）与主仓被 Git 忽略的本地文件冲突时，两种模式均中止且不覆盖原文件
    Put $repo '.gitignore' "*.env`n"
    $null = G add '.gitignore'
    $null = G commit -qm 'ignore env files'
    foreach ($envFile in 'local.env', ' local.env') {
        Put $repo $envFile "SECRET_LOCAL=keep-me`n"
        $wtIgnore = Join-Path $t3Base ("t3-ignore-" + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $null = G worktree add -q -b 'feat/add-default-env' $wtIgnore
        Put $wtIgnore $envFile "SECRET_LOCAL=default-overwrite`n"
        $null = git -C $wtIgnore add -f -- $envFile
        $null = git -C $wtIgnore -c user.name=t -c user.email=t@t commit -qm "commit default $envFile"
        $beforeB1 = (G rev-parse HEAD)
        foreach ($mode in 'no-ff', 'ff-only') {
            $r = Run @('-Branch', 'feat/add-default-env', '-Mode', $mode, '-Verify', 'ok', '-Review', '低风险自验')
            Check "B1 ignored local file conflict ($envFile / $mode) aborts and preserves content" (
                $r.Code -eq 2 -and $r.Text -match '被忽略文件冲突' -and $r.Text -match 'local\.env' -and
                (G rev-parse HEAD) -eq $beforeB1 -and
                (Get-Content -LiteralPath (Join-Path $repo $envFile) -Raw) -eq "SECRET_LOCAL=keep-me`n")
        }
        $null = G worktree remove $wtIgnore
        $null = G branch -D 'feat/add-default-env'
        Remove-Item -LiteralPath (Join-Path $repo $envFile) -Force
    }

    # 6. B2 回归：分支与标签同名时，实际合并按已校验的完整提交号执行，真正合入主干且不误报成功
    foreach ($case in @(
        @{ Branch = 'release'; Mode = 'no-ff'; File = 'rel-noff.txt'; Deleted = $false },
        @{ Branch = 'feat/tag-clash'; Mode = 'ff-only'; File = 'rel-ff.txt'; Deleted = $true }
    )) {
        $wtTag = Join-Path $t3Base ("t3-tag-" + ($case.Branch -replace '/', '-'))
        $null = G worktree add -q -b $case.Branch $wtTag
        Put $wtTag $case.File "content-$($case.Mode)`n"
        $null = git -C $wtTag add $case.File
        $null = git -C $wtTag -c user.name=t -c user.email=t@t commit -qm "commit $($case.Branch)"
        $candSha = (git -C $wtTag rev-parse HEAD).Trim()
        # 在主干旧提交上建立与分支同名的 tag
        $null = G tag $case.Branch main
        $r = Run @('-Branch', $case.Branch, '-Mode', $case.Mode, '-Verify', 'ok', '-Review', '低风险自验')
        $null = git -C $repo merge-base --is-ancestor $candSha main 2>$null
        $inMain = ($LASTEXITCODE -eq 0)
        Check "B2 branch-tag name clash ($($case.Branch) / $($case.Mode)) truly merges candidate commit" (
            $r.Code -eq 0 -and $inMain -and (Test-Path -LiteralPath (Join-Path $repo $case.File)) -and
            -not (Test-Path -LiteralPath $wtTag) -and ($case.Deleted -eq (-not (HasBranch $case.Branch))))
        $null = G tag -d $case.Branch
        if (HasBranch $case.Branch) { $null = G branch -d $case.Branch }
    }

    # 7. B3 回归：仓库配置 branch.main.mergeOptions --no-commit 时仍显式完成提交且经合并后硬校验
    $null = G config branch.main.mergeOptions '--no-commit'
    try {
        $wtNoCommit = Join-Path $t3Base 't3-nocommit-noff'
        $null = G worktree add -q -b 'feat/no-commit-noff' $wtNoCommit
        Put $wtNoCommit 'nc1.txt' "nc1`n"
        $null = git -C $wtNoCommit add 'nc1.txt'
        $null = git -C $wtNoCommit -c user.name=t -c user.email=t@t commit -qm 'nc1'
        $ncSha = (git -C $wtNoCommit rev-parse HEAD).Trim()
        $r = Run @('-Branch', 'feat/no-commit-noff', '-Mode', 'no-ff', '-Verify', 'ok', '-Review', '低风险自验')
        $null = git -C $repo merge-base --is-ancestor $ncSha main 2>$null
        $ncInMain = ($LASTEXITCODE -eq 0)
        $ncParents = @((G rev-list --parents -n 1 HEAD) -split ' ')
        Check 'B3 branch.main.mergeOptions --no-commit still completes real no-ff merge commit' (
            $r.Code -eq 0 -and $ncInMain -and $ncParents.Count -eq 3 -and
            -not (Test-Path -LiteralPath (Join-Path $repo '.git/MERGE_HEAD')) -and
            (Test-Path -LiteralPath (Join-Path $repo 'nc1.txt')) -and
            -not (Test-Path -LiteralPath $wtNoCommit) -and -not (HasBranch 'feat/no-commit-noff'))

        $wtNoCommitFf = Join-Path $t3Base 't3-nocommit-ff'
        $null = G worktree add -q -b 'feat/no-commit-ff' $wtNoCommitFf
        Put $wtNoCommitFf 'nc2.txt' "nc2`n"
        $null = git -C $wtNoCommitFf add 'nc2.txt'
        $null = git -C $wtNoCommitFf -c user.name=t -c user.email=t@t commit -qm 'nc2'
        $nc2Sha = (git -C $wtNoCommitFf rev-parse HEAD).Trim()
        $r = Run @('-Branch', 'feat/no-commit-ff', '-Mode', 'ff-only', '-Verify', 'ok', '-Review', '低风险自验')
        Check 'B3 branch.main.mergeOptions --no-commit still completes real ff-only merge' (
            $r.Code -eq 0 -and (G rev-parse HEAD) -eq $nc2Sha -and
            -not (Test-Path -LiteralPath (Join-Path $repo '.git/MERGE_HEAD')) -and
            -not (Test-Path -LiteralPath $wtNoCommitFf) -and -not (HasBranch 'feat/no-commit-ff'))
    } finally {
        $null = G config --unset branch.main.mergeOptions
    }

    # 8. 路径冲突防覆盖扩展回归：新增/重命名撞未跟踪文件、未跟踪文件阻挡父路径、本地目录阻挡文件、D/F 目录变文件、F/D 文件变目录、仅大小写重命名
    # 8a. 新增路径与主工作区未跟踪文件撞车 -> 拦截且原文件完好
    Put $repo 'untracked-clash.txt' "KEEP_UNTRACKED_ADD`n"
    $wtClashAdd = Join-Path $t3Base 't3-clash-add'
    $null = G worktree add -q -b 'feat/clash-add' $wtClashAdd
    Put $wtClashAdd 'untracked-clash.txt' "OVERWRITE_ATTEMPT`n"
    $null = git -C $wtClashAdd add 'untracked-clash.txt'
    $null = git -C $wtClashAdd -c user.name=t -c user.email=t@t commit -qm 'add clashing untracked file'
    $before8a = (G rev-parse HEAD)
    $r = Run @('-Branch', 'feat/clash-add', '-Verify', 'ok', '-Review', '低风险自验')
    Check 'untracked file add conflict aborts and preserves content' (
        $r.Code -eq 2 -and $r.Text -match '冲突' -and $r.Text -match 'untracked-clash\.txt' -and
        (G rev-parse HEAD) -eq $before8a -and
        (Get-Content -LiteralPath (Join-Path $repo 'untracked-clash.txt') -Raw) -eq "KEEP_UNTRACKED_ADD`n")
    $null = G worktree remove $wtClashAdd
    $null = G branch -D 'feat/clash-add'
    Remove-Item -LiteralPath (Join-Path $repo 'untracked-clash.txt') -Force

    # 8b. 重命名（git mv）目标路径与主工作区未跟踪文件撞车 -> 拦截且原文件完好
    Put $repo 'rename-src.txt' "rename-source-content`n"
    $null = G add 'rename-src.txt'
    $null = G commit -qm 'add rename source'
    Put $repo 'rename-dst.txt' "KEEP_UNTRACKED_RENAME`n"
    $wtClashRen = Join-Path $t3Base 't3-clash-rename'
    $null = G worktree add -q -b 'feat/clash-rename' $wtClashRen
    $null = git -C $wtClashRen mv 'rename-src.txt' 'rename-dst.txt'
    $null = git -C $wtClashRen -c user.name=t -c user.email=t@t commit -qm 'rename onto untracked target'
    $before8b = (G rev-parse HEAD)
    foreach ($mode in 'no-ff', 'ff-only') {
        $r = Run @('-Branch', 'feat/clash-rename', '-Mode', $mode, '-Verify', 'ok', '-Review', '低风险自验')
        Check "rename target untracked conflict ($mode) aborts and preserves content" (
            $r.Code -eq 2 -and $r.Text -match '冲突' -and $r.Text -match 'rename-dst\.txt' -and
            (G rev-parse HEAD) -eq $before8b -and
            (Get-Content -LiteralPath (Join-Path $repo 'rename-dst.txt') -Raw) -eq "KEEP_UNTRACKED_RENAME`n")
    }
    $null = G worktree remove $wtClashRen
    $null = G branch -D 'feat/clash-rename'
    Remove-Item -LiteralPath (Join-Path $repo 'rename-dst.txt') -Force

    # 8c. 未跟踪文件阻挡新增/重命名子路径父目录，以及本地未跟踪目录阻挡新增文件 -> 均拦截且原样保留
    Put $repo 'parent-blocker' "KEEP_PARENT_FILE`n"
    Put $repo 'dir-blocker/inside.txt' "KEEP_LOCAL_DIR_FILE`n"
    $wtStructClash = Join-Path $t3Base 't3-struct-clash'
    $null = G worktree add -q -b 'feat/struct-clash' $wtStructClash
    Put $wtStructClash 'parent-blocker/child.txt' "child`n"
    Put $wtStructClash 'dir-blocker' "file-replacing-dir`n"
    $null = git -C $wtStructClash add 'parent-blocker/child.txt' 'dir-blocker'
    $null = git -C $wtStructClash -c user.name=t -c user.email=t@t commit -qm 'add paths clashing with local file and dir'
    $before8c = (G rev-parse HEAD)
    $r = Run @('-Branch', 'feat/struct-clash', '-Verify', 'ok', '-Review', '低风险自验')
    Check 'untracked file blocking parent dir and local dir blocking file both abort cleanly' (
        $r.Code -eq 2 -and $r.Text -match 'parent-blocker' -and $r.Text -match 'dir-blocker' -and
        (G rev-parse HEAD) -eq $before8c -and
        (Get-Content -LiteralPath (Join-Path $repo 'parent-blocker') -Raw) -eq "KEEP_PARENT_FILE`n" -and
        (Get-Content -LiteralPath (Join-Path $repo 'dir-blocker/inside.txt') -Raw) -eq "KEEP_LOCAL_DIR_FILE`n")
    $null = G worktree remove $wtStructClash
    $null = G branch -D 'feat/struct-clash'
    Remove-Item -LiteralPath (Join-Path $repo 'parent-blocker') -Force
    Remove-Item -LiteralPath (Join-Path $repo 'dir-blocker') -Recurse -Force

    # 8d. 目录变文件（D/F）：目录含未跟踪或被忽略文件时均拦截，清理后合法目录变文件正常合并
    Put $repo 'df-box/old.txt' "old-tracked`n"
    $null = G add 'df-box/old.txt'
    $null = G commit -qm 'add tracked dir df-box'
    $wtDf = Join-Path $t3Base 't3-df'
    $null = G worktree add -q -b 'feat/dir-to-file' $wtDf
    $null = git -C $wtDf rm -q 'df-box/old.txt'
    Put $wtDf 'df-box' "now-a-file`n"
    $null = git -C $wtDf add 'df-box'
    $null = git -C $wtDf -c user.name=t -c user.email=t@t commit -qm 'replace tracked dir df-box with file'
    Put $repo 'df-box/local-note.txt' "KEEP_DF_LOCAL`n"
    $before8d = (G rev-parse HEAD)
    $r = Run @('-Branch', 'feat/dir-to-file', '-Verify', 'ok', '-Review', '低风险自验')
    Check 'dir-to-file replacement blocked when dir contains untracked file' (
        $r.Code -eq 2 -and $r.Text -match 'df-box/local-note\.txt' -and
        (G rev-parse HEAD) -eq $before8d -and
        (Get-Content -LiteralPath (Join-Path $repo 'df-box/local-note.txt') -Raw) -eq "KEEP_DF_LOCAL`n")
    Remove-Item -LiteralPath (Join-Path $repo 'df-box/local-note.txt') -Force
    Put $repo 'df-box/secret.env' "KEEP_DF_IGNORED`n"
    $r = Run @('-Branch', 'feat/dir-to-file', '-Verify', 'ok', '-Review', '低风险自验')
    Check 'dir-to-file replacement blocked when dir contains ignored file' (
        $r.Code -eq 2 -and $r.Text -match 'df-box/secret\.env' -and
        (G rev-parse HEAD) -eq $before8d -and
        (Get-Content -LiteralPath (Join-Path $repo 'df-box/secret.env') -Raw) -eq "KEEP_DF_IGNORED`n")
    Remove-Item -LiteralPath (Join-Path $repo 'df-box/secret.env') -Force
    $r = Run @('-Branch', 'feat/dir-to-file', '-Verify', 'ok', '-Review', '低风险自验')
    Check 'clean dir-to-file replacement succeeds without false block' (
        $r.Code -eq 0 -and (Test-Path -LiteralPath (Join-Path $repo 'df-box') -PathType Leaf) -and
        ((Get-Content -LiteralPath (Join-Path $repo 'df-box') -Raw).Trim() -eq 'now-a-file') -and
        -not (Test-Path -LiteralPath $wtDf) -and -not (HasBranch 'feat/dir-to-file'))

    # 8e. 文件变目录（F/D）与仅大小写重命名（Windows）：合法重构不被误拦
    Put $repo 'fd-item' "old-file`n"
    Put $repo 'casefile.txt' "case-content`n"
    $null = G add 'fd-item' 'casefile.txt'
    $null = G commit -qm 'add fd-item and casefile'
    $wtFdCase = Join-Path $t3Base 't3-fd-case'
    $null = G worktree add -q -b 'feat/fd-and-case-rename' $wtFdCase
    $null = git -C $wtFdCase rm -q 'fd-item'
    Put $wtFdCase 'fd-item/child.txt' "child-in-dir`n"
    $null = git -C $wtFdCase add 'fd-item/child.txt'
    $null = git -C $wtFdCase mv 'casefile.txt' 'CaseFile.txt'
    $null = git -C $wtFdCase -c user.name=t -c user.email=t@t commit -qm 'file-to-dir and case-only rename'
    $r = Run @('-Branch', 'feat/fd-and-case-rename', '-Verify', 'ok', '-Review', '低风险自验')
    Check 'clean file-to-dir and case-only rename succeed without false block' (
        $r.Code -eq 0 -and (Test-Path -LiteralPath (Join-Path $repo 'fd-item/child.txt') -PathType Leaf) -and
        ((G ls-files 'CaseFile.txt') -join '') -ceq 'CaseFile.txt' -and
        -not (Test-Path -LiteralPath $wtFdCase) -and -not (HasBranch 'feat/fd-and-case-rename'))

    # 8f. P1-1 回归：Unicode 大小写折叠在 Windows 上实际共存的不同文件名（µm/μm、σ/ς）重命名撞上本地被忽略文件时必须拦截
    foreach ($pair in @(
        @{ Src = ([char]0x00B5) + 'm.env'; Dst = ([char]0x03BC) + 'm.env'; Tag = 'micro-mu' },
        @{ Src = ([char]0x03C3) + '.env'; Dst = ([char]0x03C2) + '.env'; Tag = 'sigma-final' }
    )) {
        Put $repo $pair.Src "source`n"
        $null = G add -f -- $pair.Src
        $null = G commit -qm "add $($pair.Tag) source"
        Put $repo $pair.Dst "LOCAL-KEEP-$($pair.Tag)`n"
        $wtUni = Join-Path $t3Base ("t3-uni-" + $pair.Tag)
        $null = G worktree add -q -b ("feat/uni-" + $pair.Tag) $wtUni
        $null = git -C $wtUni mv -- $pair.Src $pair.Dst
        $null = git -C $wtUni -c user.name=t -c user.email=t@t commit -qm "rename $($pair.Tag)"
        $beforeUni = (G rev-parse HEAD)
        foreach ($mode in 'no-ff', 'ff-only') {
            $r = Run @('-Branch', ("feat/uni-" + $pair.Tag), '-Mode', $mode, '-Verify', 'ok', '-Review', '低风险自验')
            Check "P1-1 distinct Unicode filename conflict ($($pair.Tag) / $mode) aborts and preserves content" (
                $r.Code -eq 2 -and $r.Text -match '冲突' -and
                (G rev-parse HEAD) -eq $beforeUni -and
                (Get-Content -LiteralPath (Join-Path $repo $pair.Dst) -Raw) -eq "LOCAL-KEEP-$($pair.Tag)`n")
        }
        $null = G worktree remove $wtUni
        $null = G branch -D ("feat/uni-" + $pair.Tag)
        Remove-Item -LiteralPath (Join-Path $repo $pair.Dst) -Force
    }

    # 8g. P1-1 目录版：Unicode 大小写折叠共存的目录名（µdir vs μdir）替换为文件时必须拦截
    $uDirSrc = ([char]0x00B5) + 'dir'
    $uDirDst = ([char]0x03BC) + 'dir'
    Put $repo "$uDirSrc/old.txt" "old-udir`n"
    $null = G add -- "$uDirSrc/old.txt"
    $null = G commit -qm 'add unicode source dir'
    Put $repo "$uDirDst/keep.txt" "KEEP-UDIR-LOCAL`n"
    $wtUniDir = Join-Path $t3Base 't3-uni-dir'
    $null = G worktree add -q -b 'feat/uni-dir' $wtUniDir
    $null = git -C $wtUniDir rm -q -- "$uDirSrc/old.txt"
    Put $wtUniDir $uDirDst "replace-udir`n"
    $null = git -C $wtUniDir add -- $uDirDst
    $null = git -C $wtUniDir -c user.name=t -c user.email=t@t commit -qm 'replace onto distinct unicode dir'
    $beforeUniDir = (G rev-parse HEAD)
    $r = Run @('-Branch', 'feat/uni-dir', '-Verify', 'ok', '-Review', '低风险自验')
    Check 'P1-1 distinct Unicode dir conflict aborts and preserves local dir content' (
        $r.Code -eq 2 -and $r.Text -match '冲突' -and
        (G rev-parse HEAD) -eq $beforeUniDir -and
        (Get-Content -LiteralPath (Join-Path $repo "$uDirDst/keep.txt") -Raw) -eq "KEEP-UDIR-LOCAL`n")
    $null = G worktree remove $wtUniDir
    $null = G branch -D 'feat/uni-dir'
    Remove-Item -LiteralPath (Join-Path $repo $uDirDst) -Recurse -Force

    # 8h. P1-2 回归：含 DEL 控制字符（0x7F）等会被 Git 转义的合法 Windows 文件名撞上本地被忽略文件时必须拦截
    $delName = "样例$([char]127).env"
    Put $repo 'del-src.txt' "source`n"
    $null = G add 'del-src.txt'
    $null = G commit -qm 'add del rename source'
    Put $repo $delName "LOCAL-KEEP-DEL`n"
    $wtDel = Join-Path $t3Base 't3-del-char'
    $null = G worktree add -q -b 'feat/del-char-rename' $wtDel
    $null = git -C $wtDel mv -- 'del-src.txt' $delName
    $null = git -C $wtDel -c user.name=t -c user.email=t@t commit -qm 'rename to 0x7F filename'
    $beforeDel = (G rev-parse HEAD)
    foreach ($mode in 'no-ff', 'ff-only') {
        $r = Run @('-Branch', 'feat/del-char-rename', '-Mode', $mode, '-Verify', 'ok', '-Review', '低风险自验')
        Check "P1-2 Git-escaped 0x7F filename conflict ($mode) aborts and preserves content" (
            $r.Code -eq 2 -and $r.Text -match '冲突' -and
            (G rev-parse HEAD) -eq $beforeDel -and
            (Get-Content -LiteralPath (Join-Path $repo $delName) -Raw) -eq "LOCAL-KEEP-DEL`n")
    }
    $null = G worktree remove $wtDel
    $null = G branch -D 'feat/del-char-rename'
    Remove-Item -LiteralPath (Join-Path $repo $delName) -Force
} finally {
    if ($Keep) { "kept: $root" } else {
        Get-ChildItem -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object { try { $_.Attributes = 'Normal' } catch {} }
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    }
}
if ($fail) { "$fail failed"; exit 1 }
'all passed'
exit 0
