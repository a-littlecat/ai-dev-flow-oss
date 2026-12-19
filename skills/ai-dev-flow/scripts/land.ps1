[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory)][string]$Branch,
    [string]$Trunk,
    [string]$Repo = '.',
    [ValidateSet('no-ff', 'ff-only')][string]$Mode = 'no-ff',
    [string]$Title,
    [string]$Verify,
    [string]$Review,
    [switch]$NoCleanup,
    [switch]$DryRun
)
# 统一合并收口入口：一次完成主干/工作区校验、基线与 diff 校验、合并（写入验证与审查摘要）、调用 cleanup.ps1 清场。
#   pwsh -NoProfile -File <skill>/scripts/land.ps1 -Branch <分支> -Verify '<验证摘要>' -Review '<自验或审查摘要>' [-Mode no-ff|ff-only] [-Title '<标题>'] [-Trunk main] [-Repo <目录>] [-NoCleanup] [-DryRun]
# 退出码：0 合并与清理成功（或 DryRun 通过）；1 合并或清理失败；2 参数或前置校验不通过（未改动仓库）。
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

function Fail([string]$Message, [int]$Code = 2) {
    [Console]::Error.WriteLine("land.ps1: $Message")
    exit $Code
}
function Norm([string]$Path) { [IO.Path]::GetFullPath($Path).TrimEnd('\', '/') }
function Quote-Ps([string]$Value) { "'" + ($Value -replace "'", "''") + "'" }
function Test-Inside([string]$Child, [string]$Parent) {
    $Child -eq $Parent -or
        $Child.StartsWith("$Parent\", [StringComparison]::OrdinalIgnoreCase) -or
        $Child.StartsWith("$Parent/", [StringComparison]::OrdinalIgnoreCase)
}
function Git-Out([string]$Dir, [string[]]$GitArgs, [switch]$NoLock) {
    $prev = $env:GIT_OPTIONAL_LOCKS
    if ($NoLock) { $env:GIT_OPTIONAL_LOCKS = '0' }
    try {
        $out = @(git -C $Dir -c core.quotePath=false @GitArgs 2>&1 | ForEach-Object { "$_" })
        [pscustomobject]@{ Out = $out; Code = $LASTEXITCODE }
    } finally {
        if ($NoLock) {
            if ($null -eq $prev) { Remove-Item Env:GIT_OPTIONAL_LOCKS -ErrorAction SilentlyContinue }
            else { $env:GIT_OPTIONAL_LOCKS = $prev }
        }
    }
}
function Git-RawStdout([string]$Dir, [string[]]$GitArgs, [switch]$NoLock) {
    $psi = [Diagnostics.ProcessStartInfo]::new('git')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    if ($NoLock) { $psi.Environment['GIT_OPTIONAL_LOCKS'] = '0' }
    foreach ($a in @('-C', $Dir) + $GitArgs) { [void]$psi.ArgumentList.Add($a) }
    $proc = [Diagnostics.Process]::Start($psi)
    try {
        $errTask = $proc.StandardError.ReadToEndAsync()
        $stdout = $proc.StandardOutput.ReadToEnd()
        $proc.WaitForExit()
        $stderr = $errTask.GetAwaiter().GetResult()
        [pscustomobject]@{ Stdout = $stdout; Stderr = $stderr; Code = $proc.ExitCode }
    } finally {
        $proc.Dispose()
    }
}
function Get-FsItem([string]$Path) {
    try { Get-Item -LiteralPath $Path -Force -ErrorAction Stop } catch { $null }
}
function Get-RealPath([string]$BaseDir, [string]$RelPath) {
    $cur = [IO.Path]::GetFullPath($BaseDir).TrimEnd('\', '/')
    $segs = @($RelPath -split '/')
    for ($i = 0; $i -lt $segs.Count; $i++) {
        $seg = $segs[$i]
        if ($seg.Length -eq 0) { continue }
        if ($seg.IndexOfAny([char[]]@('*', '?')) -ge 0) { return $null }
        try {
            $di = [IO.DirectoryInfo]::new($cur)
            if (-not $di.Exists) { return $null }
            $foundItems = @($di.GetFileSystemInfos($seg))
        } catch {
            return $null
        }
        $picked = $null
        if ($foundItems.Count -eq 1) {
            $picked = $foundItems[0]
        } elseif ($foundItems.Count -gt 1) {
            $exact = @($foundItems | Where-Object { $_.Name -ceq $seg })
            if ($exact.Count -eq 1) { $picked = $exact[0] }
        }
        if ($null -eq $picked) { return $null }
        if ($i -lt $segs.Count - 1 -and -not ($picked -is [IO.DirectoryInfo])) { return $null }
        $cur = [IO.Path]::Combine($cur, $picked.Name)
    }
    $cur
}
function Find-DirConflictEntries(
    [string]$RootRealDir,
    [string]$RelDir,
    [Collections.Generic.HashSet[string]]$DeletedRealFiles,
    [Collections.Generic.HashSet[string]]$DeletedRealDirs,
    [int]$Limit = 10
) {
    $found = [Collections.Generic.List[string]]::new()
    $stack = [Collections.Generic.Stack[object]]::new()
    $stack.Push([pscustomobject]@{ Real = $RootRealDir; Rel = $RelDir })
    while ($stack.Count -gt 0 -and $found.Count -lt $Limit) {
        $cur = $stack.Pop()
        try {
            $children = @(Get-ChildItem -LiteralPath $cur.Real -Force -ErrorAction Stop)
        } catch {
            $found.Add("$($cur.Rel)（无法核验目录内容，阻挡替换为文件 $RelDir）")
            continue
        }
        foreach ($child in $children) {
            if ($found.Count -ge $Limit) { break }
            $childReal = [IO.Path]::Combine($cur.Real, $child.Name)
            $childRel = "$($cur.Rel)/$($child.Name)"
            $isReparse = [bool]($child.Attributes -band [IO.FileAttributes]::ReparsePoint)
            if ($isReparse) {
                if (-not $DeletedRealFiles.Contains($childReal)) {
                    $found.Add("$childRel（位于待替换为文件的目录 $RelDir 下）")
                }
            } elseif ($child.PSIsContainer) {
                if ($DeletedRealDirs.Contains($childReal)) {
                    $stack.Push([pscustomobject]@{ Real = $childReal; Rel = $childRel })
                } else {
                    $found.Add("$childRel（阻挡目录替换为文件 $RelDir）")
                }
            } else {
                if (-not $DeletedRealFiles.Contains($childReal)) {
                    $found.Add("$childRel（位于待替换为文件的目录 $RelDir 下）")
                }
            }
        }
    }
    $found.ToArray()
}
function Read-Trees([string]$Dir) {
    $trees = [Collections.Generic.List[object]]::new()
    foreach ($line in (Git-Out $Dir @('worktree', 'list', '--porcelain') -NoLock).Out) {
        if ($line -like 'worktree *') {
            $trees.Add([pscustomobject]@{ Path = $line.Substring(9); Head = $null; Branch = $null; Locked = $false; Prunable = $false })
        } elseif ($line -like 'HEAD *') {
            $trees[-1].Head = $line.Substring(5)
        } elseif ($line -like 'branch refs/heads/*') {
            $trees[-1].Branch = $line.Substring(18)
        } elseif ($line -like 'locked*') {
            $trees[-1].Locked = $true
        } elseif ($line -like 'prunable*') {
            $trees[-1].Prunable = $true
        }
    }
    $trees
}

if ([string]::IsNullOrWhiteSpace($Branch)) { Fail '需要 -Branch <待合并分支>' }
if ([string]::IsNullOrWhiteSpace($Verify)) { Fail '必须提供 -Verify <验证摘要>（例如：跑了什么命令及结果）' }
if ([string]::IsNullOrWhiteSpace($Review)) { Fail '必须提供 -Review <审查或自验摘要>（例如：低风险自验 / 独立审查：模型 档位，1 轮 Pass @head）' }

$Branch = $Branch.Trim()
$Verify = ($Verify -replace '\s+', ' ').Trim()
$Review = ($Review -replace '\s+', ' ').Trim()

$top = Git-Out $Repo @('rev-parse', '--show-toplevel') -NoLock
if ($top.Code -or -not $top.Out) { Fail "不是 Git 仓库：$Repo" }
$repoTop = Norm $top.Out[0]

$trees = @(Read-Trees $repoTop)
if (-not $trees.Count) { Fail "无法读取仓库 worktree 列表：$repoTop" }
$main = $trees[0]
$mainPath = Norm $main.Path
$here = Norm (Get-Location).Path

# 确定主干分支名（与 cleanup.ps1 保持一致）
$originHead = @((Git-Out $mainPath @('symbolic-ref', '--quiet', '--short', 'refs/remotes/origin/HEAD') -NoLock).Out) -replace '^origin/', ''
if (-not $Trunk) {
    $named = @('main', 'master' | Where-Object {
        $null = Git-Out $mainPath @('show-ref', '--verify', '--quiet', "refs/heads/$_") -NoLock
        $LASTEXITCODE -eq 0
    })
    $Trunk = if ($originHead) { $originHead[0] } elseif ($named.Count -eq 1) { $named[0] } elseif ($named -contains $main.Branch) { $main.Branch }
    if (-not $Trunk) { Fail '判断不了主干分支，请用 -Trunk 明确指定' }
}
$Trunk = $Trunk.Trim()
if ($Branch -ceq $Trunk) { Fail "待合并分支不能是主干本身：$Trunk" }

$trunkRef = Git-Out $mainPath @('rev-parse', '--verify', '--quiet', "refs/heads/$Trunk") -NoLock
if ($trunkRef.Code -or -not $trunkRef.Out) { Fail "找不到主干分支：$Trunk" }
$trunkSha = $trunkRef.Out[0].Trim()

$branchRef = Git-Out $mainPath @('rev-parse', '--verify', '--quiet', "refs/heads/$Branch") -NoLock
if ($branchRef.Code -or -not $branchRef.Out) { Fail "找不到待合并分支：$Branch" }
$branchSha = $branchRef.Out[0].Trim()

# 防在待合并的隔离 worktree 里运行导致合并后无法删除脚下目录
$branchWorktree = @($trees | Select-Object -Skip 1 | Where-Object { -not $_.Prunable -and $_.Branch -ceq $Branch }) | Select-Object -First 1
if ($branchWorktree) {
    $bwPath = Norm $branchWorktree.Path
    if ((Test-Inside $here $bwPath) -or (Test-Inside $repoTop $bwPath)) {
        Fail "当前位于待合并分支的隔离 worktree（$bwPath），请先切回主工作区再执行：`n  Set-Location $(Quote-Ps $mainPath)"
    }
}

# ① 校验主工作区检出在主干且工作区干净，且没有进行中的 merge/rebase
$mainGitDirOut = Git-Out $mainPath @('rev-parse', '--absolute-git-dir') -NoLock
if ($mainGitDirOut.Code -or -not $mainGitDirOut.Out) { Fail "无法读取主工作区 Git 目录：$mainPath" }
$mainGitDir = $mainGitDirOut.Out[0].Trim()
foreach ($marker in 'MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'rebase-merge', 'rebase-apply') {
    if (Test-Path -LiteralPath (Join-Path $mainGitDir $marker)) {
        Fail "主工作区存在未完成的 Git 操作（$marker），请先处理完毕再合并：$mainPath"
    }
}

$mainStatus = Git-Out $mainPath @('status', '--porcelain', '--untracked-files=no') -NoLock
if ($mainStatus.Code) { Fail "无法读取主工作区状态：$mainPath" }
$mainDirty = @($mainStatus.Out | Where-Object { $_ })

if ($main.Branch -cne $Trunk) {
    $cur = if ($main.Branch) { "分支 $($main.Branch)" } else { '分离头 HEAD' }
    $dirtyNote = if ($mainDirty.Count) { "（主工作区还有 $($mainDirty.Count) 处已跟踪文件的未提交改动，请先提交或清理再切回）" } else { '' }
    Fail "主工作区当前在 $cur，不在主干 $Trunk 上$dirtyNote。请先切回主干：`n  git -C $(Quote-Ps $mainPath) switch $Trunk"
}
if ($mainDirty.Count) {
    $sample = ($mainDirty | Select-Object -First 5) -join "`n  "
    Fail "主工作区不干净（$($mainDirty.Count) 处已跟踪文件的未提交改动），禁止合并：`n  $sample"
}

# ② 校验待合分支已基于主干、有新提交、对应 worktree 干净且 diff --check 通过
$anc = Git-Out $mainPath @('merge-base', '--is-ancestor', $trunkSha, $branchSha) -NoLock
if ($anc.Code) {
    $rebaseHint = if ($branchWorktree) { "git -C $(Quote-Ps (Norm $branchWorktree.Path)) rebase $Trunk" } else { "git -C $(Quote-Ps $mainPath) rebase $Trunk $Branch" }
    Fail "分支 $Branch 未基于最新主干 $Trunk（$($trunkSha.Substring(0, 7))）。请先 rebase 并确认测试通过后再合并：`n  $rebaseHint"
}
if ($branchSha -ceq $trunkSha) {
    Fail "分支 $Branch 与主干 $Trunk 在同一提交（$($trunkSha.Substring(0, 7))），没有新提交可合并"
}
if ($branchWorktree) {
    $bwPath = Norm $branchWorktree.Path
    $bwStatus = Git-Out $bwPath @('status', '--porcelain', '--untracked-files=normal') -NoLock
    if ($bwStatus.Code) { Fail "无法读取分支 worktree 状态：$bwPath" }
    $bwDirty = @($bwStatus.Out | Where-Object { $_ })
    if ($bwDirty.Count) {
        $sample = ($bwDirty | Select-Object -First 5) -join "`n  "
        Fail "待合并分支的 worktree 不干净（$bwPath，$($bwDirty.Count) 处未提交改动或未跟踪文件），请先提交或清理：`n  $sample"
    }
}

$diffCheck = Git-Out $mainPath @('diff', '--check', "$trunkSha..$branchSha") -NoLock
if ($diffCheck.Code) {
    $issues = ($diffCheck.Out | Select-Object -First 20) -join "`n  "
    Fail "git diff --check 未通过，请先修复空白或冲突标记：`n  $issues"
}

# 防止候选分支新增、重命名或类型变化等目标路径在合并时覆盖或撞上主工作区未跟踪/被忽略文件与目录（B1）；
# 使用 diff-tree -z 读取原始无转义路径，并通过磁盘精确规范路径（Ordinal）判定同一对象，避免 Unicode 大小写折叠或 Git 引号转义导致的漏检
$diffTreeOut = Git-RawStdout $mainPath @('diff-tree', '-r', '--no-commit-id', '--no-renames', '--raw', '--no-abbrev', '-z', $trunkSha, $branchSha) -NoLock
if ($diffTreeOut.Code) { Fail "无法读取待合并分支变更路径列表：$($diffTreeOut.Stderr.Trim())" }
$deletedRealFiles = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$deletedRealDirs = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$targetEntries = [Collections.Generic.List[object]]::new()
$tokens = $diffTreeOut.Stdout -split "`0"
for ($ti = 0; $ti -lt $tokens.Length; ) {
    $meta = $tokens[$ti]
    if ($meta.Length -eq 0) { $ti++; continue }
    if ($meta -notmatch '^:([0-7]{6}) ([0-7]{6}) [0-9a-f]+ [0-9a-f]+ ([A-Z])[0-9]*$') {
        Fail "无法解析待合并分支变更列表头：$meta"
    }
    $oldMode = $Matches[1]
    $newMode = $Matches[2]
    $status = $Matches[3]
    if ($status -ceq 'R' -or $status -ceq 'C') {
        Fail "待合并分支变更列表包含未预期状态（$status）：$meta"
    }
    if ($ti + 1 -ge $tokens.Length) {
        Fail "待合并分支变更列表被截断：$meta"
    }
    $rel = $tokens[$ti + 1]
    $ti += 2
    if ($rel.Length -eq 0) { continue }
    if ([IO.Path]::IsPathRooted($rel) -or $rel.StartsWith('/') -or $rel.StartsWith('\')) {
        Fail "待合并分支变更列表包含异常绝对路径：$rel"
    }
    if ($status -ceq 'D') {
        $realDel = Get-RealPath $mainPath $rel
        if ($null -ne $realDel) { $null = $deletedRealFiles.Add($realDel) }
        $dParts = $rel -split '/'
        for ($i = 0; $i -lt $dParts.Count - 1; $i++) {
            $realDir = Get-RealPath $mainPath ($dParts[0..$i] -join '/')
            if ($null -ne $realDir) { $null = $deletedRealDirs.Add($realDir) }
        }
    } elseif ($status -ceq 'A' -or $status -ceq 'T') {
        $targetEntries.Add([pscustomobject]@{ OldMode = $oldMode; NewMode = $newMode; Status = $status; Path = $rel })
    } elseif ($status -cne 'M') {
        Fail "待合并分支变更列表包含未预期状态（$status）：$rel"
    }
}
$conflicts = [Collections.Generic.List[string]]::new()
$seenConflict = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($entry in $targetEntries) {
    $rel = $entry.Path
    $full = [IO.Path]::Combine($mainPath, ($rel -replace '/', '\'))
    $item = Get-FsItem $full
    if ($entry.Status -ceq 'A') {
        if ($null -ne $item) {
            $realFull = Get-RealPath $mainPath $rel
            $isReparse = [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
            if ($item.PSIsContainer) {
                if ($isReparse -or $null -eq $realFull -or -not $deletedRealDirs.Contains($realFull)) {
                    if ($seenConflict.Add($rel)) { $conflicts.Add("$rel（本地目录阻挡目标路径 $rel）") }
                } else {
                    foreach ($dirConflict in (Find-DirConflictEntries -RootRealDir $realFull -RelDir $rel -DeletedRealFiles $deletedRealFiles -DeletedRealDirs $deletedRealDirs)) {
                        if ($seenConflict.Add($dirConflict)) { $conflicts.Add($dirConflict) }
                    }
                }
            } elseif ($null -eq $realFull -or -not $deletedRealFiles.Contains($realFull)) {
                if ($seenConflict.Add($rel)) { $conflicts.Add($rel) }
            }
        }
        $parts = $rel -split '/'
        for ($i = 0; $i -lt $parts.Count - 1; $i++) {
            $ancestorRel = ($parts[0..$i] -join '/')
            $ancestorFull = [IO.Path]::Combine($mainPath, ($ancestorRel -replace '/', '\'))
            $ancestorItem = Get-FsItem $ancestorFull
            if ($null -eq $ancestorItem) { continue }
            if (-not $ancestorItem.PSIsContainer) {
                $realAncestor = Get-RealPath $mainPath $ancestorRel
                if ($null -eq $realAncestor -or -not $deletedRealFiles.Contains($realAncestor)) {
                    if ($seenConflict.Add($ancestorRel)) { $conflicts.Add("$ancestorRel（阻挡目标路径 $rel）") }
                }
            } elseif ($ancestorItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                $inTrunk = Git-Out $mainPath @('ls-tree', '-d', $trunkSha, '--', $ancestorRel) -NoLock
                if ($inTrunk.Code -or -not @($inTrunk.Out | Where-Object { $_ }).Count) {
                    if ($seenConflict.Add($ancestorRel)) { $conflicts.Add("$ancestorRel（本地符号链接/目录联接阻挡目标路径 $rel）") }
                }
            }
        }
    } elseif ($entry.Status -ceq 'T' -and $entry.OldMode -ceq '160000' -and $entry.NewMode -cne '160000') {
        if ($null -ne $item -and $item.PSIsContainer) {
            $hasLocalContent = [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
            if (-not $hasLocalContent) {
                try {
                    $hasLocalContent = @(Get-ChildItem -LiteralPath $full -Force -ErrorAction Stop | Select-Object -First 1).Count -gt 0
                } catch {
                    $hasLocalContent = $true
                }
            }
            if ($hasLocalContent) {
                if ($seenConflict.Add($rel)) { $conflicts.Add("$rel（目录内含本地内容，阻挡类型变更为文件）") }
            }
        }
    }
}
if ($conflicts.Count) {
    $sample = ($conflicts | Select-Object -First 10) -join "`n  "
    Fail "待合并分支变更路径与主工作区已存在的本地未跟踪/被忽略文件冲突，为防静默覆盖已中止合并：`n  $sample"
}

$commitCountOut = Git-Out $mainPath @('rev-list', '--count', "$trunkSha..$branchSha") -NoLock
$commitCount = if (-not $commitCountOut.Code -and $commitCountOut.Out) { [int]$commitCountOut.Out[0] } else { 1 }
$msgTitle = if (-not [string]::IsNullOrWhiteSpace($Title)) { ($Title -replace '\s+', ' ').Trim() } else { "merge: $Branch" }
$msgBody = "验证：$Verify`n审查：$Review"
$cleanupScript = Join-Path $PSScriptRoot 'cleanup.ps1'

if ($DryRun) {
    "DryRun 通过：准备以 --$Mode 将 $Branch（$($branchSha.Substring(0, 7))，领先 $commitCount 个提交）合入 $Trunk（$($trunkSha.Substring(0, 7))）"
    "合并标题：$msgTitle"
    "验证：$Verify"
    "审查：$Review"
    if ($NoCleanup) {
        '清场：已指定 -NoCleanup，跳过 cleanup.ps1'
    } else {
        $wtNote = if ($branchWorktree) { "及隔离 worktree（$(Norm $branchWorktree.Path)）" } else { '' }
        "清场：合并后将自动调用 cleanup.ps1 -Branch $Branch（清理分支 $Branch$wtNote）"
    }
    exit 0
}

# ③ 执行合并：统一合并已校验的完整提交号 $branchSha（消除同名 tag 歧义，B2），并显式覆盖 mergeOptions 防止 --no-commit/--squash 停在暂存区（B3）
$mergeArgs = if ($Mode -eq 'no-ff') {
    @('-c', "branch.$Trunk.mergeOptions=", 'merge', '--no-ff', '--commit', '--no-squash', $branchSha, '-m', $msgTitle, '-m', $msgBody)
} else {
    @('-c', "branch.$Trunk.mergeOptions=", 'merge', '--ff-only', '--no-squash', $branchSha)
}
$merge = Git-Out $mainPath $mergeArgs
if ($merge.Code) {
    Fail ("git merge --$Mode 失败：`n" + ($merge.Out -join "`n")) 1
}

# 合并后硬校验：绝不盲信 git merge 退出码 0，任何一项不符均不得报成功或进入清场（B2/B3）
foreach ($marker in 'MERGE_HEAD', 'SQUASH_MSG', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'rebase-merge', 'rebase-apply') {
    if (Test-Path -LiteralPath (Join-Path $mainGitDir $marker)) {
        Fail "合并未完成提交：主工作区残留 $marker，未执行清理，请核查主工作区状态：$mainPath" 1
    }
}
$newHeadFullOut = Git-Out $mainPath @('rev-parse', '--verify', '--quiet', 'HEAD^{commit}') -NoLock
if ($newHeadFullOut.Code -or -not $newHeadFullOut.Out) { Fail "合并后无法读取主干 HEAD，未执行清理" 1 }
$newHeadFull = $newHeadFullOut.Out[0].Trim()
if ($newHeadFull -ceq $trunkSha) {
    Fail "合并后主干 $Trunk 仍停留在旧提交 $($trunkSha.Substring(0, 7))，候选提交 $($branchSha.Substring(0, 7)) 未合入，未执行清理" 1
}
$mergedCheck = Git-Out $mainPath @('merge-base', '--is-ancestor', $branchSha, $newHeadFull) -NoLock
if ($mergedCheck.Code) {
    Fail "合并后校验失败：候选提交 $($branchSha.Substring(0, 7)) 不在主干 $Trunk 新提交 $($newHeadFull.Substring(0, 7)) 历史中，未执行清理" 1
}
if ($Mode -eq 'no-ff') {
    $parentsOut = Git-Out $mainPath @('rev-list', '--parents', '-n', '1', $newHeadFull) -NoLock
    $parents = if (-not $parentsOut.Code -and $parentsOut.Out) { @($parentsOut.Out[0].Trim() -split '\s+') } else { @() }
    if ($parents.Count -ne 3 -or $parents[1] -cne $trunkSha -or $parents[2] -cne $branchSha) {
        Fail "合并后校验失败：--no-ff 未生成预期双亲合并提交（期望父提交 $($trunkSha.Substring(0, 7)) + $($branchSha.Substring(0, 7))），未执行清理" 1
    }
} elseif ($newHeadFull -cne $branchSha) {
    Fail "合并后校验失败：--ff-only 期望主干指向 $($branchSha.Substring(0, 7))，实际为 $($newHeadFull.Substring(0, 7))，未执行清理" 1
}
$postStatus = Git-Out $mainPath @('status', '--porcelain', '--untracked-files=no') -NoLock
if ($postStatus.Code -or @($postStatus.Out | Where-Object { $_ }).Count) {
    Fail "合并后主工作区存在已跟踪文件的未提交改动，未执行清理，请核查：$mainPath" 1
}
$newHead = $newHeadFull.Substring(0, [Math]::Min(9, $newHeadFull.Length))

"已合入主干 $Trunk @ $newHead（模式：--$Mode，分支：$Branch，提交数：$commitCount）"
"验证：$Verify"
"审查：$Review"

# ④ 立即调用 cleanup.ps1 清场
if ($NoCleanup) {
    '清场：已指定 -NoCleanup，未清理分支与 worktree'
    exit 0
}
if (-not (Test-Path -LiteralPath $cleanupScript -PathType Leaf)) {
    Fail "已合入 $Trunk @ $newHead，但找不到清理脚本：$cleanupScript" 1
}
$pwshExe = (Get-Process -Id $PID).Path
$cleanOut = @(& $pwshExe -NoProfile -File $cleanupScript -Repo $mainPath -Trunk $Trunk -Branch $Branch 2>&1 | ForEach-Object { "$_" })
$cleanCode = $LASTEXITCODE
foreach ($line in $cleanOut) { $line }
if ($cleanCode -ne 0) {
    Fail "已合入 $Trunk @ $newHead，但 cleanup.ps1 返回退出码 $cleanCode，请按上方提示处理残留项" $cleanCode
}
exit 0
