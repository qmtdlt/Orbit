# Run from PowerShell on the Windows PC that owns the Codex sessions.
[CmdletBinding()]
param(
    [string]$CoreBinary,
    [string]$Go = "$env:LOCALAPPDATA/Orbit/dev-tools/go1.27.5/go/bin/go.exe",
    [string]$Node = "$env:USERPROFILE/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/bin/node.exe",
    [string]$Adapter = "$env:LOCALAPPDATA/Orbit/dev-tools/codex-acp-2.13.0/node_modules/@agentclientprotocol/codex-acp/dist/index.js"
)
$ErrorActionPreference = 'Stop'
if (Get-NetTCPConnection -LocalPort 47822 -State Listen -ErrorAction SilentlyContinue) {
    Write-Host '电脑管理端口已占用。若 Orbit 已运行，请打开 http://127.0.0.1:47822/'
    return
}
if (!(Test-Path -LiteralPath $Node)) { $Node = (Get-Command node.exe).Source }
if (!(Test-Path -LiteralPath $Adapter)) { throw '找不到 codex-acp 2.13.0，请通过 -Adapter 指定其 dist/index.js。' }
if (!$env:CODEX_PATH) {
    $codex = (Get-Command codex.exe -ErrorAction SilentlyContinue).Source
    $desktopBin = Join-Path $env:LOCALAPPDATA 'OpenAI\Codex\bin'
    # The desktop PATH entry can retain an old executable after an update.
    if (!$codex -or $codex -eq (Join-Path $desktopBin 'codex.exe')) {
        $versioned = Get-ChildItem "$desktopBin/*/codex.exe" -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($versioned) { $codex = $versioned.FullName }
    }
    if (!$codex) { throw '请设置 CODEX_PATH 为本机 codex.exe 的路径。' }
    $env:CODEX_PATH = $codex
}
$ts = (Get-Command tailscale.exe).Source
$state = & $ts status --json | ConvertFrom-Json
if ($state.BackendState -ne 'Running') { throw '请先在电脑上连接 Tailscale。' }
$hostname = $state.Self.DNSName.TrimEnd('.')
$origin = "https://${hostname}:8443"
$config = & $ts serve status --json
if ($LASTEXITCODE -ne 0) { throw '无法读取 Tailscale Serve 配置。' }
if (($config -join '') -match '"8443"') { throw 'Tailscale Serve 的 8443 端口已占用，请先检查 tailscale serve status。' }
if ($CoreBinary) {
    $exe = (Resolve-Path -LiteralPath $CoreBinary -ErrorAction Stop).Path
} else {
    if (!(Test-Path -LiteralPath $Go)) { $Go = (Get-Command go.exe).Source }
    $dir = Join-Path $env:LOCALAPPDATA 'Orbit/core'
    [void][IO.Directory]::CreateDirectory($dir)
    $exe = Join-Path $dir 'orbit-core.exe'
    Push-Location $PSScriptRoot
    try {
        & $Go build -o $exe ./cmd/orbit-core
        if ($LASTEXITCODE -ne 0) { throw 'Orbit Core 构建失败。' }
    } finally { Pop-Location }
}
# A foreground Serve configuration is removed when its owning process exits.
$serve = Start-Process -FilePath $ts -ArgumentList 'serve','--https=8443','http://127.0.0.1:47821' -WindowStyle Hidden -PassThru
try {
    Start-Sleep -Seconds 1
    if ($serve.HasExited) { throw 'Tailscale Serve 启动失败。请检查私网 HTTPS 配置。' }
    Write-Host "电脑配对页 http://127.0.0.1:47822/    手机 $origin/"
    & $exe -public $origin -- $Node $Adapter
    if ($LASTEXITCODE -ne 0) { throw 'Orbit Core 已退出。' }
} finally {
    if (!$serve.HasExited) { $serve.Kill(); $serve.WaitForExit() }
    $serve.Dispose()
}
