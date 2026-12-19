param(
    [string]$ModelsScript = (Join-Path $PSScriptRoot '../skills/ai-dev-flow/scripts/models.ps1'),
    [switch]$Keep
)
# 在系统临时目录创建模型表，检查返回值、边界与只读保证。
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ModelsScript = [IO.Path]::GetFullPath($ModelsScript)
$root = Join-Path ([IO.Path]::GetTempPath()) ("models-fixture-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $root
$pwsh = (Get-Process -Id $PID).Path
$fail = 0
function Check($name, $cond) { if ($cond) { "ok   $name" } else { "FAIL $name"; $script:fail++ } }
function Save($data) { $data | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $table -Encoding utf8NoBOM }
function Run([string[]]$Extra = @()) {
    $callArgs = @{ Role='review'; Table=$table }
    if ($Extra -notcontains '-Now') { $callArgs.Today = '2026-11-20' }
    for ($i=0; $i -lt $Extra.Count; $i++) {
        $key=$Extra[$i].TrimStart('-')
        if ($key -eq 'Json') { $callArgs[$key]=$true } else { $callArgs[$key]=$Extra[++$i] }
    }
    $out = & $pwsh -NoProfile -File $ModelsScript @callArgs 2>&1
    $script:code = $LASTEXITCODE
    $script:output = $out -join "`n"
    if ($code -eq 0 -and $Extra -contains '-Json') { $script:result = $output | ConvertFrom-Json }
}
function Fresh {
    @{ version = 1; roles = @{ review = @(
        @{ provider = 'codex'; model = 'gpt-6.1-sol'; effort = 'high' },
        @{ provider = 'antigravity'; model = 'gemini-4-argon'; effort = 'high' }
    ) }; disabled = @{} }
}
$table = Join-Path $root 'models.json'
try {
    # 仅在临时仓库造原目录与异地 worktree，不读取真实项目。
    $repo = Join-Path $root '项目 A'
    $linked = Join-Path $root '别处/副本'
    $other = Join-Path $root '项目 AB'
    $cfg = Join-Path $root 'projects.json'
    function Save-Config($value, $path='./项目 A/') {
        @{ projects = @(@{ path=$path; modelTable=$value }, @{ path=$other }) } |
            ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $cfg
    }
    function Query-Config($dir, $role='review') {
        Push-Location -LiteralPath $dir
        try {
            $out = & $pwsh -NoProfile -File $ModelsScript -Role $role -Writer gpt-6.3-astra -Config (Resolve-Path -Relative $cfg) -Json 2>&1
            $script:code = $LASTEXITCODE
            $script:output = $out -join "`n"
            $script:result = if (!$code) { $output | ConvertFrom-Json }
        } finally { Pop-Location }
    }
    git init -q $repo
    if ($LASTEXITCODE) { throw 'git init failed' }
    git -C $repo -c user.name=fixture -c user.email=test@example.invalid commit -q --allow-empty -m init
    if ($LASTEXITCODE) { throw 'fixture commit failed' }
    git -C $repo worktree add -q --detach $linked HEAD
    if ($LASTEXITCODE) { throw 'fixture worktree failed' }
    $null = New-Item -ItemType Directory -Path $other, "$repo/src", "$linked/src"
    $custom = 'models.testset.json'
    Save-Config $custom
    Fresh | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $root $custom)
    $trial = @{ version=1; roles=@{}; sameVendorFallback=@('review','review-high-risk')
        optionOverrides=@(@{provider='codex'; options=@{serviceTier='priority'}}) }
    foreach ($role in $trial.sameVendorFallback) {
        $trial.roles[$role] = @(@{provider='codex'; model='gpt-6.3-astra'; effort=($role -eq 'review' ? 'medium' : 'high')})
    }
    Save $trial
    foreach ($dir in $repo, "$repo/src", $linked, "$linked/src") {
        Query-Config $dir
        Check "custom table keeps cross-vendor review in $dir" ($code -eq 0 -and $result.Model -eq 'gemini-4-argon' -and !$result.SameVendorFallback)
    }
    Save-Config $custom $repo
    Query-Config $linked
    Check 'absolute project path matches linked checkout' ($code -eq 0 -and $result.Model -eq 'gemini-4-argon')
    Push-Location -LiteralPath $linked
    try {
        Run @('-Writer', 'gpt-6.3-astra', '-Json')
        Check 'explicit table bypasses project selection' ($code -eq 0 -and $result.Model -eq 'gpt-6.3-astra')
    } finally { Pop-Location }
    foreach ($role in $trial.sameVendorFallback) {
        Query-Config $other $role
        Check "sibling without override uses fast same-model $role" ($code -eq 0 -and $result.SameVendorFallback -and
            $result.Model -eq 'gpt-6.3-astra' -and $result.Options.serviceTier -eq 'priority' -and
            $result.Options.reasoningEffort -eq $trial.roles[$role][0].effort)
    }
    foreach ($bad in '', $null, 42, $table, '../models.json', 'missing.json') {
        Save-Config $bad
        Query-Config $linked
        Check "invalid or missing project table fails closed ($bad)" ($code -eq 2 -and $output -match 'modelTable|找不到模型设置表')
    }

    $d = Fresh; Save $d
    Run @('-Json')
    Check 'preferred and JSON fields' ($code -eq 0 -and $result.Role -eq 'review' -and $result.Provider -eq 'codex' -and $result.Model -eq 'gpt-6.1-sol' -and $result.Vendor -eq 'openai' -and $result.Effort -eq 'high' -and $result.EffortOption -eq 'reasoningEffort' -and $result.Parallel -ceq 'off' -and $result.Skipped -is [array] -and $result.Skipped.Count -eq 0)
    Run
    Check 'missing parallel defaults off and omits text line' ($code -eq 0 -and $output -eq 'codex gpt-6.1-sol high')
    $d.parallel = 'off'; Save $d
    Run @('-Json')
    Check 'explicit parallel off in JSON' ($code -eq 0 -and $result.Parallel -ceq 'off')
    Run
    Check 'explicit parallel off omits text line' ($code -eq 0 -and $output -eq 'codex gpt-6.1-sol high')
    $d.parallel = 'active'; Save $d
    Run @('-Json')
    Check 'explicit parallel active in JSON' ($code -eq 0 -and $result.Parallel -ceq 'active')
    Run
    Check 'explicit parallel active prints text line' ($code -eq 0 -and $output -eq "codex gpt-6.1-sol high`nparallel: active")
    $d.roles.orchestrate = @(@{ provider='codex'; model='gpt-6.1-sol'; effort='high' })
    $d.sameVendorFallback = @('review')
    $d.disabled['gemini-4-argon'] = @{}
    Save $d
    Run @('-Role', 'main')
    Check 'parallel active follows alias line in text' ($code -eq 0 -and $output -eq "codex gpt-6.1-sol high`nalias: main -> orchestrate`nparallel: active")
    Run @('-Writer', 'gpt-6.1-sol')
    Check 'parallel active precedes fallback and skipped lines in text' ($code -eq 0 -and $output -match '^codex gpt-6.1-sol high\nparallel: active\nfallback: same vendor\nskipped:')
    foreach ($invalid in @($null, $true, $false, 1, @('active'), @{}, '', '   ', 'on', 'ACTIVE', 'OFF', ' active ', "active`u{200b}", "off`u{200b}", '2026-12-19')) {
        $d = Fresh; $d.parallel = $invalid; Save $d; Run
        Check "invalid parallel exits 2 ($invalid)" ($code -eq 2 -and $output -match 'parallel')
    }
    $d = Fresh; $d.roles.review = @(); $d.parallel = 'invalid'; Save $d; Run
    Check 'invalid parallel rejected before empty candidate check' ($code -eq 2 -and $output -match 'parallel')
    $raw = '{"version":1,"parallel":"active","Parallel":"off","roles":{"review":[]}}'
    Set-Content -LiteralPath $table -Value $raw -Encoding utf8NoBOM
    Run
    Check 'case variant duplicate parallel keys rejected' ($code -eq 2 -and $output -match '重复键.*parallel')
    $customData = Fresh; $customData.parallel = 'active'
    $customData | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $root $custom)
    Save-Config $custom
    Save (Fresh)
    Query-Config $linked
    Check 'project custom table exposes active parallel via Config' ($code -eq 0 -and $result.Parallel -ceq 'active')
    Query-Config $other
    Check 'default table without parallel stays off via Config' ($code -eq 0 -and $result.Parallel -ceq 'off')
    $d = Fresh; Save $d
    $d.disabled['gpt-6.1-sol'] = @{ until = '2026-11-20'; reason = '维护' }; Save $d
    Run @('-Json')
    Check 'until inclusive selects fallback' ($code -eq 0 -and $result.Model -eq 'gemini-4-argon' -and $result.EffortOption -ceq 'thought_level' -and $result.Skipped[0].Model -eq 'gpt-6.1-sol' -and $result.Skipped[0].Reason -match '停用')
    Run @('-Today', '2026-11-21', '-Json')
    Check 'next day restored' ($code -eq 0 -and $result.Model -eq 'gpt-6.1-sol')
    $d.disabled['gpt-6.1-sol'] = @{}; Save $d
    Run @('-Today', '2030-01-01', '-Json')
    Check 'no until disabled forever' ($code -eq 0 -and $result.Model -eq 'gemini-4-argon')
    $d = Fresh; Save $d
    Run @('-Writer', 'gpt-6.1-sol', '-Json')
    Check 'writer same vendor skipped' ($code -eq 0 -and $result.Model -eq 'gemini-4-argon' -and $result.Skipped[0].Reason -match '同厂商')
    Run @('-Writer', 'o-unlisted', '-Json')
    Check 'unlisted writer prefix inferred' ($code -eq 0 -and $result.Model -eq 'gemini-4-argon')
    $d.roles.review[0] = @{ provider = 'antigravity'; model = 'claude-opus-5-5'; effort = 'high' }; Save $d
    Run @('-Json')
    Check 'antigravity claude uses driver option and anthropic vendor' ($code -eq 0 -and $result.Vendor -eq 'anthropic' -and $result.EffortOption -ceq 'thought_level')
    Run @('-Writer', 'claude-unlisted', '-Json')
    Check 'antigravity claude same vendor skipped' ($code -eq 0 -and $result.Model -eq 'gemini-4-argon' -and $result.Skipped[0].Reason -match '同厂商：anthropic')
    $d.roles.review[0].provider = 'CUSTOM-AGY'
    $d.providerDrivers = @{ 'custom-agy' = 'Antigravity' }; Save $d
    Run @('-Json')
    Check 'custom provider and driver lookup ignore case' ($code -eq 0 -and $result.Provider -ceq 'CUSTOM-AGY' -and $result.Vendor -eq 'anthropic' -and $result.EffortOption -ceq 'thought_level')
    Run @('-Writer', 'claude-unlisted', '-Json')
    Check 'mapped provider keeps same vendor skip' ($code -eq 0 -and $result.Model -eq 'gemini-4-argon' -and $result.Skipped[0].Reason -match '同厂商：anthropic')
    $d.roles.review[0].provider = 'antigravity'
    $d.providerDrivers = @{ antigravity = 'codex' }; Save $d
    Run @('-Json')
    Check 'providerDrivers wins over built-in provider and vendor' ($code -eq 0 -and $result.Vendor -eq 'anthropic' -and $result.EffortOption -ceq 'reasoningEffort')
    foreach ($option in 'thinking', '') {
        $d.roles.review[0].effortOption = $option; Save $d
        Run @('-Json')
        Check "candidate effortOption overrides all defaults (value='$option')" ($code -eq 0 -and $result.Vendor -eq 'anthropic' -and $result.EffortOption -ceq $option)
    }
    $d.roles.review[0].effortOption = '2026-11-27T00:00:00Z'; Save $d
    Run @('-Json')
    Check 'effortOption keeps timestamp-like strings verbatim' ($code -eq 0 -and $output -match '"EffortOption": "2026-11-27T00:00:00Z"')
    $d = Fresh
    foreach ($invalid in @($null, 42, $false, @('thinking'), @{ name='thinking' }, '   ', 'thought level', "thought`tlevel")) {
        $d.roles.review[1].effortOption = $invalid; Save $d; Run
        Check 'invalid effortOption in unselected fallback exits 2' ($code -eq 2 -and $output -match 'effortOption')
    }
    foreach ($invalid in @($null, 'antigravity', @(), @{ unused=42 }, @{ unused='' }, @{ unused='unknown' }, @{ ''='pi' })) {
        $d = Fresh; $d.providerDrivers = $invalid; Save $d; Run
        Check 'invalid providerDrivers including unused mappings exits 2' ($code -eq 2 -and $output -match 'providerDrivers')
    }
    $raw = '{"version":1,"roles":{"review":[]},"providerDrivers":{"custom-agy":"antigravity","CUSTOM-AGY":"pi"}}'
    Set-Content -LiteralPath $table -Value $raw -Encoding utf8NoBOM
    Run
    Check 'case variant duplicate providerDrivers keys rejected' ($code -eq 2 -and $output -match '重复键.*providerDrivers')
    $d = Fresh
    foreach ($case in @(
        @{ provider='claudeAgent'; model='claude-test'; option='effort' },
        @{ provider='custom-agy'; model='gemini-4-neon'; option='thought_level' },
        @{ provider='custom'; model='gpt-6.2-sol'; option='reasoningEffort' },
        @{ provider='custom'; model='claude-opus-5-5'; option='effort' },
        @{ provider='PI'; model='claude-opus-5-5'; option='thinking' },
        @{ provider='dsh'; model='gpt-6.2-sol'; option='' },
        @{ provider='custom'; model='deepseek-test'; option=''; vendor='custom-vendor' },
        @{ provider='codex'; model='gpt-6.2-sol'; option='reasoningEffort'; vendor='Google' },
        @{ provider='Antigravity'; model='gemini-4-neon'; option='thought_level'; vendor='custom-vendor' }
    )) {
        $candidate = @{ provider=$case.provider; model=$case.model; effort='default' }
        if ($case.ContainsKey('vendor')) { $candidate.vendor = $case.vendor }
        $d.roles.review = @($candidate); Save $d
        Run @('-Json')
        Check "effort mapping $($case.provider) / $($case.model) / $($case.vendor)" ($code -eq 0 -and $result.Provider -ceq $case.provider -and $result.EffortOption -ceq $case.option)
    }
    $d.roles.review = @(@{ provider='custom'; model='custom-model'; effort='high'; vendor='custom-vendor' }); Save $d
    Run @('-Json')
    Check 'explicit vendor accepted' ($code -eq 0 -and $result.Vendor -eq 'custom-vendor')
    $d = Fresh; $d.disabled['gemini-4-argon'] = @{}; Save $d
    Run @('-Writer', 'gpt-6.1-sol')
    Check 'all unavailable lists every reason' ($code -eq 3 -and $output -match 'gpt-6.1-sol.*同厂商' -and $output -match 'gemini-4-argon.*停用')
    $d.roles.review = @(); Save $d; Run
    Check 'empty candidates exits 3' ($code -eq 3 -and $output -match '候选列表为空')
    $d = Fresh; $d.sameVendorFallback = @('REVIEW'); Save $d
    Run @('-Writer', 'gpt-6.1-sol', '-Json')
    Check 'cross vendor preferred over allowed fallback' ($code -eq 0 -and $result.Model -eq 'gemini-4-argon' -and $result.SameVendorFallback -ceq $false)
    $d.disabled['gemini-4-argon'] = @{}; Save $d
    Run @('-Writer', 'gpt-6.1-sol', '-Json')
    Check 'allowed fallback preserves first pass reasons' ($code -eq 0 -and $result.Model -eq 'gpt-6.1-sol' -and $result.SameVendorFallback -ceq $true -and $result.Skipped.Count -eq 2 -and $result.Skipped[0].Reason -match '相同模型' -and $result.Skipped[1].Reason -match '停用')
    Run @('-Writer', 'gpt-6.1-sol')
    Check 'fallback text follows first line' ($code -eq 0 -and $output -match '^codex gpt-6.1-sol high\nfallback: same vendor\nskipped:')
    $d.sameVendorFallback = @(); Save $d
    Run @('-Writer', 'gpt-6.1-sol')
    Check 'unlisted role still exits 3' ($code -eq 3)
    $d.sameVendorFallback = @('review'); $d.disabled['gpt-6.1-sol'] = @{ until='2026-11-20' }; Save $d
    Run @('-Writer', 'gpt-6.1-sol')
    Check 'fallback never revives disabled candidates' ($code -eq 3)
    foreach ($invalid in @('review', 42, @('review', 42), @('missing-role'))) {
        $d = Fresh; $d.sameVendorFallback = $invalid; Save $d; Run
        Check 'invalid fallback configuration exits 2' ($code -eq 2 -and $output -match 'sameVendorFallback')
    }
    $d = Fresh; $d.roles.other = $d.roles.review; Save $d; Run @('-Json')
    Check 'model shared across roles allowed' ($code -eq 0)
    Run @('-Role', 'unknown'); Check 'unknown role lists guide and valid roles' ($code -eq 2 -and $output -match '未知角色' -and $output -match '-Role orchestrate' -and $output -match 'review：')
    # 角色别名映射与报错指路
    $d = Fresh
    $d.roles.orchestrate = @(@{ provider='custom-agy'; model='gemini-4-neon'; effort='high' })
    $d.roles['build-backend'] = @(@{ provider='codex'; model='gpt-6.3-astra'; effort='high' })
    $d.roles['custom-role'] = @(@{ provider='codex'; model='gpt-6.3-astra'; effort='medium' })
    $d.providerDrivers = @{ 'custom-agy' = 'antigravity' }
    $d.sameVendorFallback = @('review')
    $d.optionOverrides = @(@{ role='review'; options=@{ serviceTier='default' } })
    Save $d
    foreach ($alias in 'main', 'lead', 'session', 'MAIN') {
        Run @('-Role', $alias, '-Json')
        Check "alias $alias maps to orchestrate in JSON" ($code -eq 0 -and $result.Role -eq 'orchestrate' -and $result.AliasFrom -eq $alias -and $result.Model -eq 'gemini-4-neon')
    }
    Run @('-Role', 'main')
    Check 'alias text output marks source' ($code -eq 0 -and $output -match '^custom-agy gemini-4-neon high\nalias: main -> orchestrate')
    Run @('-Role', 'visual-review', '-Writer', 'gpt-6.1-sol', '-Json')
    Check 'visual alias maps to review with cross-vendor and role override' ($code -eq 0 -and $result.Role -eq 'review' -and $result.AliasFrom -eq 'visual-review' -and $result.Model -eq 'gemini-4-argon' -and $result.Options.serviceTier -eq 'default')
    Run @('-Role', 'unknown-xyz')
    Check 'unknown role error lists all roles including custom role' ($code -eq 2 -and $output -match 'orchestrate：' -and $output -match 'build-backend：' -and $output -match '- custom-role')
    $d.roles.main = @(@{ provider='codex'; model='gpt-6.3-astra'; effort='low' })
    Save $d
    Run @('-Role', 'main', '-Json')
    Check 'explicit table role wins over built-in alias' ($code -eq 0 -and $result.Role -eq 'main' -and $null -eq $result.AliasFrom -and $result.Model -eq 'gpt-6.3-astra')
    Save (Fresh)
    Run @('-Role', 'main')
    Check 'alias whose target role is missing in table fails clearly with guidance' ($code -eq 2 -and $output -match '别名 main 映射到 orchestrate' -and $output -match '-Role orchestrate' -and $output -match 'review：')
    foreach ($field in 'provider','model','effort') {
        $d = Fresh; $d.roles.review[1].Remove($field); Save $d; Run
        Check "missing $field even in fallback" ($code -eq 2 -and $output -match $field)
    }
    $d = Fresh; $d.roles.review[1].model = 'unknown-model'; Save $d; Run
    Check 'cannot infer vendor' ($code -eq 2 -and $output -match 'vendor')
    $d = Fresh; $d.disabled['unused-model'] = @{ until='2026-02-30' }; Save $d; Run
    Check 'invalid until anywhere rejects table' ($code -eq 2 -and $output -match 'until')
    # 写方可在别的角色中声明 vendor，优先于模型名前缀。
    $d = Fresh
    $d.roles.review = @($d.roles.review[1], $d.roles.review[0])
    $d.roles.build = @(@{ provider='custom'; model='o-router-alias'; effort='high'; vendor='google' })
    Save $d; Run @('-Writer', 'o-router-alias', '-Json')
    Check 'writer explicit vendor overrides prefix across roles' ($code -eq 0 -and $result.Model -eq 'gpt-6.1-sol' -and $result.Skipped[0].Model -eq 'gemini-4-argon' -and $result.Skipped[0].Reason -match 'google')
    $d.roles.build = @(@{ provider='custom'; model='custom-model'; effort='high'; vendor='openai' })
    $d.roles.review = @($d.roles.review[1], $d.roles.review[0])
    Save $d; Run @('-Writer', 'custom-model', '-Json')
    Check 'writer explicit vendor works without known prefix' ($code -eq 0 -and $result.Model -eq 'gemini-4-argon' -and $result.Skipped[0].Reason -match 'openai')
    $d.roles.other = @(@{ provider='custom'; model='custom-model'; effort='high'; vendor='google' })
    Save $d; Run
    Check 'conflicting explicit vendors rejected across roles' ($code -eq 2 -and $output -match 'custom-model.*冲突.*vendor')
    $d.roles.other[0].vendor = 'openai'
    Save $d; Run @('-Writer', 'custom-model', '-Json')
    Check 'same explicit vendor repeated across roles allowed' ($code -eq 0 -and $result.Model -eq 'gemini-4-argon')
    $raw = (Fresh | ConvertTo-Json -Depth 12).Replace('"disabled": {}', '"disabled": {"gpt-6.1-sol":{"until":"2026-12-31"},"gpt-6.1-sol":{"until":"2026-01-01"}}')
    Set-Content -LiteralPath $table -Value $raw -Encoding utf8NoBOM
    Run
    Check 'duplicate disabled model rejected before overwrite' ($code -eq 2 -and $output -match '重复键.*disabled.gpt-6.1-sol')
    $raw = '{"version":1,"roles":{"review":[]},"roles":{"review":[{"provider":"codex","model":"gpt-6.1-sol","effort":"high"}]}}'
    Set-Content -LiteralPath $table -Value $raw -Encoding utf8NoBOM
    Run
    Check 'duplicate roles key rejected' ($code -eq 2 -and $output -match '重复键.*roles')
    # 同一个 model 的显式声明必须同时作用于写方和所有候选。
    $d = Fresh
    $d.roles.build = @(@{ provider='custom'; model='o-router-alias'; effort='high'; vendor='google' })
    $d.roles.review = @(@{ provider='custom'; model='O-ROUTER-ALIAS'; effort='high' }, $d.roles.review[0])
    Save $d; Run @('-Writer', 'o-router-alias', '-Json')
    Check 'same model cannot review itself across case variants' ($code -eq 0 -and $result.Model -eq 'gpt-6.1-sol' -and $result.Skipped[0].Reason -match '相同模型')
    Run @('-Writer', 'gemini-writer', '-Json')
    Check 'candidate shares explicit vendor across roles and case' ($code -eq 0 -and $result.Model -eq 'gpt-6.1-sol' -and $result.Skipped[0].Reason -match '同厂商')
    Run @('-Json')
    Check 'candidate output uses global explicit vendor' ($code -eq 0 -and $result.Model -eq 'O-ROUTER-ALIAS' -and $result.Vendor -eq 'google')
    # 未知前缀候选可从别的角色取得显式厂商，先后顺序不影响解析。
    $raw = '{"version":1,"roles":{"review":[{"provider":"custom","model":"CUSTOM-MODEL","effort":"high"},{"provider":"codex","model":"gpt-6.1-sol","effort":"high"}],"build":[{"provider":"custom","model":"custom-model","effort":"high","vendor":"google"}]}}'
    Set-Content -LiteralPath $table -Value $raw -Encoding utf8NoBOM
    Run @('-Writer', 'gemini-writer', '-Json')
    Check 'unknown prefix candidate resolves later explicit declaration' ($code -eq 0 -and $result.Model -eq 'gpt-6.1-sol')
    $d = Fresh
    $d.roles.build = @(@{ provider='custom'; model='GPT-6.1-SOL'; effort='high'; vendor='google' })
    $d.roles.review[0].vendor = 'openai'
    Save $d; Run
    Check 'vendor conflict model comparison ignores case' ($code -eq 2 -and $output -match '冲突.*vendor')
    $d = Fresh; $d.disabled['GEMINI-4-ARGON'] = @{}
    Save $d; Run @('-Writer', 'gpt-6.1-sol')
    Check 'disabled model match ignores case' ($code -eq 3 -and $output -match 'gemini-4-argon.*停用')
    foreach ($raw in @(
        '{"version":1,"roles":{"review":[]},"disabled":{"gemini-4-argon":{"until":"2026-12-31"},"GEMINI-4-ARGON":{"until":"2026-01-01"}}}',
        '{"version":1,"roles":{"review":[],"Review":[]}}'
    )) {
        Set-Content -LiteralPath $table -Value $raw -Encoding utf8NoBOM
        Run
        Check 'case variant duplicate keys rejected' ($code -eq 2 -and $output -match '重复键')
    }
    Save (Fresh); Run @('-Role', 'REVIEW', '-Json')
    Check 'role lookup ignores case consistently' ($code -eq 0 -and $result.Model -eq 'gpt-6.1-sol')
    Check 'default JSON options include effort and no overrides' ($result.Options.reasoningEffort -ceq 'high' -and $result.ActiveOverrides -is [array] -and $result.ActiveOverrides.Count -eq 0)

    $d = Fresh
    $d.roles.review[0].options = [ordered]@{ serviceTier='priority'; stamp='2026-12-02T08:00:30+08:00'; enabled=$false; limit=2.5; keys='kept'; count=0 }
    Save $d; Run @('-Json')
    Check 'candidate options preserve strings, booleans and numbers' (
        $code -eq 0 -and $result.Effort -ceq 'high' -and $result.EffortOption -ceq 'reasoningEffort' -and
        $result.Options.reasoningEffort -ceq 'high' -and $result.Options.serviceTier -ceq 'priority' -and
        $output -match '"stamp": "2026-12-02T08:00:30\+08:00"' -and $result.Options.enabled -ceq $false -and
        $result.Options.limit -is [double] -and $result.Options.limit -eq 2.5 -and $result.Options.keys -eq 'kept' -and $result.Options.count -eq 0)
    Run
    Check 'candidate options shown in text' ($code -eq 0 -and $output -match '^codex gpt-6.1-sol high\noptions: .*serviceTier=priority' -and $output -notmatch '\noverride:')
    $d.roles.review[0].effortOption = ''; Save $d; Run @('-Json')
    Check 'no effort key still returns candidate options' ($code -eq 0 -and $result.EffortOption -ceq '' -and $result.Options.serviceTier -ceq 'priority' -and $null -eq $result.Options.reasoningEffort)
    $d.roles.review[0].options = @{}; Save $d; Run @('-Json')
    Check 'no effort key or other options returns empty object' ($code -eq 0 -and $output -match '"Options": \{\s*\}')
    $d.roles.review[1].options = @{ THOUGHT_LEVEL='low' }; Save $d; Run
    Check 'candidate options conflict with inferred effort key even in unused candidate' ($code -eq 2 -and $output -match 'options.*thought_level')
    foreach ($invalid in @($null, 'text', 42, @(), @{ ''=1 }, @{ 'bad key'=1 }, @{ bad=$null }, @{ bad='' }, @{ bad='  ' }, @{ bad=@() }, @{ bad=@{} })) {
        $d.roles.review[1].options = $invalid; Save $d; Run
        Check 'invalid options in unused candidate exits 2' ($code -eq 2 -and $output -match 'options')
    }
    $raw = '{"version":1,"roles":{"review":[{"provider":"codex","model":"gpt-test","effort":"high","options":{"tier":"a","Tier":"b"}}]}}'
    Set-Content -LiteralPath $table -Value $raw -Encoding utf8NoBOM
    Run; Check 'duplicate option keys ignore case' ($code -eq 2 -and $output -match '重复键.*options')

    $d = Fresh
    $d.roles.review[0].options = @{ serviceTier='default' }
    $d.optionOverrides = @(
        @{ provider='CODEX'; options=@{ serviceTier='provider'; providerMatch=$true } },
        @{ model='GPT-6.1-SOL'; options=@{ SERVICETIER='model'; modelMatch=7 } },
        @{ role='REVIEW'; options=@{ serviceTier='role'; roleMatch=$false } },
        @{ provider='codex'; model='gpt-6.1-sol'; role='review'; until='2026-12-02T08:00+08:00'; reason='临时启用'; options=@{ serviceTier='priority'; REASONINGEFFORT='medium' } },
        @{ provider='other'; model='gpt-6.1-sol'; role='review'; options=@{ serviceTier='wrong' } },
        @{ provider='codex'; model='other'; role='review'; options=@{ serviceTier='wrong' } }
    )
    Save $d
    Run @('-Role', 'REVIEW', '-Now', '2026-12-02T07:59+08:00', '-Json')
    Check 'matching overrides merge in order and update effort without duplicate keys' (
        $code -eq 0 -and $result.Effort -ceq 'medium' -and $result.EffortOption -ceq 'reasoningEffort' -and
        $result.Options.reasoningEffort -ceq 'medium' -and $result.Options.serviceTier -ceq 'priority' -and
        $result.Options.providerMatch -ceq $true -and $result.Options.modelMatch -eq 7 -and $result.Options.roleMatch -ceq $false -and
        $result.Options.PSObject.Properties.Name.Count -eq 5 -and $result.ActiveOverrides.Count -eq 4 -and
        $null -eq $result.ActiveOverrides[0].Until -and $null -eq $result.ActiveOverrides[0].Reason -and
        $result.ActiveOverrides[3].Reason -ceq '临时启用' -and $result.ActiveOverrides[3].Options.serviceTier -ceq 'priority' -and
        $output -match '"Until": "2026-12-02T08:00\+08:00"')
    Run @('-Now', '2026-12-02T07:59+08:00')
    Check 'text shows overridden effort, options and expiry reason' (
        $code -eq 0 -and $output -match '^codex gpt-6.1-sol medium\noptions: ' -and
        $output -match '\noverride: .* 至 2026-12-02T08:00\+08:00：临时启用')
    foreach ($now in '2026-12-02T08:00+08:00', '2026-12-02T00:00Z', '2026-12-02T08:01+08:00') {
        Run @('-Now', $now, '-Json')
        Check "timed override inactive at or after expiry ($now)" (
            $code -eq 0 -and $result.Effort -ceq 'high' -and $result.Options.serviceTier -ceq 'role' -and $result.ActiveOverrides.Count -eq 3)
    }
    $d.roles.other = $d.roles.review
    Save $d; Run @('-Role', 'other', '-Json')
    Check 'role condition gates a rule even when provider and model match' ($code -eq 0 -and $result.Options.serviceTier -ceq 'model' -and $result.ActiveOverrides.Count -eq 2)
    foreach ($window in @(
        @{ until='2026-12-02T00:00Z'; before='2026-12-02 07:59+08:00'; at='2026-12-02T08:00+08:00' },
        @{ until='2026-12-02 08:00'; before='2026-12-02T07:59'; at='2026-12-02T08:00' },
        @{ until='2026-12-02T08:00:30+08:00'; before='2026-12-02T08:00'; at='2026-12-02 00:00:30Z'; beforeZoned='2026-12-02T08:00:29+08:00' },
        @{ until='2026-12-02T08:00:30'; before='2026-12-02 08:00:29'; at='2026-12-02 08:00:30' }
    )) {
        $d.optionOverrides = @(@{ role='review'; options=@{ serviceTier='priority' }; until=$window.until })
        Save $d
        Run @('-Now', ($window.beforeZoned ?? $window.before), '-Json')
        Check "override enabled before $($window.until)" ($code -eq 0 -and $result.Options.serviceTier -ceq 'priority' -and $result.ActiveOverrides.Count -eq 1)
        Run @('-Now', $window.at, '-Json')
        Check "override expires exactly at $($window.until)" ($code -eq 0 -and $result.Options.serviceTier -ceq 'default' -and $result.ActiveOverrides.Count -eq 0)
    }
    $d.optionOverrides[0].until = '2026-12-02T00:01'
    Save $d; Run @('-Today', '2026-12-02', '-Json')
    Check 'Today supplies local midnight to timed rules' ($code -eq 0 -and $result.Options.serviceTier -ceq 'priority')
    $d.disabled['gpt-6.1-sol'] = @{ until='2026-12-02' }; Save $d
    Run @('-Now', '2026-12-02T23:59-08:00', '-Json')
    Check 'Now uses its local calendar date for inclusive disable date' ($code -eq 0 -and $result.Model -ceq 'gemini-4-argon')
    Run @('-Now', '2026-12-03T00:00+08:00', '-Json')
    Check 'Now restores disabled candidate on the next calendar day' ($code -eq 0 -and $result.Model -ceq 'gpt-6.1-sol')

    $d = Fresh
    foreach ($invalid in @($null, @{}, 1, 'text')) {
        $d.optionOverrides = $invalid; Save $d; Run
        Check 'optionOverrides must be an array' ($code -eq 2 -and $output -match 'optionOverrides')
    }
    foreach ($invalid in @(
        $null, 42, @(),
        @{ options=@{ tier='priority' } },
        @{ role='unknown'; options=@{ tier='priority' } },
        @{ provider='other' },
        @{ provider='other'; options=@{} },
        @{ provider='other'; options=@{ 'bad key'=1 } },
        @{ provider='other'; options=@{ tier=@{} } },
        @{ provider='other'; options=@{ tier='priority' }; expire='2026-12-02T08:00Z' }
    )) {
        $d.optionOverrides = ,$invalid; Save $d; Run
        Check 'malformed rule rejected even when it does not match' ($code -eq 2 -and $output -match 'optionOverrides')
    }
    foreach ($field in 'provider', 'model', 'role', 'reason', 'until') {
        foreach ($invalid in @($null, 42, '   ')) {
            $rule = @{ provider='other'; options=@{ tier='priority' } }
            $rule[$field] = $invalid
            $d.optionOverrides = @($rule); Save $d; Run
            Check "invalid override $field exits 2" ($code -eq 2 -and $output -match "optionOverrides.*\.$field")
        }
    }
    foreach ($invalid in '2026-12-02', '2026-02-30T08:00+08:00', '2026-12-02T25:00', '2026-12-02T08:00+15:00') {
        $d.optionOverrides = @(@{ provider='other'; until=$invalid; options=@{ tier='priority' } })
        Save $d; Run
        Check "invalid override until rejected ($invalid)" ($code -eq 2 -and $output -match 'optionOverrides.*until')
        Save (Fresh); Run @('-Now', $invalid)
        Check "invalid Now rejected ($invalid)" ($code -eq 2 -and $output -match '\-Now')
    }
    Run @('-Today', '2026-12-02', '-Now', '2026-12-02T08:00Z')
    Check 'Today and Now are mutually exclusive' ($code -eq 2 -and $output -match '不能同时指定')
    $example = Join-Path $PSScriptRoot '../skills/ai-dev-flow/templates/models.example.json'
    Run @('-Role', 'build-backend', '-Table', $example, '-Now', '2026-12-02T07:59+08:00', '-Json')
    Check 'template is valid and demonstrates parallel switch and timed override' ($code -eq 0 -and $result.Parallel -ceq 'active' -and $result.Options.serviceTier -ceq 'priority' -and $result.ActiveOverrides.Count -eq 1)

    Save @{ version=1 }; Run; Check 'missing roles' ($code -eq 2 -and $output -match 'roles')
    Set-Content -LiteralPath $table -Value '{broken'; Run; Check 'bad JSON' ($code -eq 2 -and $output -match '读取模型设置表失败')
    Run @('-Table', (Join-Path $root 'missing.json')); Check 'missing table' ($code -eq 2 -and $output -match '找不到模型设置表')
    $null = & $pwsh -NoProfile -File $ModelsScript -Role review 2>&1
    Check 'no table or config' ($LASTEXITCODE -eq 2)
    Save (Fresh)
    $cfg = Join-Path $root 'projects.json'
    Set-Content -LiteralPath $cfg -Value '{}'
    $before = @(Get-ChildItem $root -Recurse -File | ForEach-Object { $_.FullName + ':' + (Get-FileHash $_.FullName).Hash })
    $out = & $pwsh -NoProfile -File $ModelsScript -Role review -Config $cfg -Json
    $r = ($out -join "`n") | ConvertFrom-Json
    Check 'config reads sibling models' ($LASTEXITCODE -eq 0 -and $r.Model -eq 'gpt-6.1-sol')
    Run
    Check 'text output first line' ($code -eq 0 -and $output -eq 'codex gpt-6.1-sol high')
    $d = Fresh; $d.disabled['gpt-6.1-sol'] = @{}; Save $d
    Run
    Check 'text skipped line' ($code -eq 0 -and $output -match "high`nskipped: gpt-6.1-sol")
    Save (Fresh)
    $after = @(Get-ChildItem $root -Recurse -File | ForEach-Object { $_.FullName + ':' + (Get-FileHash $_.FullName).Hash })
    Check 'read only no files changed or added' (@(Compare-Object $before $after).Count -eq 0)
} finally {
    if ($Keep) { "fixtures: $root" } else { Remove-Item -LiteralPath $root -Recurse -Force }
}
if ($fail) { "$fail checks failed"; exit 1 }
'all models checks passed'
exit 0
