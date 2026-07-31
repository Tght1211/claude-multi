#Requires -Version 5.1
# ccm.ps1 — Claude-Code Multi-provider manager (PowerShell 版独立 CLI)
# `use`/`unuse`/`reload` 由 init.ps1 里的会话函数处理 (它们必须运行在当前会话)。
# 本脚本只被调用、不被点源, 所以 exit 是安全的。
param(
    [Parameter(Position = 0)][string]$Command = 'help',
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)][string[]]$Rest = @()
)

. (Join-Path $PSScriptRoot 'ccm-lib.ps1')

function Invoke-CcmList {
    $paths = Get-CcmPaths
    $names = @(Get-CcmProviderNames)
    if ($names.Count -eq 0) {
        Write-Host '📭 还没有配置任何供应商。运行 ccm add <名称> 添加一个'
        return 0
    }
    $active = $env:CCM_ACTIVE_PROVIDER
    Write-Host ('{0,-20} {1,-55} {2}' -f '供应商', 'BASE_URL', '模型')
    Write-Host ('{0,-20} {1,-55} {2}' -f '--------', '--------', '-----')
    foreach ($name in $names) {
        $vars = Get-CcmEnvFile (Join-Path $paths.ProvidersDir "$name.env")
        $url = $vars['ANTHROPIC_BASE_URL']
        $model = $vars['ANTHROPIC_MODEL']
        if ($name -eq $active) {
            Write-Host '✓ ' -ForegroundColor Green -NoNewline
            Write-Host ('{0,-19}' -f $name) -ForegroundColor White -NoNewline
            Write-Host (' {0,-55} {1}' -f $url, $model)
        } else {
            Write-Host ('  {0,-19} {1,-55} {2}' -f $name, $url, $model)
        }
    }
    Write-Host ''
    if ($active) {
        Write-Host "✓ 当前终端激活: $active" -ForegroundColor Green
    } else {
        Write-Host '当前终端没有激活供应商 — claude 将使用 ~/.claude/settings.json' -ForegroundColor DarkGray
    }
    return 0
}

function Invoke-CcmWhich {
    if ($env:CCM_ACTIVE_PROVIDER) {
        Write-Host $env:CCM_ACTIVE_PROVIDER
        return 0
    }
    Write-Host '<未激活，回退到 ~/.claude/settings.json>'
    return 1
}

function Invoke-CcmAdd {
    param([string]$Name)
    if (-not $Name) { $Name = Read-CcmLine '供应商名称 (如 deepseek, kimi)' }
    if (-not (Test-CcmValidName $Name)) {
        Write-Host "ccm: 无效名称 '$Name' (只允许字母、数字、_ -)" -ForegroundColor Red
        return 2
    }
    $paths = Get-CcmPaths
    $f = Join-Path $paths.ProvidersDir "$Name.env"
    if (Test-Path $f) {
        Write-Host "ccm: $f 已存在 (用 'ccm edit $Name' 编辑)" -ForegroundColor Red
        return 1
    }
    $baseUrl = Read-CcmLine 'ANTHROPIC_BASE_URL  '
    $token   = Read-CcmLine 'ANTHROPIC_AUTH_TOKEN'
    $model   = Read-CcmLine 'ANTHROPIC_MODEL     '
    $vars = [ordered]@{
        ANTHROPIC_AUTH_TOKEN          = $token
        ANTHROPIC_BASE_URL            = $baseUrl
        ANTHROPIC_MODEL               = $model
        ANTHROPIC_DEFAULT_HAIKU_MODEL = $model
        ANTHROPIC_DEFAULT_OPUS_MODEL  = $model
        ANTHROPIC_DEFAULT_SONNET_MODEL = $model
    }
    $today = Get-Date -Format 'yyyy-MM-dd'
    if (-not (Set-CcmEnvFile -Path $f -Comment "$Name (ccm add 创建于 $today)" -Vars $vars)) {
        return 1
    }
    Write-Host "📝 $f"
    Write-Host "🚀 ccm reload → claude-$Name"
    return 0
}

function Invoke-CcmClone {
    param([string]$Source, [string]$Name)
    if (-not $Source) {
        Write-Host '用法: ccm clone <源供应商> <新名称>' -ForegroundColor Red
        return 2
    }
    $paths = Get-CcmPaths
    $sf = Join-Path $paths.ProvidersDir "$Source.env"
    if (-not (Test-Path $sf)) {
        Write-Host "ccm: 供应商 '$Source' 不存在 ($sf)" -ForegroundColor Red
        return 1
    }
    if (-not $Name) { $Name = Read-CcmLine '新供应商名称' }
    if (-not (Test-CcmValidName $Name)) {
        Write-Host "ccm: 无效名称 '$Name' (只允许字母、数字、_ -)" -ForegroundColor Red
        return 2
    }
    $f = Join-Path $paths.ProvidersDir "$Name.env"
    if (Test-Path $f) {
        Write-Host "ccm: $f 已存在 (用 'ccm edit $Name' 编辑)" -ForegroundColor Red
        return 1
    }

    $srcVars = Get-CcmEnvFile $sf
    $oldToken = $srcVars['ANTHROPIC_AUTH_TOKEN']
    $oldModel = $srcVars['ANTHROPIC_MODEL']
    $oldBase = $oldModel -replace '\[.*$', ''

    Write-Host "📇 克隆 $Source → $Name (BASE_URL 等其余配置原样保留)"
    Write-Host ''

    Write-Host "🔑 新 key    (当前: $(Get-CcmMaskedToken $oldToken))"
    $newToken = Read-CcmHiddenLine '   直接回车沿用原 key，或输入新 key'
    $tokenKept = -not $newToken
    if ($tokenKept) { $newToken = $oldToken }

    Write-Host "🤖 新模型名  (当前: $oldModel)"
    $newModel = Read-CcmLine '   直接回车沿用原模型，或输入新模型名'
    $modelKept = -not $newModel
    if ($modelKept) { $newModel = $oldModel }
    $newBase = $newModel -replace '\[.*$', ''

    $vars = [ordered]@{}
    foreach ($k in $srcVars.Keys) {
        $v = $srcVars[$k]
        if ($k -eq 'ANTHROPIC_AUTH_TOKEN') {
            $v = $newToken
        } elseif ($oldBase -and $oldBase -ne $newBase) {
            # 字面替换 (String.Replace 非正则), 保留 [1M] 等后缀
            $v = $v.Replace($oldBase, $newBase)
        }
        $vars[$k] = $v
    }

    $today = Get-Date -Format 'yyyy-MM-dd'
    if (-not (Set-CcmEnvFile -Path $f -Comment "$Name (从 $Source 克隆, $today)" -Vars $vars)) {
        return 1
    }
    Write-Host "📝 $f"
    if ($tokenKept) {
        Write-Host '   🔑 key : 沿用原值'
    } else {
        Write-Host "   🔑 key : 已替换 ($(Get-CcmMaskedToken $newToken))"
    }
    if ($modelKept) {
        Write-Host "   🤖 模型: 沿用原值 ($oldModel)"
    } else {
        Write-Host "   🤖 模型: $oldBase → $newBase"
    }
    Write-Host "🚀 ccm reload → claude-$Name"
    return 0
}

function Invoke-CcmImport {
    param([string]$Name, [string]$Source)
    # `ccm import -` 里 '-' 是 stdin 来源, 不是名称
    if ($Name -eq '-' -and -not $Source) {
        $Source = '-'
        $Name = ''
    }
    $paths = Get-CcmPaths

    $jsonInput = ''
    if ($Source -eq '-' -or (-not $Source -and [Console]::IsInputRedirected)) {
        $jsonInput = [Console]::In.ReadToEnd()
        $Source = 'stdin'
    } elseif ($Source -and (Test-Path $Source)) {
        $jsonInput = [IO.File]::ReadAllText($Source)
    } elseif ($Source) {
        $jsonInput = $Source
        $Source = '参数'
    } elseif (Test-Path $paths.SettingsJson) {
        $jsonInput = [IO.File]::ReadAllText($paths.SettingsJson)
        $Source = 'settings.json'
    } else {
        Write-Host 'ccm import: 没有输入' -ForegroundColor Red
        Write-Host "用法: ccm import [名称] [file.json | '{...}' | -]" -ForegroundColor Red
        return 2
    }

    $d = $null
    try {
        $d = $jsonInput | ConvertFrom-Json
    } catch {
        # 容忍粘贴内容前后的多余字符: 截取第一个 { 到最后一个 } 再试
        $start = $jsonInput.IndexOf('{')
        $end = $jsonInput.LastIndexOf('}')
        if ($start -ge 0 -and $end -gt $start) {
            try { $d = $jsonInput.Substring($start, $end - $start + 1) | ConvertFrom-Json } catch { $d = $null }
        }
    }
    if ($null -eq $d) {
        Write-Host 'ccm: 找不到有效的 JSON env 对象' -ForegroundColor Red
        return 1
    }
    $envObj = $d
    if ($null -ne $d -and $null -ne $d.env) { $envObj = $d.env }
    $pairs = [ordered]@{}
    if ($null -ne $envObj) {
        foreach ($prop in ($envObj.PSObject.Properties | Sort-Object Name)) {
            if ($prop.Value -is [string] -and (Test-CcmAllowedEnvVar $prop.Name)) {
                $pairs[$prop.Name] = $prop.Value
            }
        }
    }
    if ($pairs.Count -eq 0) {
        Write-Host 'ccm: 输入中没有找到 env 变量' -ForegroundColor Red
        return 1
    }

    if (-not $Name) {
        $suggested = Get-CcmSuggestedName $pairs['ANTHROPIC_BASE_URL']
        if ($suggested) {
            $Name = Read-CcmLine "供应商名称 [$suggested]"
            if (-not $Name) { $Name = $suggested }
        } else {
            $Name = Read-CcmLine '供应商名称'
        }
    }
    if (-not (Test-CcmValidName $Name)) {
        Write-Host "ccm: 无效名称 '$Name'" -ForegroundColor Red
        return 2
    }

    $f = Join-Path $paths.ProvidersDir "$Name.env"
    $today = Get-Date -Format 'yyyy-MM-dd'
    if (-not (Set-CcmEnvFile -Path $f -Comment "$Name (从 $Source 导入, $today)" -Vars $pairs)) {
        return 1
    }
    Write-Host "📝 $f"
    Write-Host "🚀 ccm reload → claude-$Name"
    return 0
}

function Invoke-CcmSync {
    param([string[]]$SyncArgs = @())
    $Name = ''
    $clearAfter = $false
    foreach ($a in $SyncArgs) {
        if ($a -eq '--clear') { $clearAfter = $true } else { $Name = $a }
    }

    if (-not (Test-CcmSettingsEnv)) {
        Write-Host '✅ settings.json env 已为空，无需同步'
        return 0
    }

    $raw = Get-CcmSettingsEnvPairs
    $pairs = [ordered]@{}
    foreach ($k in $raw.Keys) {
        if (Test-CcmAllowedEnvVar $k) { $pairs[$k] = $raw[$k] }
    }
    if ($pairs.Count -eq 0) {
        Write-Host 'ccm: settings.json 中没有 env 变量' -ForegroundColor Red
        return 1
    }

    if (-not $Name) {
        $suggested = Get-CcmSuggestedName $pairs['ANTHROPIC_BASE_URL']
        if ($suggested) {
            $Name = Read-CcmLine "供应商名称 [$suggested]"
            if (-not $Name) { $Name = $suggested }
        } else {
            $Name = Read-CcmLine '供应商名称'
        }
    }
    if (-not (Test-CcmValidName $Name)) {
        Write-Host "ccm: 无效名称 '$Name'" -ForegroundColor Red
        return 2
    }

    $f = Join-Path (Get-CcmPaths).ProvidersDir "$Name.env"
    $today = Get-Date -Format 'yyyy-MM-dd'
    if (-not (Set-CcmEnvFile -Path $f -Comment "$Name (从 settings.json 导入, $today)" -Vars $pairs)) {
        return 1
    }
    Write-Host "📝 $f"
    Write-Host "🚀 ccm reload → claude-$Name"

    if ($clearAfter) {
        if (Clear-CcmSettingsEnv) {
            Write-Host '✅ settings.json env 已清空'
        } else {
            Write-Host '❌ 清空失败' -ForegroundColor Red
        }
    } else {
        Write-Host '💡 加 --clear 可同时清空 settings.json env'
    }
    return 0
}

function Invoke-CcmPreset {
    param([string]$Preset, [string]$Name)
    if (-not $Preset) {
        Write-Host '📦 可用预设:' -ForegroundColor White
        Write-Host ''
        Write-Host '  official     官方 Claude — 仅代理配置 (直连官方时自动注入)'
        Write-Host ''
        Write-Host '  deepseek     DeepSeek — deepseek-chat'
        Write-Host '  openrouter   OpenRouter — Claude Sonnet/Opus/Haiku 聚合'
        Write-Host '  dashscope    阿里云百炼 DashScope — qwen3.7-max / qwen3.6-plus / qwen3.6-flash'
        Write-Host '  kimi         Kimi / 月之暗面 — moonshot-v1 系列'
        Write-Host '  kimi-1m      Kimi K2.5 Turbo — 1M 上下文 (coding 端点)'
        Write-Host '  mimo         小米 MIMO — mimo-v2.5-pro'
        Write-Host '  minimax      MiniMax — abab 系列'
        Write-Host ''
        Write-Host '用法: ccm preset <预设名> [供应商名]'
        Write-Host ''
        Write-Host '示例:'
        Write-Host '  ccm preset deepseek                # 查看配置内容'
        Write-Host '  ccm preset dashscope ds            # 创建 ds.env'
        return 0
    }

    $vars = $null
    switch -Wildcard ($Preset) {
        'official' {
            $proxy = $env:CCM_PROXY
            if (-not $proxy) {
                $proxy = Read-CcmLine '代理地址 [http://127.0.0.1:7897]'
                if (-not $proxy) { $proxy = 'http://127.0.0.1:7897' }
            }
            $socks = $proxy
            if ($proxy -like 'http://*') { $socks = 'socks5://' + $proxy.Substring(7) }
            $vars = [ordered]@{
                HTTP_PROXY   = $proxy
                HTTPS_PROXY  = $proxy
                SOCKS5_PROXY = $socks
            }
        }
        'deepseek' {
            $vars = [ordered]@{
                ANTHROPIC_AUTH_TOKEN           = 'YOUR_DEEPSEEK_KEY_HERE'
                ANTHROPIC_BASE_URL             = 'https://api.deepseek.com/anthropic'
                ANTHROPIC_MODEL                = 'deepseek-chat'
                ANTHROPIC_DEFAULT_SONNET_MODEL = 'deepseek-chat'
                ANTHROPIC_DEFAULT_OPUS_MODEL   = 'deepseek-chat'
                ANTHROPIC_DEFAULT_HAIKU_MODEL  = 'deepseek-chat'
            }
        }
        'openrouter' {
            $vars = [ordered]@{
                ANTHROPIC_AUTH_TOKEN           = 'sk-or-v1-YOUR_OPENROUTER_KEY_HERE'
                ANTHROPIC_BASE_URL             = 'https://openrouter.ai/api/anthropic'
                ANTHROPIC_MODEL                = 'anthropic/claude-sonnet-4.6'
                ANTHROPIC_DEFAULT_SONNET_MODEL = 'anthropic/claude-sonnet-4.6'
                ANTHROPIC_DEFAULT_OPUS_MODEL   = 'anthropic/claude-opus-4.7'
                ANTHROPIC_DEFAULT_HAIKU_MODEL  = 'anthropic/claude-haiku-4.5'
            }
        }
        'dashscope' {
            $vars = [ordered]@{
                ANTHROPIC_AUTH_TOKEN           = 'YOUR_DASHSCOPE_KEY_HERE'
                ANTHROPIC_BASE_URL             = 'https://dashscope.aliyuncs.com/apps/anthropic'
                ANTHROPIC_MODEL                = 'qwen3.6-plus'
                ANTHROPIC_DEFAULT_SONNET_MODEL = 'qwen3.6-plus'
                ANTHROPIC_DEFAULT_OPUS_MODEL   = 'qwen3.7-max'
                ANTHROPIC_DEFAULT_HAIKU_MODEL  = 'qwen3.6-flash'
            }
        }
        'kimi' {
            $vars = [ordered]@{
                ANTHROPIC_AUTH_TOKEN           = 'YOUR_KIMI_KEY_HERE'
                ANTHROPIC_BASE_URL             = 'https://api.moonshot.cn/anthropic'
                ANTHROPIC_MODEL                = 'moonshot-v1-32k'
                ANTHROPIC_DEFAULT_SONNET_MODEL = 'moonshot-v1-32k'
                ANTHROPIC_DEFAULT_OPUS_MODEL   = 'moonshot-v1-128k'
                ANTHROPIC_DEFAULT_HAIKU_MODEL  = 'moonshot-v1-8k'
            }
        }
        'kimi-1[mM]' {
            $vars = [ordered]@{
                ANTHROPIC_AUTH_TOKEN           = 'YOUR_KIMI_KEY_HERE'
                ANTHROPIC_BASE_URL             = 'https://api.kimi.com/coding/anthropic'
                ANTHROPIC_MODEL                = 'kimi-k2.5-turbo-preview'
                ANTHROPIC_SMALL_FAST_MODEL     = 'kimi-k2.5-turbo-preview'
                ANTHROPIC_DEFAULT_SONNET_MODEL = 'kimi-k2.5-turbo-preview'
                ANTHROPIC_DEFAULT_OPUS_MODEL   = 'kimi-k2.5-turbo-preview'
                ANTHROPIC_DEFAULT_HAIKU_MODEL  = 'kimi-k2.5-turbo-preview'
            }
        }
        'mimo' {
            $vars = [ordered]@{
                ANTHROPIC_AUTH_TOKEN           = 'YOUR_MIMO_KEY_HERE'
                ANTHROPIC_BASE_URL             = 'https://token-plan-cn.xiaomimimo.com/anthropic'
                ANTHROPIC_MODEL                = 'mimo-v2.5-pro'
                ANTHROPIC_DEFAULT_SONNET_MODEL = 'mimo-v2.5-pro'
                ANTHROPIC_DEFAULT_OPUS_MODEL   = 'mimo-v2.5-pro'
                ANTHROPIC_DEFAULT_HAIKU_MODEL  = 'mimo-v2.5-pro'
            }
        }
        'minimax' {
            $vars = [ordered]@{
                ANTHROPIC_AUTH_TOKEN           = 'YOUR_MINIMAX_KEY_HERE'
                ANTHROPIC_BASE_URL             = 'https://api.minimax.chat/anthropic'
                ANTHROPIC_MODEL                = 'abab6.5-chat'
                ANTHROPIC_DEFAULT_SONNET_MODEL = 'abab6.5-chat'
                ANTHROPIC_DEFAULT_OPUS_MODEL   = 'abab6.5-chat'
                ANTHROPIC_DEFAULT_HAIKU_MODEL  = 'abab5.5-chat'
            }
        }
        default {
            Write-Host "ccm: 未知预设 '$Preset'" -ForegroundColor Red
            Write-Host "运行 'ccm preset' 查看可用预设" -ForegroundColor Red
            return 1
        }
    }

    if ($Name) {
        if (-not (Test-CcmValidName $Name)) {
            Write-Host "ccm: 无效名称 '$Name'" -ForegroundColor Red
            return 2
        }
        $f = Join-Path (Get-CcmPaths).ProvidersDir "$Name.env"
        $today = Get-Date -Format 'yyyy-MM-dd'
        if (Set-CcmEnvFile -Path $f -Comment "$Name (从 preset:$Preset 导入, $today)" -Vars $vars) {
            Write-Host "📝 $f"
            return 0
        }
        return 1
    }

    foreach ($k in $vars.Keys) {
        Write-Host "export $k=`"$($vars[$k])`""
    }
    return 0
}

function Invoke-CcmEdit {
    param([string]$Name)
    if (-not $Name) {
        Write-Host '用法: ccm edit <供应商名>' -ForegroundColor Red
        return 2
    }
    $f = Join-Path (Get-CcmPaths).ProvidersDir "$Name.env"
    if (-not (Test-Path $f)) {
        Write-Host "ccm: 供应商 '$Name' 不存在 ($f)" -ForegroundColor Red
        return 1
    }
    $editor = $env:EDITOR
    if (-not $editor) { $editor = 'notepad' }
    $parts = $editor -split ' ', 2
    if ($parts.Count -eq 2) {
        & $parts[0] $parts[1] $f
    } else {
        & $parts[0] $f
    }
    return 0
}

function Invoke-CcmCat {
    param([string]$Name)
    if (-not $Name) {
        Write-Host '用法: ccm cat <供应商名>' -ForegroundColor Red
        return 2
    }
    $f = Join-Path (Get-CcmPaths).ProvidersDir "$Name.env"
    if (-not (Test-Path $f)) {
        Write-Host "ccm: 供应商 '$Name' 不存在 ($f)" -ForegroundColor Red
        return 1
    }
    Write-Host "📄 $Name ($f)"
    Write-Host ''
    $vars = Get-CcmEnvFile $f
    foreach ($k in $vars.Keys) {
        Write-Host ('  {0,-40} {1}' -f $k, $vars[$k])
    }
    return 0
}

function Invoke-CcmRemove {
    param([string]$Name)
    if (-not $Name) {
        Write-Host '用法: ccm rm <供应商名>' -ForegroundColor Red
        return 2
    }
    $f = Join-Path (Get-CcmPaths).ProvidersDir "$Name.env"
    if (-not (Test-Path $f)) {
        Write-Host "ccm: 供应商 '$Name' 不存在 ($f)" -ForegroundColor Red
        return 1
    }
    $ans = Read-CcmLine "确认删除 ${f}? [y/N]"
    if ($ans -in @('y', 'Y', 'yes', 'YES')) {
        Remove-Item $f
        Write-Host "ccm: 🗑️  已删除 $f"
    } else {
        Write-Host 'ccm: 已取消'
    }
    return 0
}

function Invoke-CcmStatus {
    $paths = Get-CcmPaths
    $proxyOn = Test-Path (Join-Path $paths.Home '.proxy_on')
    $checkOff = Test-Path (Join-Path $paths.Home '.no_proxy_check')

    Write-Host '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
    Write-Host '  ccm status' -ForegroundColor White
    Write-Host '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
    Write-Host ''

    if ($proxyOn) {
        Write-Host '  🛡️   官方代理保护    ' -NoNewline
        Write-Host '已开启' -ForegroundColor Green
    } else {
        Write-Host '  🔓  官方代理保护    ' -NoNewline
        Write-Host '未开启  ccm proxy on' -ForegroundColor DarkGray
    }

    if ($checkOff) {
        Write-Host '  🔍  代理端口检测    ' -NoNewline
        Write-Host '已关闭  ccm proxy check on' -ForegroundColor DarkGray
    } else {
        Write-Host '  🔍  代理端口检测    ' -NoNewline
        Write-Host '已开启' -ForegroundColor Green
    }

    if ($env:CCM_ACTIVE_PROVIDER) {
        Write-Host '  📡  当前供应商      ' -NoNewline
        Write-Host $env:CCM_ACTIVE_PROVIDER -ForegroundColor Green
    } else {
        Write-Host '  📡  当前供应商      ' -NoNewline
        Write-Host '无 (直连 claude)' -ForegroundColor DarkGray
    }

    $officialEnv = Join-Path $paths.ProvidersDir 'official.env'
    if (Test-Path $officialEnv) {
        $ov = Get-CcmEnvFile $officialEnv
        $hp = $ov['HTTP_PROXY']
        $hsp = $ov['HTTPS_PROXY']
        $sp = $ov['SOCKS5_PROXY']
        Write-Host '  📄  official.env    ' -NoNewline
        Write-Host '已配置' -ForegroundColor Green
        if ($hp)  { Write-Host "                      HTTP_PROXY   $hp" -ForegroundColor DarkGray }
        if ($hsp) { Write-Host "                      HTTPS_PROXY  $hsp" -ForegroundColor DarkGray }
        if ($sp)  { Write-Host "                      SOCKS5_PROXY $sp" -ForegroundColor DarkGray }

        $checkUrl = if ($hsp) { $hsp } else { $hp }
        if ($checkUrl) {
            $target = Get-CcmProxyTarget $checkUrl
            if ($target) {
                if (Test-CcmTcpPort $target.Host $target.Port) {
                    Write-Host '  🔌  代理端口        ' -NoNewline
                    Write-Host "$($target.Host):$($target.Port) 可达 ✓" -ForegroundColor Green
                } else {
                    Write-Host '  🔌  代理端口        ' -NoNewline
                    Write-Host "$($target.Host):$($target.Port) 不可达 ✗" -ForegroundColor Red
                }
            }
        }
    } else {
        Write-Host '  📄  official.env    ' -NoNewline
        Write-Host '未配置  ccm proxy set <URL>' -ForegroundColor DarkGray
    }

    if (Test-Path $paths.SettingsJson) {
        if (Test-CcmSettingsEnv) {
            Write-Host '  📋  settings.json   ' -NoNewline
            Write-Host 'env 非空 ⚠️  可能覆盖 ccm' -ForegroundColor Yellow
        } else {
            Write-Host '  📋  settings.json   ' -NoNewline
            Write-Host 'env 为空 ✓' -ForegroundColor Green
        }
    } else {
        Write-Host '  📋  settings.json   ' -NoNewline
        Write-Host '不存在' -ForegroundColor DarkGray
    }

    Write-Host ''
    Write-Host '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
    return 0
}

function Invoke-CcmDoctor {
    $paths = Get-CcmPaths
    $ok = $true
    Write-Host '🏥 claude-multi 体检' -ForegroundColor White
    Write-Host ''

    $claudeCmd = Find-RealClaude
    if ($claudeCmd) {
        Write-Host "  ✅ 找到 claude: $($claudeCmd.Source)"
    } else {
        Write-Host '  ❌ 未找到 claude — 请先安装 Claude Code'
        $ok = $false
    }

    if (Test-Path $paths.SettingsJson) {
        if (Test-CcmSettingsEnv) {
            $keys = @((Get-CcmSettingsEnvPairs).Keys) -join ', '
            Write-Host "  ⚠️  $($paths.SettingsJson) 的 'env' 块非空。" -ForegroundColor Yellow
            Write-Host "      冲突的 key: $keys"
            Write-Host '      这些值会覆盖 ccm 在会话中设置的任何内容。'
            Write-Host '      🛠️  修复: 运行 ccm sync 自动同步并清空'
            $ok = $false
        } else {
            Write-Host "  ✅ $($paths.SettingsJson) 没有 'env' 块 (会话 env 会生效)"
        }
    } else {
        Write-Host "  ✅ 没有 $($paths.SettingsJson) (会话 env 会生效)"
    }

    $names = @(Get-CcmProviderNames)
    $bad = 0
    foreach ($name in $names) {
        $f = Join-Path $paths.ProvidersDir "$name.env"
        $lineNo = 0
        foreach ($line in [IO.File]::ReadAllLines($f)) {
            $lineNo++
            $t = $line.Trim()
            if ($t -eq '' -or $t.StartsWith('#')) { continue }
            if ($t -notmatch '^(export\s+)?[A-Za-z_][A-Za-z0-9_]*=') {
                Write-Host "  ❌ $f 第 $lineNo 行格式无效: $t"
                $bad++
                break
            }
        }
    }
    if ($names.Count -eq 0) {
        Write-Host '  ⚠️  还没有配置供应商 — 用 ccm add <名称> 添加' -ForegroundColor Yellow
    } elseif ($bad -eq 0) {
        Write-Host "  ✅ $($names.Count) 个供应商文件，格式全部正常"
    } else {
        $ok = $false
    }

    Write-Host ''
    if ($env:CCM_ACTIVE_PROVIDER) {
        Write-Host "  🟢 当前会话激活: $($env:CCM_ACTIVE_PROVIDER)" -ForegroundColor Green
        $url = if ($env:ANTHROPIC_BASE_URL) { $env:ANTHROPIC_BASE_URL } else { '<未设置>' }
        $model = if ($env:ANTHROPIC_MODEL) { $env:ANTHROPIC_MODEL } else { '<未设置>' }
        Write-Host "  ANTHROPIC_BASE_URL = $url"
        Write-Host "  ANTHROPIC_MODEL    = $model"
        Write-Host "  ANTHROPIC_AUTH_TOKEN = $(Get-CcmMaskedToken $env:ANTHROPIC_AUTH_TOKEN)"
    } else {
        Write-Host '当前会话没有激活供应商。使用: ccm use <名称>' -ForegroundColor DarkGray
    }

    if ($ok) { return 0 } else { return 1 }
}

function Invoke-CcmUpdate {
    param([string]$Target = 'latest')
    $paths = Get-CcmPaths

    if (-not (Test-Path (Join-Path $paths.Home '.git'))) {
        Write-Host "ccm: $($paths.Home) 不是 git 仓库，无法更新" -ForegroundColor Red
        Write-Host '     请重新安装: irm <install.ps1 地址> | iex' -ForegroundColor Red
        return 1
    }

    $current = & git -C $paths.Home describe --tags --always 2>$null
    if (-not $current) { $current = 'unknown' }
    Write-Host "当前版本: $current" -ForegroundColor White
    Write-Host ''

    Write-Host '拉取远程更新...'
    & git -C $paths.Home fetch origin --tags --quiet 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host 'ccm: git fetch 失败' -ForegroundColor Red
        return 1
    }

    $checkoutRef = ''
    if ($Target -eq 'latest' -or -not $Target) {
        $checkoutRef = 'origin/main'
        Write-Host '目标: 最新版本 (main)'
    } else {
        & git -C $paths.Home rev-parse "refs/tags/$Target" 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $checkoutRef = "refs/tags/$Target"
            Write-Host "目标: 版本 $Target"
        } else {
            & git -C $paths.Home rev-parse "origin/$Target" 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $checkoutRef = "origin/$Target"
                Write-Host "目标: 分支 $Target"
            } else {
                Write-Host "ccm: 找不到版本或分支 '$Target'" -ForegroundColor Red
                return 1
            }
        }
    }

    & git -C $paths.Home checkout $checkoutRef --quiet 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host 'ccm: git checkout 失败' -ForegroundColor Red
        return 1
    }
    $newVersion = & git -C $paths.Home describe --tags --always 2>$null
    if (-not $newVersion) { $newVersion = $Target }
    Write-Host ''
    Write-Host "✓ 已更新: $current → $newVersion" -ForegroundColor Green
    Write-Host ''
    Write-Host '开个新终端生效，或重新点源 init.ps1'
    return 0
}

function Invoke-CcmHelp {
    @'
ccm — 按终端窗口管理 Claude Code 供应商环境变量 (PowerShell 版)

推荐用法 (最快上手)
  claude-<名称> [参数]  一键用指定供应商启动 claude (推荐!)
                        启动前自动检测 settings.json 冲突并提示同步
  示例:
    claude-deepseek              启动 claude 走 deepseek
    claude-dashscope -p "hi"     一次性提问
    claude-official              走官方 + 代理

代理保护 (直连官方时自动注入代理，防止封号)
  ccm proxy on              开启官方代理保护
  ccm proxy off             关闭官方代理保护
  ccm proxy set <URL>       设置代理地址 (创建/更新 official.env)
  ccm proxy check on|off    开启/关闭代理端口检测
  ccm proxy status          查看代理保护开关状态
  ccm status                一览全部状态: 开关、provider、代理、端口

供应商管理
  ccm use <名称>        把当前终端切到指定供应商 (env 注入当前会话)
  ccm unuse             清除当前终端的 env (回退到 ~/.claude/settings.json)
  ccm list / ls         列出所有供应商，✓ 标记当前终端在用的
  ccm which             打印当前终端的供应商名称
  ccm add [名称]        交互式创建供应商 .env 文件 (输入 3 个值)
  ccm clone <源> <新名>  复制已有供应商，快速替换 AUTH_TOKEN 和模型名
  ccm import [名称]     从 JSON 文件 / stdin / 粘贴的 JSON 导入
      [文件|json|-]
  ccm preset [预设名]   从内置预设输出配置 / 直接创建供应商
      [供应商名]
  ccm sync [名称]       从 settings.json 导入 env 为供应商 (不自动清空)
      [--clear]         加 --clear 同时清空 settings.json env
  ccm edit <名称>       用 $EDITOR 打开供应商的 .env 文件 (默认 notepad)
  ccm cat <名称>        查看供应商配置
  ccm rm <名称>         删除供应商 .env 文件
  ccm reload            新增/编辑 .env 后重新生成 claude-<名称> 函数
  ccm doctor            体检: 检测 settings.json 冲突、路径、语法等
  ccm update [版本]     更新 ccm (latest / v0.7.0 等)

内置预设 (ccm preset <预设名> [供应商名])
  official     官方 Claude — 仅代理配置 (直连官方时自动注入)
  deepseek     DeepSeek — deepseek-chat
  openrouter   OpenRouter — Claude Sonnet/Opus/Haiku 聚合
  dashscope    阿里云百炼 — qwen3.7-max / qwen3.6-plus / qwen3.6-flash
  kimi         Kimi / 月之暗面 — moonshot-v1 系列
  kimi-1m      Kimi K2.5 Turbo — 1M 上下文 (coding 端点)
  mimo         小米 MIMO — mimo-v2.5-pro
  minimax      MiniMax — abab 系列

示例
  ccm proxy set http://127.0.0.1:7897  # 设置代理地址
  ccm preset deepseek ds               # 从预设创建 ds.env
  ccm clone 9k6u4c ab12cd              # 复制配置, 只换 key 和模型名
  ccm sync mo                          # 从 settings.json 导入为 mo
  ccm sync --clear                     # 导入 + 清空 settings.json env

配置目录
  ~/.claude-multi/providers/<名称>.env

提示
  - use/unuse/reload/proxy 需要在 PowerShell 会话中运行 (点源 init.ps1 后可用)
  - cmd.exe 用户可用 ccm.cmd 运行独立命令 (list/add/sync 等)
'@ | Write-Host
    return 0
}

# ---- dispatch ---------------------------------------------------------------

$a0 = if ($Rest.Count -ge 1) { $Rest[0] } else { '' }
$a1 = if ($Rest.Count -ge 2) { $Rest[1] } else { '' }

$code = switch -Wildcard ($Command) {
    'list'           { Invoke-CcmList }
    'ls'             { Invoke-CcmList }
    'which'          { Invoke-CcmWhich }
    'add'            { Invoke-CcmAdd -Name $a0 }
    'clone'          { Invoke-CcmClone -Source $a0 -Name $a1 }
    'cp'             { Invoke-CcmClone -Source $a0 -Name $a1 }
    'import'         { Invoke-CcmImport -Name $a0 -Source $a1 }
    'sync'           { Invoke-CcmSync -SyncArgs $Rest }
    'preset'         { Invoke-CcmPreset -Preset $a0 -Name $a1 }
    'edit'           { Invoke-CcmEdit -Name $a0 }
    'cat'            { Invoke-CcmCat -Name $a0 }
    'show'           { Invoke-CcmCat -Name $a0 }
    'rm'             { Invoke-CcmRemove -Name $a0 }
    'remove'         { Invoke-CcmRemove -Name $a0 }
    'delete'         { Invoke-CcmRemove -Name $a0 }
    'doctor'         { Invoke-CcmDoctor }
    'status'         { Invoke-CcmStatus }
    'st'             { Invoke-CcmStatus }
    'update'         { Invoke-CcmUpdate -Target $a0 }
    'help'           { Invoke-CcmHelp }
    '--help'         { Invoke-CcmHelp }
    '-h'             { Invoke-CcmHelp }
    'use'            {
        Write-Host "ccm: 'use' 必须作为会话函数运行 (点源 init.ps1), 不能在独立脚本里执行。" -ForegroundColor Red
        Write-Host '     请确保 init.ps1 已在 PowerShell profile 中点源。' -ForegroundColor Red
        2
    }
    'unuse'          {
        Write-Host "ccm: 'unuse' 必须作为会话函数运行 (点源 init.ps1), 不能在独立脚本里执行。" -ForegroundColor Red
        2
    }
    'reload'         {
        Write-Host "ccm: 'reload' 必须作为会话函数运行 (点源 init.ps1), 不能在独立脚本里执行。" -ForegroundColor Red
        2
    }
    default {
        Write-Host "ccm: 未知命令 '$Command' (试试 'ccm help')" -ForegroundColor Red
        2
    }
}

exit $code
