#Requires -Version 5.1
# install.ps1 — claude-multi 一键安装器 (PowerShell / Windows)
#
# 两种用法都支持（同一个脚本，自动判断）：
#   1) 远程一键安装（在 PowerShell 里）：
#      [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
#      irm https://raw.githubusercontent.com/Tght1211/claude-multi/main/install.ps1 | iex
#   2) 已 clone 到 ~/.claude-multi 后手动跑：
#      powershell -ExecutionPolicy Bypass -File ~/.claude-multi/install.ps1
#
# 参数：
#   -AddToUserPath  把 CCM_HOME 加进用户 PATH（cmd.exe 里可用 ccm.cmd）
#
# 环境变量覆盖：
#   CCM_HOME   安装路径，默认 ~/.claude-multi
#   CCM_REPO   仓库地址
#   CCM_BRANCH 分支，默认 main
param([switch]$AddToUserPath)

$CcmHome = if ($env:CCM_HOME) { $env:CCM_HOME } else { Join-Path $HOME '.claude-multi' }
$CcmRepo = if ($env:CCM_REPO) { $env:CCM_REPO } else { 'https://github.com/Tght1211/claude-multi.git' }
$CcmBranch = if ($env:CCM_BRANCH) { $env:CCM_BRANCH } else { 'main' }
$Sentinel = '# >>> claude-multi >>>'
$SentinelEnd = '# <<< claude-multi <<<'

function Say([string]$msg)  { Write-Host "==> $msg" -ForegroundColor Cyan }
function Ok([string]$msg)   { Write-Host "✓ $msg" -ForegroundColor Green }
function Warn([string]$msg) { Write-Host "⚠ $msg" -ForegroundColor Yellow }
# 用 throw 而不是 exit: 脚本可能被 irm | iex 执行, exit 会杀掉用户整个会话
function Die([string]$msg)  { Write-Host "✗ $msg" -ForegroundColor Red; throw $msg }

# ---------- Step 1: 确保 $CcmHome 是 populated 的 claude-multi 安装 -----------

$initExists = Test-Path (Join-Path $CcmHome 'init.ps1')
$ccmExists = Test-Path (Join-Path $CcmHome 'ccm.ps1')

if ($initExists -and $ccmExists) {
    if (Test-Path (Join-Path $CcmHome '.git')) {
        Say "$CcmHome 已是 git 仓库，尝试更新..."
        & git -C $CcmHome pull --ff-only --quiet 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Ok "已更新到 origin/$CcmBranch 的最新提交"
        } else {
            Warn 'git pull 跳过（可能本地有改动或非默认分支），继续用现有版本'
        }
    } else {
        Ok "$CcmHome 已存在（非 git 仓库），跳过 clone"
    }
} else {
    if (Test-Path $CcmHome) {
        if (@(Get-ChildItem $CcmHome -Force -ErrorAction SilentlyContinue).Count -gt 0) {
            Die "$CcmHome 已存在但不完整（缺 init.ps1 或 ccm.ps1）。请先备份或移除它，然后重新跑这个命令。"
        }
        Remove-Item $CcmHome -Force -ErrorAction SilentlyContinue
    }
    New-Item -ItemType Directory -Path (Split-Path $CcmHome -Parent) -Force | Out-Null

    if (Get-Command git -ErrorAction SilentlyContinue) {
        Say "Clone $CcmRepo → $CcmHome"
        & git clone --depth=1 --branch $CcmBranch --quiet $CcmRepo $CcmHome 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { Die 'git clone 失败' }
        Ok "已克隆到 $CcmHome"
    } else {
        # 无 git 兜底: 下载 zip 包
        Say '未找到 git，尝试下载 zip 包...'
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        } catch {
            Write-Verbose 'TLS 1.2 设置跳过（当前环境不需要或已启用）'
        }
        $zipUrl = "$CcmRepo/archive/refs/heads/$CcmBranch.zip"
        $tmpZip = Join-Path $env:TEMP "claude-multi-$PID.zip"
        $tmpExtract = Join-Path $env:TEMP "claude-multi-extract-$PID"
        try {
            Invoke-WebRequest -Uri $zipUrl -OutFile $tmpZip -UseBasicParsing
            Expand-Archive -Path $tmpZip -DestinationPath $tmpExtract -Force
            $inner = Get-ChildItem $tmpExtract | Select-Object -First 1
            if (-not $inner) { Die 'zip 包内容异常' }
            Move-Item $inner.FullName $CcmHome
        } catch {
            Die "下载或解压失败: $($_.Exception.Message) — 请先安装 git，或手动下载 $CcmRepo 解压到 $CcmHome"
        } finally {
            Remove-Item $tmpZip, $tmpExtract -Recurse -Force -ErrorAction SilentlyContinue
        }
        Ok "已下载并解压到 $CcmHome"
    }
}

# 兜底验证
foreach ($f in @('init.ps1', 'ccm.ps1', 'ccm-lib.ps1')) {
    if (-not (Test-Path (Join-Path $CcmHome $f))) { Die "$CcmHome\$f 不存在，安装中止" }
}

# ---------- Step 2: 幂等追加到 PowerShell profile ------------------------------

$profilePath = $PROFILE.CurrentUserCurrentHost
if ((Test-Path $profilePath) -and (Select-String -Path $profilePath -Pattern ([regex]::Escape($Sentinel)) -Quiet)) {
    Ok "profile 已包含 claude-multi 配置块（跳过追加）: $profilePath"
} else {
    $profileDir = Split-Path $profilePath -Parent
    if (-not (Test-Path $profileDir)) {
        New-Item -ItemType Directory -Path $profileDir -Force | Out-Null
    }
    $block = @"

$Sentinel
# claude-multi: 按终端窗口切 Claude Code 供应商 env
if (Test-Path "`$HOME\.claude-multi\init.ps1") { . "`$HOME\.claude-multi\init.ps1" }
$SentinelEnd
"@
    Add-Content -Path $profilePath -Value $block -Encoding UTF8
    Ok "已追加点源行到 $profilePath"
}

# 执行策略检查
$effectivePolicy = Get-ExecutionPolicy
if ($effectivePolicy -eq 'Restricted') {
    Warn "当前执行策略为 Restricted，profile 脚本无法运行。"
    Warn '修复: Set-ExecutionPolicy -Scope CurrentUser RemoteSigned'
}

# ---------- Step 3: 可选加入用户 PATH (cmd.exe 用 ccm.cmd) ---------------------

if ($AddToUserPath) {
    $userPath = [Environment]::GetEnvironmentVariable('PATH', 'User')
    if (($userPath -split ';') -notcontains $CcmHome) {
        [Environment]::SetEnvironmentVariable('PATH', "$userPath;$CcmHome", 'User')
        Ok "已把 $CcmHome 加入用户 PATH（新开 cmd.exe 可用 ccm 命令）"
    } else {
        Ok '用户 PATH 中已存在'
    }
}

# ---------- Step 4: 完成 -------------------------------------------------------

Write-Host ''
Write-Host '🎉 claude-multi 安装完成！' -ForegroundColor Green
Write-Host ''
Write-Host '下一步：'
Write-Host "  1. 开个新 PowerShell 窗口，或运行：  . `"$profilePath`""
Write-Host '  2. 体检：                           ccm doctor'
Write-Host '  3. 新建第一个供应商：               ccm add deepseek'
Write-Host '  4. 使用：                           claude-deepseek  或  ccm use deepseek; claude'
Write-Host ''
Write-Host '提示：如果你同时用 Windows PowerShell 5.1 和 PowerShell 7 (pwsh)，' -ForegroundColor DarkGray
Write-Host '      两个引擎的 profile 相互独立，在另一个引擎里重跑一次本安装器即可。' -ForegroundColor DarkGray
Write-Host ''
Write-Host '文档：https://github.com/Tght1211/claude-multi'
