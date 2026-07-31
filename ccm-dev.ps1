#Requires -Version 5.1
# ccm-dev.ps1 — 本地测试包装: 用沙盒目录运行本仓库的 ccm.ps1, 不触碰全局安装 (~/.claude-multi)
# 用法: pwsh ./ccm-dev.ps1 list | clone | sync ...
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)][string[]]$Rest = @()
)

$CcmTest = if ($env:CCM_TEST) { $env:CCM_TEST } else { Join-Path ([IO.Path]::GetTempPath()) 'ccm-test-ps' }

if (-not (Test-Path (Join-Path $CcmTest 'providers'))) {
    New-Item -ItemType Directory -Path (Join-Path $CcmTest 'providers') -Force | Out-Null
    $realProviders = Join-Path (Join-Path $HOME '.claude-multi') 'providers'
    if (Test-Path $realProviders) {
        Copy-Item (Join-Path $realProviders '*.env') (Join-Path $CcmTest 'providers') -ErrorAction SilentlyContinue
    }
    $realSettings = Join-Path (Join-Path $HOME '.claude') 'settings.json'
    if (Test-Path $realSettings) {
        Copy-Item $realSettings (Join-Path $CcmTest 'settings.json') -ErrorAction SilentlyContinue
    }
    Write-Host "🧪 已初始化沙盒: $CcmTest (复制了现有 providers 和 settings.json)" -ForegroundColor Yellow
}

$env:CCM_HOME = $CcmTest
$env:CCM_PROVIDERS_DIR = Join-Path $CcmTest 'providers'
$env:CCM_SETTINGS_JSON = Join-Path $CcmTest 'settings.json'

& (Join-Path $PSScriptRoot 'ccm.ps1') @Rest
exit $LASTEXITCODE
