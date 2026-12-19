[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$Role,
    [string]$Writer,
    [string]$Table,
    [string]$Config,
    [string]$Today,
    [string]$Now,
    [switch]$Json
)
# 只读模型设置表，跨厂商优先；仅表中明确允许的角色可回退同厂商。
# 支持常见误猜角色别名（如 main/lead/session -> orchestrate），未知角色报错时列出全部有效角色及用途。
# 支持可选顶层字段 parallel（"active"/"off"，缺省 "off"），-Json 输出 Parallel，纯文本在 active 时输出 parallel: active。
# -Table 直接指定表；-Config 按当前仓库选 modelTable，默认同目录 models.json。
# -Today 与 -Now 仅供测试且互斥；退出码 0 成功，2 参数或表格式错误，3 无可用候选。
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
function Fail([string]$m) { Write-Error "models.ps1: $m" -ErrorAction Continue; exit 2 }
function Parse-Date([string]$raw, [string]$label) {
    $dt = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($raw, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$dt)) {
        Fail "$label 日期格式必须为 yyyy-MM-dd：$raw"
    }
    $dt
}
function Parse-Time([string]$raw, [string]$label) {
    $time = [datetimeoffset]::MinValue
    $formats = [string[]]@("yyyy-MM-dd'T'HH:mmK", "yyyy-MM-dd'T'HH:mm:ssK", 'yyyy-MM-dd HH:mmK', 'yyyy-MM-dd HH:mm:ssK')
    if ($raw -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(?::[0-9]{2})?(?:Z|[+-][0-9]{2}:[0-9]{2})?\z' -or
        -not [datetimeoffset]::TryParseExact($raw, $formats, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal, [ref]$time)) {
        Fail "$label 必须是含小时和分钟的有效日期时间，可附秒和时区：$raw"
    }
    $time
}
function Get-Vendor([string]$model) {
    if ($explicitVendors.ContainsKey($model)) { return $explicitVendors[$model] }
    switch -Regex ($model) {
        '^(gpt-|o)' { return 'openai' }
        '^gemini-' { return 'google' }
        '^claude-' { return 'anthropic' }
        '^(dsh|deepseek)' { return 'deepseek' }
    }
    Fail "无法推断模型 $model 的 vendor，请显式填写 vendor"
}
function Test-Text($value) { $value -is [string] -and -not [string]::IsNullOrWhiteSpace($value) }
function Get-ProjectTable([string]$configPath) {
    $base = [IO.Path]::GetDirectoryName($configPath)
    $default = Join-Path $base 'models.json'
    $list = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $overrides = @($list.projects | Where-Object { $_ -and $_.PSObject.Properties['modelTable'] })
    if (!$overrides.Count) { return $default }

    # 只在当前目录问 Git。原仓与异地 worktree 共用原仓的 .git，不探查清单里的其他目录。
    $roots = @($PWD.ProviderPath)
    if (Get-Command git -CommandType Application -ErrorAction SilentlyContinue) {
        $paths = git -c core.quotePath=false rev-parse --path-format=absolute --show-toplevel --git-common-dir 2>$null
        if ($LASTEXITCODE -eq 0) {
            $roots = @([IO.Path]::GetFullPath($paths[0]))
            if ([IO.Path]::GetFileName($paths[1]) -eq '.git') {
                $roots += [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($paths[1]))
            }
        }
    }
    foreach ($project in $overrides) {
        if (!(Test-Text $project.path)) { Fail '配置 modelTable 的项目缺少有效 path' }
        $root = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($project.path, $base))
        if ($roots -notcontains $root) { continue }
        $file = $project.modelTable
        if (!(Test-Text $file) -or [IO.Path]::IsPathRooted($file) -or $file.Contains(':') -or
            ($file -split '[/\\]') -contains '..') { Fail 'modelTable 必须是清单目录内的相对路径' }
        return [IO.Path]::GetFullPath($file, $base)
    }
    return $default
}
function Read-JsonText([System.Text.Json.JsonElement]$element, [string]$path) {
    if ($element.ValueKind -ne 'String' -or -not (Test-Text $element.GetString())) {
        Fail "$path 必须是非空字符串"
    }
    $element.GetString()
}
function Read-Options([System.Text.Json.JsonElement]$element, [string]$path) {
    if ($element.ValueKind -ne 'Object') { Fail "$path 必须是对象" }
    $options = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($property in $element.EnumerateObject()) {
        $name = $property.Name
        if (-not $name.Length -or $name -match '\s') { Fail "$path 的键必须非空且不含空白" }
        $value = $property.Value
        $options[$name] = switch ($value.ValueKind) {
            'String' { Read-JsonText $value "$path.$name" }
            'True' { $true }
            'False' { $false }
            'Number' { $value.Clone() }
            default { Fail "$path.$name 必须是非空字符串、布尔值或数字" }
        }
    }
    return ,$options
}
function Get-EffortOption($candidate) {
    if ($candidate.Contains('effortOption')) { return $candidate.effortOption }
    if ($providerDrivers.ContainsKey($candidate.provider)) { return $driverOptions[$providerDrivers[$candidate.provider]] }
    if ($driverOptions.ContainsKey($candidate.provider)) { return $driverOptions[$candidate.provider] }
    switch ($candidate.vendor) {
        'google' { 'thought_level' }
        'openai' { 'reasoningEffort' }
        'anthropic' { 'effort' }
        default { '' }
    }
}
function Format-Options($options) {
    ($options.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', '
}

# JsonDocument 保留对象的原始属性，先递归检查再交给 ConvertFrom-Json。
function Test-JsonKeys($element, [string]$path) {
    if ($element.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($property in $element.EnumerateObject()) {
            if (-not $seen.Add($property.Name)) { Fail "JSON 重复键：$path.$($property.Name)" }
            Test-JsonKeys $property.Value "$path.$($property.Name)"
        }
    } elseif ($element.ValueKind -eq [System.Text.Json.JsonValueKind]::Array) {
        $i = 0
        foreach ($entry in $element.EnumerateArray()) {
            Test-JsonKeys $entry "$path[$i]"
            $i++
        }
    }
}
if (-not (Test-Text $Role)) { Fail '需要 -Role' }
if ([bool]$Table -eq [bool]$Config) { Fail '需要且只能指定一个 -Table 或 -Config' }
$hasToday = $PSBoundParameters.ContainsKey('Today')
$hasNow = $PSBoundParameters.ContainsKey('Now')
if ($hasToday -and $hasNow) { Fail '-Today 与 -Now 不能同时指定' }
$nowTime = if ($hasNow) { Parse-Time $Now '-Now' }
    elseif ($hasToday) { [datetimeoffset]::new((Parse-Date $Today '-Today')) }
    else { [datetimeoffset]::Now }
$todayDate = $nowTime.Date
try {
    if ($Config) {
        if (-not (Test-Path -LiteralPath $Config -PathType Leaf)) { Fail "找不到配置文件：$Config" }
        $Table = Get-ProjectTable (Resolve-Path -LiteralPath $Config).ProviderPath
    }
    if (-not (Test-Path -LiteralPath $Table -PathType Leaf)) { Fail "找不到模型设置表：$Table" }
    $raw = Get-Content -LiteralPath $Table -Raw -Encoding UTF8
    $document = [System.Text.Json.JsonDocument]::Parse([string]$raw)
    Test-JsonKeys $document.RootElement '$'
    $data = $raw | ConvertFrom-Json -AsHashtable
} catch { Fail "读取模型设置表失败：$($_.Exception.Message)" }
if ($data -isnot [Collections.IDictionary] -or $data.roles -isnot [Collections.IDictionary]) { Fail '表缺少 roles 对象' }
if ($data.version -ne 1) { Fail '表 version 必须为 1' }
$parallel = 'off'
if ($data.Contains('parallel')) {
    $rawParallel = $data['parallel']
    if ($rawParallel -isnot [string] -or
        (-not [string]::Equals($rawParallel, 'active', [StringComparison]::Ordinal) -and
         -not [string]::Equals($rawParallel, 'off', [StringComparison]::Ordinal))) {
        Fail 'parallel 必须是 "active" 或 "off"'
    }
    $parallel = $rawParallel
}
$driverOptions = @{
    antigravity = 'thought_level'
    codex = 'reasoningEffort'
    claudeAgent = 'effort'
    pi = 'thinking'
    dsh = ''
}
$providerDrivers = @{}
if ($data.Contains('providerDrivers')) {
    if ($data.providerDrivers -isnot [Collections.IDictionary]) { Fail 'providerDrivers 必须是对象' }
    foreach ($provider in $data.providerDrivers.Keys) {
        if ($provider -isnot [string] -or $provider.Length -eq 0) { Fail 'providerDrivers 的键必须是非空字符串' }
        $driver = $data.providerDrivers[$provider]
        if ($driver -isnot [string] -or -not $driverOptions.ContainsKey($driver)) {
            Fail "providerDrivers.$provider 必须是已知驱动名"
        }
        $providerDrivers[$provider] = $driver
    }
}
if ($data.Contains('sameVendorFallback')) {
    if ($data.sameVendorFallback -isnot [array]) { Fail 'sameVendorFallback 必须是字符串数组' }
    foreach ($fallbackRole in $data.sameVendorFallback) {
        if ($fallbackRole -isnot [string]) { Fail 'sameVendorFallback 必须是字符串数组' }
        if (-not @($data.roles.Keys | Where-Object { [string]::Equals($_, $fallbackRole, [StringComparison]::OrdinalIgnoreCase) }).Count) {
            Fail "sameVendorFallback 未知角色：$fallbackRole"
        }
    }
}
$explicitVendors = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
# 先校验整张表，不能因为首选可用而漏掉后续格式错误。
foreach ($key in $data.roles.Keys) {
    $candidates = $data.roles[$key]
    if ($candidates -isnot [array]) { Fail "roles.$key 必须是候选数组" }
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        $c = $candidates[$i]
        if ($c -isnot [Collections.IDictionary]) { Fail "roles.$key 候选必须是对象" }
        foreach ($field in 'provider', 'model', 'effort') {
            if (-not (Test-Text $c[$field])) { Fail "roles.$key 候选缺少有效 $field" }
        }
        if ($c.Contains('effortOption')) {
            # ConvertFrom-Json 会将 ISO 时间戳字符串转成日期，取回原始字符串。
            if ($c.effortOption -is [datetime]) {
                $c.effortOption = $document.RootElement.GetProperty('roles').GetProperty($key)[$i].GetProperty('effortOption').GetString()
            }
            if ($c.effortOption -isnot [string] -or $c.effortOption -match '\s') {
                Fail "roles.$key 候选 effortOption 必须是无空白字符的字符串，可为空串"
            }
        }
        if ($c.Contains('options')) {
            $optionsElement = $document.RootElement.GetProperty('roles').GetProperty($key)[$i].GetProperty('options')
            $c.options = Read-Options $optionsElement "roles.$key[$i].options"
        }
        if ($c.Contains('vendor')) {
            if (-not (Test-Text $c.vendor)) { Fail "roles.$key 候选 vendor 必须为非空字符串" }
            if ($explicitVendors.ContainsKey($c.model) -and $explicitVendors[$c.model] -ne $c.vendor) {
                Fail "模型 $($c.model) 声明了冲突的 vendor"
            }
            $explicitVendors[$c.model] = $c.vendor
        }
    }
}
# 第二遍才解析厂商，保证角色顺序和候选是否写 vendor 都不影响结果。
foreach ($key in $data.roles.Keys) {
    for ($i = 0; $i -lt $data.roles[$key].Count; $i++) {
        $c = $data.roles[$key][$i]
        $c.vendor = Get-Vendor $c.model
        $c.effortOption = Get-EffortOption $c
        if ($c.effortOption -and $c.Contains('options') -and $c.options.Contains($c.effortOption)) {
            Fail "roles.$key[$i].options 不得包含强度键 $($c.effortOption)"
        }
    }
}
$optionOverrides = [Collections.Generic.List[object]]::new()
if ($data.Contains('optionOverrides')) {
    $overridesElement = $document.RootElement.GetProperty('optionOverrides')
    if ($overridesElement.ValueKind -ne 'Array') { Fail 'optionOverrides 必须是数组' }
    $i = 0
    foreach ($entry in $overridesElement.EnumerateArray()) {
        $path = "optionOverrides[$i]"
        if ($entry.ValueKind -ne 'Object') { Fail "$path 必须是对象" }
        $rule = @{ Conditions = @{}; Options = $null; Until = $null; Expires = $null; Reason = $null }
        foreach ($property in $entry.EnumerateObject()) {
            $fieldPath = "$path.$($property.Name)"
            switch ($property.Name) {
                { $_ -in 'provider', 'model', 'role' } { $rule.Conditions[$_] = Read-JsonText $property.Value $fieldPath }
                'options' { $rule.Options = Read-Options $property.Value $fieldPath }
                'until' {
                    $rule.Until = Read-JsonText $property.Value $fieldPath
                    $rule.Expires = Parse-Time $rule.Until $fieldPath
                }
                'reason' { $rule.Reason = Read-JsonText $property.Value $fieldPath }
                default { Fail "$fieldPath 是未知字段" }
            }
        }
        if (-not $rule.Conditions.Count) { Fail "$path 至少需要 provider、model、role 中的一个条件" }
        if ($rule.Conditions.ContainsKey('role') -and
            -not @($data.roles.Keys | Where-Object { [string]::Equals($_, $rule.Conditions.role, [StringComparison]::OrdinalIgnoreCase) }).Count) {
            Fail "$path 未知角色：$($rule.Conditions.role)"
        }
        if ($null -eq $rule.Options -or -not $rule.Options.psbase.Count) { Fail "$path.options 必须是非空对象" }
        $optionOverrides.Add($rule)
        $i++
    }
}
$document.Dispose()
$disabled = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
if ($data.Contains('disabled')) {
    if ($data.disabled -isnot [Collections.IDictionary]) { Fail 'disabled 必须是对象' }
    foreach ($model in $data.disabled.Keys) {
        $entry = $data.disabled[$model]
        if ($entry -isnot [Collections.IDictionary]) { Fail "disabled.$model 必须是对象" }
        $until = $null
        if ($entry.Contains('until')) {
            if (-not (Test-Text $entry.until)) { Fail "disabled.$model.until 必须为日期字符串" }
            $until = Parse-Date $entry.until "disabled.$model.until"
        }
        $disabled[$model] = @{ Until = $until; Reason = $entry.reason }
    }
}
$roleAliases = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($pair in @(
    @('main', 'orchestrate'),
    @('lead', 'orchestrate'),
    @('session', 'orchestrate'),
    @('coordinator', 'orchestrate'),
    @('planner', 'orchestrate'),
    @('default', 'orchestrate'),
    @('orchestrator', 'orchestrate'),
    @('backend', 'build-backend'),
    @('build', 'build-backend'),
    @('dev', 'build-backend'),
    @('coder', 'build-backend'),
    @('worker', 'build-backend'),
    @('frontend', 'build-frontend'),
    @('ui', 'build-frontend'),
    @('web', 'build-frontend'),
    @('visual', 'review'),
    @('visual-review', 'review'),
    @('ui-review', 'review'),
    @('high-risk', 'review-high-risk'),
    @('review-high', 'review-high-risk')
)) { $roleAliases[$pair[0]] = $pair[1] }
$roleHints = [ordered]@{
    'orchestrate'      = '新开项目主会话、统筹规划与收口（固定用此角色）'
    'build-backend'    = '后端、算法、脚本与测试开发'
    'build-frontend'   = '前端页面与交互实现'
    'mechanical'       = '低风险机械批处理与重复改动'
    'review'           = '常规业务/前端/视觉挑刺独立审查（必传 -Writer）'
    'review-high-risk' = '安全/关口/验证门禁/规则文档高危独立审查（必传 -Writer）'
    'council'          = '多模型会审席位'
}
$roleKey = @($data.roles.Keys | Where-Object { [string]::Equals($_, $Role, [StringComparison]::OrdinalIgnoreCase) })
$aliasFrom = $null
$aliasTarget = $null
if (-not $roleKey.Count -and $roleAliases.ContainsKey($Role)) {
    $aliasTarget = $roleAliases[$Role]
    $roleKey = @($data.roles.Keys | Where-Object { [string]::Equals($_, $aliasTarget, [StringComparison]::OrdinalIgnoreCase) })
    if ($roleKey.Count) { $aliasFrom = $Role }
}
if (-not $roleKey.Count) {
    $roleLines = [Collections.Generic.List[string]]::new()
    $listed = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($known in $roleHints.Keys) {
        $hit = @($data.roles.Keys | Where-Object { [string]::Equals($_, $known, [StringComparison]::OrdinalIgnoreCase) })
        if ($hit.Count) {
            $null = $listed.Add($hit[0])
            $roleLines.Add("  - $($hit[0])：$($roleHints[$known])")
        }
    }
    foreach ($k in ($data.roles.Keys | Sort-Object)) {
        if ($listed.Add($k)) { $roleLines.Add("  - $k") }
    }
    $aliasNote = if ($aliasTarget) { "（别名 $Role 映射到 $aliasTarget，但当前表未配置该角色）" } else { '' }
    $guide = "未知角色：$Role$aliasNote；新开项目主会话固定用 -Role orchestrate"
    if ($roleLines.Count) { $guide += "`n当前表有效角色：`n" + ($roleLines -join "`n") }
    Fail $guide
}
[string]$effectiveRole = $roleKey[0]
$writerVendor = if ($Writer) {
    Get-Vendor $Writer
} else { $null }
$skipped = [Collections.Generic.List[object]]::new()
$selected = $null
foreach ($c in $data.roles[$effectiveRole]) {
    $reasons = [Collections.Generic.List[string]]::new()
    if ($disabled.ContainsKey($c.model)) {
        $d = $disabled[$c.model]
        if ($null -eq $d.Until -or $todayDate -le $d.Until) {
            $reasons.Add("停用$(if ($d.Until) { '至 ' + $d.Until.ToString('yyyy-MM-dd') } else { '（无限期）' })$(if ($d.Reason) { '：' + $d.Reason })")
        }
    }
    if ($Writer -and [string]::Equals($c.model, $Writer, [StringComparison]::OrdinalIgnoreCase)) {
        $reasons.Add("与写方相同模型：$Writer")
    }
    if ($writerVendor -and $c.vendor -eq $writerVendor) { $reasons.Add("与写方同厂商：$writerVendor") }
    if ($reasons.Count) {
        $skipped.Add([ordered]@{ Model = $c.model; Reason = $reasons -join '；' })
        continue
    }
    $selected = $c
    break
}
$sameVendorFallback = $false
if ($null -eq $selected -and $Writer -and $data.sameVendorFallback -contains $effectiveRole) {
    foreach ($c in $data.roles[$effectiveRole]) {
        if ($disabled.ContainsKey($c.model)) {
            $d = $disabled[$c.model]
            if ($null -eq $d.Until -or $todayDate -le $d.Until) { continue }
        }
        $selected = $c
        $sameVendorFallback = $true
        break
    }
}
if ($null -eq $selected) {
    $details = @($skipped | ForEach-Object { "skipped: $($_.Model) $($_.Reason)" })
    Write-Error ("models.ps1: 角色 $effectiveRole 无可用候选" + $(if ($details.Count) { "`n" + ($details -join "`n") } else { '（候选列表为空）' })) -ErrorAction Continue
    exit 3
}
$option = $selected.effortOption
$effectiveEffort = $selected.effort
$options = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::OrdinalIgnoreCase)
if ($option) { $options[$option] = $effectiveEffort }
if ($selected.Contains('options')) {
    foreach ($key in $selected.options.psbase.Keys) { $options[$key] = $selected.options[$key] }
}
$selectedFields = @{ provider = $selected.provider; model = $selected.model; role = $effectiveRole }
$activeOverrides = [Collections.Generic.List[object]]::new()
foreach ($rule in $optionOverrides) {
    if ($null -ne $rule.Expires -and -not ($nowTime -lt $rule.Expires)) { continue }
    $mismatches = @($rule.Conditions.Keys | Where-Object {
        -not [string]::Equals($rule.Conditions[$_], $selectedFields[$_], [StringComparison]::OrdinalIgnoreCase)
    })
    if ($mismatches.Count) { continue }
    foreach ($key in $rule.Options.psbase.Keys) { $options[$key] = $rule.Options[$key] }
    if ($option -and $rule.Options[$option] -is [string]) {
        $effectiveEffort = $rule.Options[$option]
    }
    $activeOverrides.Add([ordered]@{ Until = $rule.Until; Reason = $rule.Reason; Options = $rule.Options })
}
if ($Json) {
    [string]$outRole = if ($aliasFrom) { $effectiveRole } else { $Role }
    $result = [ordered]@{
        Role = $outRole; AliasFrom = $aliasFrom; Provider = [string]$selected.provider; Model = [string]$selected.model; Vendor = [string]$selected.vendor
        Effort = $effectiveEffort; EffortOption = $option; Parallel = $parallel; SameVendorFallback = $sameVendorFallback
        Skipped = $skipped.ToArray(); Options = $options; ActiveOverrides = $activeOverrides.ToArray()
    }
    # 直接序列化数字的 JsonElement，保留 JSON 数值和原有精度。
    $jsonSettings = [System.Text.Json.JsonSerializerOptions]@{
        WriteIndented = $true
        Encoder = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
    }
    [System.Text.Json.JsonSerializer]::Serialize($result, $result.GetType(), $jsonSettings)
} else {
    "$($selected.provider) $($selected.model) $effectiveEffort"
    if ($aliasFrom) { "alias: $aliasFrom -> $effectiveRole" }
    if ([string]::Equals($parallel, 'active', [StringComparison]::Ordinal)) { 'parallel: active' }
    if ($sameVendorFallback) { 'fallback: same vendor' }
    if ($options.psbase.Count -gt [int][bool]$option -or $activeOverrides.Count) {
        "options: $(Format-Options $options)"
        foreach ($rule in $activeOverrides) {
            "override: $(Format-Options $rule.Options)$(if ($rule.Until) { ' 至 ' + $rule.Until })$(if ($rule.Reason) { '：' + $rule.Reason })"
        }
    }
    foreach ($s in $skipped) { "skipped: $($s.Model) $($s.Reason)" }
}
exit 0
