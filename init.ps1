# init.ps1 — claude-multi 会话层 (PowerShell 版)
# 从 PowerShell profile 点源:  . "$HOME\.claude-multi\init.ps1"
# 生成 claude-<名称> 函数、ccm 会话函数 (use/unuse/reload/proxy)、claude 代理包装。
# 硬规则: 本文件禁止使用 exit (点源文件中 exit 会杀掉用户会话)。

if (-not $env:CCM_HOME) { $env:CCM_HOME = Join-Path $HOME '.claude-multi' }
$env:CCM_PROVIDERS_DIR = Join-Path $env:CCM_HOME 'providers'
if (-not $env:CCM_SETTINGS_JSON) { $env:CCM_SETTINGS_JSON = Join-Path (Join-Path $HOME '.claude') 'settings.json' }

. (Join-Path $env:CCM_HOME 'ccm-lib.ps1')

# 把 CCM_HOME 加进 PATH (幂等; ccm.cmd 在 cmd.exe 里可用)
$_ccmSep = [IO.Path]::PathSeparator
if (($env:PATH -split [regex]::Escape($_ccmSep)) -notcontains $env:CCM_HOME) {
    $env:PATH = "$env:CCM_HOME$_ccmSep$env:PATH"
}
Remove-Variable _ccmSep

# ---- guard: 启动前自动检测 settings.json 冲突 --------------------------------
# 设置 CCM_NO_GUARD=1 可跳过检测。
function global:_ccm_guard {
    if ($env:CCM_NO_GUARD) { return $true }

    $p = (Get-CcmPaths).SettingsJson
    if (-not (Test-Path $p)) { return $true }
    try { $raw = [IO.File]::ReadAllText($p) } catch { return $true }

    # 快速预检 (等价 bash 的 grep 级别检测)
    if ($raw -notmatch '"env"\s*:\s*\{') { return $true }
    if ($raw -notmatch '"(ANTHROPIC|CLAUDE_CODE)_') { return $true }
    if (-not (Test-CcmSettingsEnv)) { return $true }

    if (-not (Test-CcmInteractive)) {
        Write-Host '⚠️  settings.json env 非空，可能覆盖 ccm。运行 ccm sync 导入。' -ForegroundColor Yellow
        return $true
    }

    Write-Host ''
    Write-Host '  ⚠️  settings.json 中有 env 配置，会覆盖 ccm'
    Write-Host '    1) 同步到 ccm'
    Write-Host '    2) 同步并清空 settings.json env'
    Write-Host '    3) 跳过'
    $ans = Read-Host '    选择 [1/2/3]'
    $ccmScript = Join-Path $env:CCM_HOME 'ccm.ps1'
    switch ($ans) {
        '1' { & $ccmScript sync }
        '2' { & $ccmScript sync --clear }
        default { Write-Host '  💡 稍后可运行 ccm sync 手动同步' }
    }
    return $true
}

# ---- 生成 claude-<名称> 函数 --------------------------------------------------
# 每个函数: guard 检测 → 清代理变量 → 注入 provider env 到当前会话
# (claude 退出后 env 保留, 与 bash 版一致) → 启动 claude。
function global:Install-CcmAliases {
    if ($global:CcmDefinedAliases) {
        foreach ($old in $global:CcmDefinedAliases) {
            if (Test-Path "Function:global:claude-$old") {
                Remove-Item "Function:global:claude-$old" -ErrorAction SilentlyContinue
            }
        }
    }
    $defined = @()
    foreach ($f in Get-ChildItem -Path $env:CCM_PROVIDERS_DIR -Filter '*.env' -File -ErrorAction SilentlyContinue) {
        $name = $f.BaseName
        if ($name -notmatch '^[A-Za-z0-9_-]+$') { continue }
        $envfile = $f.FullName
        $body = {
            if (-not (_ccm_guard)) { return }
            Remove-CcmEnvVars @('HTTP_PROXY', 'HTTPS_PROXY', 'SOCKS5_PROXY', 'ALL_PROXY', 'NO_PROXY')
            Import-CcmEnvFile $envfile
            $env:CCM_ACTIVE_PROVIDER = $name
            $realClaude = Find-RealClaude
            if ($realClaude) {
                & $realClaude.Source @args
            } else {
                Write-Host 'ccm: 未找到 claude 命令' -ForegroundColor Red
            }
        }.GetNewClosure()
        Set-Item "Function:global:claude-$name" $body
        $defined += $name
    }
    $global:CcmDefinedAliases = $defined
}
Install-CcmAliases

# ---- ccm 会话函数 --------------------------------------------------------------
# use/unuse/reload/proxy 必须在当前会话运行; 其余委托给 ccm.ps1。
function global:ccm {
    $cmd = if ($args.Count -ge 1) { [string]$args[0] } else { 'help' }
    $rest = @()
    if ($args.Count -ge 2) { $rest = @($args[1..($args.Count - 1)]) }

    switch -Wildcard ($cmd) {
        'use' {
            $name = if ($rest.Count -ge 1) { [string]$rest[0] } else { '' }
            if (-not $name) {
                Write-Host 'ccm use: 缺少供应商名称' -ForegroundColor Red
                Write-Host '用法: ccm use <供应商名>' -ForegroundColor Red
                return
            }
            $envfile = Join-Path $env:CCM_PROVIDERS_DIR "$name.env"
            if (-not (Test-Path $envfile)) {
                Write-Host "ccm: 供应商 '$name' 不存在 ($envfile)" -ForegroundColor Red
                Write-Host "可用: $(@(Get-CcmProviderNames) -join ' ')" -ForegroundColor Red
                return
            }
            if (-not (_ccm_guard)) { return }
            Remove-CcmEnvVars @('HTTP_PROXY', 'HTTPS_PROXY', 'SOCKS5_PROXY', 'ALL_PROXY', 'NO_PROXY')
            Import-CcmEnvFile $envfile
            $env:CCM_ACTIVE_PROVIDER = $name
            Write-Host "🚀 ccm: 当前终端已切换到 '$name' (base_url=$env:ANTHROPIC_BASE_URL)"
        }
        'unuse' {
            # Windows env 名大小写不敏感, 按前缀动态清除 (比 bash 固定列表更完整)
            $toRemove = @()
            foreach ($item in Get-ChildItem Env:) {
                if ($item.Name -like 'ANTHROPIC_*' -or $item.Name -like 'CLAUDE_CODE_*') {
                    $toRemove += $item.Name
                }
            }
            $toRemove += @('HTTP_PROXY', 'HTTPS_PROXY', 'SOCKS5_PROXY', 'ALL_PROXY', 'NO_PROXY', 'CCM_ACTIVE_PROVIDER')
            Remove-CcmEnvVars $toRemove
            Write-Host '🧹 ccm: 已清除当前终端 env (claude 将使用 ~/.claude/settings.json 默认值)'
        }
        'reload' {
            Install-CcmAliases
            Write-Host "🔄 ccm: 已重新生成 claude-<名称> 函数 ($env:CCM_PROVIDERS_DIR)"
        }
        'proxy' {
            $sub = if ($rest.Count -ge 1) { [string]$rest[0] } else { '' }
            $stateFile = Join-Path $env:CCM_HOME '.proxy_on'
            $checkFile = Join-Path $env:CCM_HOME '.no_proxy_check'
            switch -Wildcard ($sub) {
                'on' {
                    New-Item -ItemType File -Path $stateFile -Force | Out-Null
                    Write-Host '🛡️  ccm: 官方代理保护已开启 (直连 claude 将自动注入代理)'
                }
                'off' {
                    Remove-Item $stateFile -Force -ErrorAction SilentlyContinue
                    Write-Host '🔓 ccm: 官方代理保护已关闭 (直连 claude 不走代理)'
                }
                'toggle' {
                    if (Test-Path $stateFile) {
                        Remove-Item $stateFile -Force
                        Write-Host '🔓 ccm: 官方代理保护已关闭'
                    } else {
                        New-Item -ItemType File -Path $stateFile -Force | Out-Null
                        Write-Host '🛡️  ccm: 官方代理保护已开启'
                    }
                }
                'set' {
                    $proxyUrl = if ($rest.Count -ge 2) { [string]$rest[1] } else { '' }
                    if (-not $proxyUrl) { $proxyUrl = Read-Host '代理地址' }
                    if (-not $proxyUrl) {
                        Write-Host 'ccm: 代理地址不能为空' -ForegroundColor Red
                        return
                    }
                    $socksUrl = $proxyUrl
                    if ($proxyUrl -like 'http://*') { $socksUrl = 'socks5://' + $proxyUrl.Substring(7) }
                    if (-not (Test-Path $env:CCM_PROVIDERS_DIR)) {
                        New-Item -ItemType Directory -Path $env:CCM_PROVIDERS_DIR -Force | Out-Null
                    }
                    $officialEnv = Join-Path $env:CCM_PROVIDERS_DIR 'official.env'
                    $today = Get-Date -Format 'yyyy-MM-dd'
                    $sb = New-Object System.Text.StringBuilder
                    [void]$sb.AppendLine("# Provider: official (代理配置, $today)")
                    [void]$sb.AppendLine("export HTTP_PROXY=`"$proxyUrl`"")
                    [void]$sb.AppendLine("export HTTPS_PROXY=`"$proxyUrl`"")
                    [void]$sb.AppendLine("export SOCKS5_PROXY=`"$socksUrl`"")
                    Write-CcmUtf8File -Path $officialEnv -Text $sb.ToString()
                    Write-Host "📝 $officialEnv"
                    Write-Host "🛡️  代理已设置: $proxyUrl"
                    New-Item -ItemType File -Path $stateFile -Force | Out-Null
                    Write-Host '🛡️  官方代理保护已自动开启'
                }
                'check' {
                    $action = if ($rest.Count -ge 2) { [string]$rest[1] } else { '' }
                    switch -Wildcard ($action) {
                        'on' {
                            Remove-Item $checkFile -Force -ErrorAction SilentlyContinue
                            Write-Host '✅ 代理端口检测已开启'
                        }
                        'off' {
                            New-Item -ItemType File -Path $checkFile -Force | Out-Null
                            Write-Host '⏭️  代理端口检测已关闭'
                        }
                        { $_ -in @('status', '') } {
                            if (Test-Path $checkFile) {
                                Write-Host '⏭️  代理端口检测: 已关闭'
                            } else {
                                Write-Host '✅ 代理端口检测: 已开启'
                            }
                        }
                        default {
                            Write-Host '用法: ccm proxy check on|off|status' -ForegroundColor Red
                        }
                    }
                }
                { $_ -in @('status', '') } {
                    if (Test-Path $stateFile) {
                        Write-Host '🛡️  官方代理保护: 已开启'
                    } else {
                        Write-Host '🔓 官方代理保护: 未开启 (ccm proxy on 开启)'
                    }
                    if (Test-Path $checkFile) {
                        Write-Host '⏭️  代理端口检测: 已关闭'
                    } else {
                        Write-Host '✅ 代理端口检测: 已开启'
                    }
                }
                default {
                    Write-Host '用法: ccm proxy on|off|toggle|set <URL>|check on|off|status' -ForegroundColor Red
                }
            }
        }
        default {
            & (Join-Path $env:CCM_HOME 'ccm.ps1') @args
        }
    }
}

# ---- claude 包装: 直连官方时自动注入代理 --------------------------------------
# 未开启代理保护 或 已有 provider 激活 → 透传。
# 代理变量用 保存/try-finally 恢复 隔离 (等价 bash 子 shell)。
function global:claude {
    $realClaude = Find-RealClaude
    if (-not $realClaude) {
        Write-Host 'ccm: 未找到 claude 命令' -ForegroundColor Red
        return
    }

    $proxyOn = Test-Path (Join-Path $env:CCM_HOME '.proxy_on')
    if (-not $proxyOn -or $env:CCM_ACTIVE_PROVIDER) {
        & $realClaude.Source @args
        return
    }

    $officialEnv = Join-Path $env:CCM_PROVIDERS_DIR 'official.env'
    if (-not (Test-Path $officialEnv)) {
        Write-Host '💡 未找到 official.env (直连官方无代理保护)' -ForegroundColor Yellow
        Write-Host '   运行 ccm proxy set <URL> 设置代理' -ForegroundColor Yellow
        & $realClaude.Source @args
        return
    }

    # 代理端口检测 (CCM_NO_PROXY_CHECK=1 或 ccm proxy check off 跳过)
    if (-not $env:CCM_NO_PROXY_CHECK -and -not (Test-Path (Join-Path $env:CCM_HOME '.no_proxy_check'))) {
        $ov = Get-CcmEnvFile $officialEnv
        $proxyUrl = $ov['HTTPS_PROXY']
        if (-not $proxyUrl) { $proxyUrl = $ov['HTTP_PROXY'] }
        if ($proxyUrl) {
            $target = Get-CcmProxyTarget $proxyUrl
            if ($target -and -not (Test-CcmTcpPort $target.Host $target.Port)) {
                Write-Host "⚠️  代理 $proxyUrl 似乎未启动，直连官方可能有风险" -ForegroundColor Yellow
                Write-Host '   请先启动代理，或用 ccm use <供应商> 切换到第三方供应商' -ForegroundColor Yellow
                Write-Host '   ccm proxy check off 可跳过此检测' -ForegroundColor Yellow
                Write-Host ''
                if (Test-CcmInteractive) {
                    $ans = Read-Host '   是否仍然继续? [y/N]'
                    if ($ans -notin @('y', 'Y', 'yes', 'YES')) {
                        Write-Host '   已取消'
                        return
                    }
                }
            }
        }
    }

    $vars = Get-CcmEnvFile $officialEnv
    $saved = [ordered]@{}
    foreach ($k in $vars.Keys) {
        if (Test-Path "Env:$k") {
            $saved[$k] = (Get-Item "Env:$k").Value
        } else {
            $saved[$k] = $null
        }
        Set-Item "Env:$k" $vars[$k]
    }
    try {
        & $realClaude.Source @args
    } finally {
        foreach ($k in $saved.Keys) {
            if ($null -eq $saved[$k]) {
                Remove-Item "Env:$k" -ErrorAction SilentlyContinue
            } else {
                Set-Item "Env:$k" $saved[$k]
            }
        }
    }
}

# ---- Tab 补全 -----------------------------------------------------------------
Register-ArgumentCompleter -CommandName ccm -ScriptBlock {
    param($wordToComplete, $commandAst, $cursorPosition)
    $elems = @($commandAst.CommandElements)
    $subcmds = @('use', 'unuse', 'list', 'ls', 'which', 'add', 'clone', 'cp', 'import',
                 'sync', 'preset', 'edit', 'cat', 'show', 'rm', 'remove', 'delete',
                 'reload', 'doctor', 'status', 'st', 'update', 'proxy', 'help')
    $providerCmds = @('use', 'edit', 'rm', 'remove', 'delete', 'clone', 'cp', 'cat', 'show')
    # 判断正在补全第几个参数: 光标超出文本长度 (尾部空格被 AST 裁掉) 或光标前是空格 → 新的空参数位
    $text = $commandAst.Extent.Text
    $endsSpace = ($cursorPosition -gt $text.Length) -or
                 (($cursorPosition -gt 0) -and ($cursorPosition -le $text.Length) -and
                  ($text.Substring($cursorPosition - 1, 1) -eq ' '))
    $argIndex = if ($endsSpace) { $elems.Count } else { $elems.Count - 1 }
    $cands = @()
    if ($argIndex -le 1) {
        $cands = $subcmds
    } elseif ($elems.Count -ge 2 -and $elems[1].ToString() -in $providerCmds) {
        $dir = $env:CCM_PROVIDERS_DIR
        if ($dir -and (Test-Path $dir)) {
            $cands = @(Get-ChildItem -Path $dir -Filter '*.env' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.BaseName })
        }
    }
    if ($wordToComplete) {
        $cands = @($cands | Where-Object { $_ -like "$wordToComplete*" })
    }
    $cands | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_)
    }
}
