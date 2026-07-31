# ccm-lib.ps1 — claude-multi 共享辅助函数 (PowerShell 版)
# 被 ccm.ps1 和 init.ps1 点源 (dot-source)。
# 硬规则: 本文件禁止使用 exit (点源文件中 exit 会杀掉用户会话), 错误用 return 传递。
# 兼容 Windows PowerShell 5.1: 不用 ??/?:/&& 等新语法; 文件写入一律 UTF-8 无 BOM。

function Get-CcmPaths {
    $ccmHome = if ($env:CCM_HOME) { $env:CCM_HOME } else { Join-Path $HOME '.claude-multi' }
    $providers = if ($env:CCM_PROVIDERS_DIR) { $env:CCM_PROVIDERS_DIR } else { Join-Path $ccmHome 'providers' }
    $settings = if ($env:CCM_SETTINGS_JSON) { $env:CCM_SETTINGS_JSON } else { Join-Path (Join-Path $HOME '.claude') 'settings.json' }
    [PSCustomObject]@{ Home = $ccmHome; ProvidersDir = $providers; SettingsJson = $settings }
}

function Write-CcmUtf8File {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function Get-CcmProviderNames {
    $dir = (Get-CcmPaths).ProvidersDir
    if (-not (Test-Path $dir)) { return @() }
    @(Get-ChildItem -Path $dir -Filter '*.env' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.BaseName })
}

# 解析 provider .env 文件为有序字典 (格式: export KEY="VALUE")
function Get-CcmEnvFile {
    param([Parameter(Mandatory)][string]$Path)
    $result = [ordered]@{}
    if (-not (Test-Path $Path)) { return $result }
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        $t = $line.Trim()
        if ($t -eq '' -or $t.StartsWith('#')) { continue }
        if ($t -match '^export\s+') { $t = $t -replace '^export\s+', '' }
        $idx = $t.IndexOf('=')
        if ($idx -le 0) { continue }
        $name = $t.Substring(0, $idx).Trim()
        $val = $t.Substring($idx + 1).Trim()
        if ($val.Length -ge 2) {
            if (($val.StartsWith('"') -and $val.EndsWith('"')) -or
                ($val.StartsWith("'") -and $val.EndsWith("'"))) {
                $val = $val.Substring(1, $val.Length - 2)
            }
        }
        $result[$name] = $val
    }
    return $result
}

# 写 provider .env 文件 (UTF-8 无 BOM, bash 版可交叉使用)
# 已存在时拒绝覆盖并返回 $false
function Set-CcmEnvFile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Comment,
        [System.Collections.IDictionary]$Vars
    )
    if (Test-Path $Path) {
        Write-Host "ccm: $Path 已存在 (ccm edit <名称> 或 ccm rm <名称>)" -ForegroundColor Red
        return $false
    }
    $dir = Split-Path $Path -Parent
    if ($dir -and -not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("# Provider: $Comment")
    foreach ($k in $Vars.Keys) {
        [void]$sb.AppendLine("export $k=`"$($Vars[$k])`"")
    }
    Write-CcmUtf8File -Path $Path -Text $sb.ToString()
    return $true
}

# 把 .env 注入当前会话 env
function Import-CcmEnvFile {
    param([Parameter(Mandatory)][string]$Path)
    $vars = Get-CcmEnvFile $Path
    foreach ($k in $vars.Keys) {
        Set-Item -Path "Env:$k" -Value $vars[$k]
    }
}

function Remove-CcmEnvVars {
    param([string[]]$Names)
    foreach ($n in $Names) {
        if (Test-Path "Env:$n") {
            Remove-Item "Env:$n" -ErrorAction SilentlyContinue
        }
    }
}

# import/sync 时只保留这些变量 (对齐 bash 版 _write_env_file)
function Test-CcmAllowedEnvVar {
    param([string]$Name)
    if ($Name -like 'ANTHROPIC_*' -or $Name -like 'CLAUDE_CODE_*') { return $true }
    return ($Name -in @('HTTP_PROXY','HTTPS_PROXY','SOCKS5_PROXY','ALL_PROXY','NO_PROXY',
                        'http_proxy','https_proxy','socks5_proxy','all_proxy','no_proxy'))
}

# ---- settings.json 辅助 ------------------------------------------------------

function Test-CcmSettingsEnv {
    $p = (Get-CcmPaths).SettingsJson
    if (-not (Test-Path $p)) { return $false }
    try { $raw = [IO.File]::ReadAllText($p) } catch { return $false }
    if ($raw -notmatch '"env"\s*:\s*\{') { return $false }
    try { $d = $raw | ConvertFrom-Json } catch { return $false }
    if ($null -eq $d -or $null -eq $d.env) { return $false }
    return (@($d.env.PSObject.Properties).Count -gt 0)
}

# 提取 settings.json env 块为有序字典 (按 key 排序, 对齐 bash 版)
function Get-CcmSettingsEnvPairs {
    $result = [ordered]@{}
    $p = (Get-CcmPaths).SettingsJson
    if (-not (Test-Path $p)) { return $result }
    try {
        $d = [IO.File]::ReadAllText($p) | ConvertFrom-Json
    } catch {
        return $result
    }
    if ($null -eq $d -or $null -eq $d.env) { return $result }
    foreach ($prop in ($d.env.PSObject.Properties | Sort-Object Name)) {
        if ($prop.Value -is [string]) { $result[$prop.Name] = $prop.Value }
    }
    return $result
}

# 清空 settings.json env 块为 {} (保留其余 key)
function Clear-CcmSettingsEnv {
    $p = (Get-CcmPaths).SettingsJson
    if (-not (Test-Path $p)) { return $true }
    try { $raw = [IO.File]::ReadAllText($p) } catch { return $false }

    # 优先原文替换 (env 值为扁平字符串, 无嵌套花括号时), 避免 JSON 往返破坏其他块
    $re = New-Object System.Text.RegularExpressions.Regex('"env"\s*:\s*\{[^{}]*\}')
    if ($re.IsMatch($raw)) {
        Write-CcmUtf8File -Path $p -Text $re.Replace($raw, '"env": {}', 1)
        return $true
    }
    # 兜底: 对象往返
    try {
        $d = $raw | ConvertFrom-Json
        $d | Add-Member -NotePropertyName env -NotePropertyValue ([PSCustomObject]@{}) -Force
        $json = $d | ConvertTo-Json -Depth 100
        Write-CcmUtf8File -Path $p -Text ($json + [Environment]::NewLine)
        return $true
    } catch {
        return $false
    }
}

# ---- 杂项 --------------------------------------------------------------------

function Test-CcmTcpPort {
    param([string]$Server, [int]$Port, [int]$TimeoutMs = 2000)
    $tcp = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $tcp.BeginConnect($Server, $Port, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false) -and $tcp.Connected) {
            $tcp.EndConnect($iar)
            return $true
        }
        return $false
    } catch {
        return $false
    } finally {
        $tcp.Close()
    }
}

# 从代理 URL 提取 host/port (不用 [uri], 避免 socks5:// 等 scheme 问题)
function Get-CcmProxyTarget {
    param([string]$Url)
    if ($Url -match '^[a-zA-Z0-9+.-]+://([^:/]+):(\d+)') {
        return [PSCustomObject]@{ Host = $Matches[1]; Port = [int]$Matches[2] }
    }
    return $null
}

# 解析真实的 claude 可执行文件 (排除同名的 PowerShell 函数)
function Find-RealClaude {
    foreach ($n in @('claude.exe', 'claude.cmd', 'claude.bat', 'claude')) {
        $c = Get-Command $n -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($c) { return $c }
    }
    return $null
}

function Read-CcmHiddenLine {
    param([string]$Prompt)
    # stdin 重定向时无法隐藏输入 (也无必要), 降级为读明文行 — 与 bash read -rs 行为一致
    if ([Console]::IsInputRedirected) {
        Write-Host "$Prompt`: " -NoNewline
        $line = [Console]::In.ReadLine()
        if ($null -eq $line) { return '' }
        return $line
    }
    $sec = Read-Host $Prompt -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
    }
}

# 普通行输入, stdin 重定向时容忍 EOF (返回空串而不是抛错)
function Read-CcmLine {
    param([string]$Prompt)
    if ([Console]::IsInputRedirected) {
        Write-Host "$Prompt`: " -NoNewline
        $line = [Console]::In.ReadLine()
        if ($null -eq $line) { return '' }
        return $line
    }
    return (Read-Host $Prompt)
}

function Test-CcmInteractive {
    return (-not [Console]::IsInputRedirected)
}

function Test-CcmValidName {
    param([string]$Name)
    return ($Name -match '^[A-Za-z0-9_-]+$')
}

function Get-CcmMaskedToken {
    param([string]$Token)
    if ($null -eq $Token -or $Token.Length -le 8) { return '****' }
    return $Token.Substring(0, 4) + '****' + $Token.Substring($Token.Length - 4)
}

# 从 BASE_URL 建议供应商名 (对齐 bash 版 _suggest_name)
function Get-CcmSuggestedName {
    param([string]$BaseUrl)
    switch -Wildcard ($BaseUrl) {
        '*openrouter*' { return 'openrouter' }
        '*deepseek*'   { return 'deepseek' }
        '*moonshot*'   { return 'kimi' }
        '*kimi*'       { return 'kimi' }
        '*minimax*'    { return 'minimax' }
        '*mimo*'       { return 'mimo' }
        '*xiaomi*'     { return 'mimo' }
        '*dashscope*'  { return 'dashscope' }
        default        { return '' }
    }
}
