# Run from PowerShell on the Windows PC that owns the Codex sessions.
[CmdletBinding()]
param(
    [string]$CoreBinary,
    [string]$Go = "$env:LOCALAPPDATA/Orbit/dev-tools/go1.27.5/go/bin/go.exe",
    [string]$Node = "$env:USERPROFILE/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/bin/node.exe",
    [string]$Adapter = "$env:LOCALAPPDATA/Orbit/dev-tools/codex-acp-2.13.0/node_modules/@agentclientprotocol/codex-acp/dist/index.js",
    [ValidateRange(1, 65535)]
    [ValidateScript({ $_ -notin 47821, 47822 })]
    [int]$HttpsPort = 8443,
    [ValidateRange(0, 65535)]
    [ValidateScript({ $_ -notin 47821, 47822 })]
    [int]$LanPort = 47823
)
$ErrorActionPreference = 'Stop'

function Assert-OrbitCorePortsFree {
    if (Get-NetTCPConnection -LocalPort 47821,47822 -State Listen -ErrorAction SilentlyContinue) {
        throw '本机 47821 或 47822 已占用。升级前请在原 Orbit 窗口按 Ctrl+C，等待脚本退出。'
    }
}

function Assert-OrbitServePortFree {
    $json = (& $ts serve status --json) -join "`n"
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($json)) {
        throw '无法读取 Tailscale Serve 配置。'
    }
    $null = $json | ConvertFrom-Json
    # Check nested foreground mappings too. Never take over or reset another mapping.
    if ($json -match ('"(?:[^"]*:)?{0}"\s*:' -f $HttpsPort)) {
        throw "Tailscale Serve 端口 $HttpsPort 已占用，请检查 tailscale serve status。"
    }
    if (Get-NetTCPConnection -LocalPort $HttpsPort -State Listen -ErrorAction SilentlyContinue) {
        if ($HttpsPort -ne 8443) { throw "本机端口 $HttpsPort 已在监听，请选择其他 -HttpsPort。" }
        Write-Warning '本机也有服务监听 8443。若手机出现 TLS 错误，请核对 IIS 等服务的证书和端口，可改用空闲的 -HttpsPort 后重新配对。'
    }
}

function Stop-OrbitChild([Diagnostics.Process]$Child) {
    if (!$Child) { return }
    try {
        if (!$Child.HasExited) {
            $Child.Kill()
            [void]$Child.WaitForExit(5000)
        }
    } catch [InvalidOperationException] {
        # The child exited between HasExited and Kill.
    } finally { $Child.Dispose() }
}

Assert-OrbitCorePortsFree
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
$origin = "https://$hostname"
if ($HttpsPort -ne 443) { $origin += ":$HttpsPort" }

# Keep a single launcher even while neither child is running during a restart.
$created = $false
$guard = [Threading.Mutex]::new($false, 'Global\Orbit-Core-47821', [ref]$created)
try {
    if (!$created) { throw 'Orbit 启动脚本仍在运行。请先在原窗口按 Ctrl+C。' }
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

    # Inherit this console and its stdout/stderr handles, including file redirection.
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $exe
    $start.UseShellExecute = $false
    $start.WorkingDirectory = $PWD.Path
    # Omit the default flag for compatibility with pre-LAN Core binaries.
    $lanOption = if ($PSBoundParameters.ContainsKey('LanPort')) { " -lan-port $LanPort" } else { '' }
    $start.Arguments = '-public "{0}"{1} -- "{2}" "{3}"' -f $origin, $lanOption, $Node, $Adapter
    $delays = @(1, 2, 4, 8, 16)
    Assert-OrbitServePortFree
    for ($coreFailures = 0; ; $coreFailures++) {
        if ($coreFailures) {
            Start-Sleep -Seconds $delays[$coreFailures - 1]
            Assert-OrbitCorePortsFree
        }
        $serve = $null
        try {
            $core = [Diagnostics.Process]::Start($start)
        } catch {
            if (!$coreFailures -or $coreFailures -ge $delays.Count) { throw }
            Write-Warning "Orbit Core 重新启动失败，稍后再试。$($_.Exception.Message)"
            continue
        }
        try {
            $coreLifetime = [Diagnostics.Stopwatch]::StartNew()
            Start-Sleep -Milliseconds 500
            for ($attempt = 0; $attempt -le $delays.Count; $attempt++) {
                if ($attempt) { Start-Sleep -Seconds $delays[$attempt - 1] }
                if ($core.HasExited) { break }
                try {
                    if ($attempt -or $coreFailures) { Assert-OrbitServePortFree }
                    if (!(Get-NetTCPConnection -LocalPort 47821 -State Listen -OwningProcess $core.Id -ErrorAction SilentlyContinue)) {
                        throw '正在等待 Orbit Core 监听 47821。'
                    }
                    # Foreground Serve mappings belong to the CLI process and expire with it.
                    $serve = Start-Process -FilePath $ts -ArgumentList 'serve',"--https=$HttpsPort",'http://127.0.0.1:47821' -WindowStyle Hidden -PassThru
                } catch {
                    Write-Warning $_.Exception.Message
                    continue
                }
                $serveLifetime = [Diagnostics.Stopwatch]::StartNew()
                Write-Host "电脑配对页 http://127.0.0.1:47822/    手机 $origin/"
                while (!$core.HasExited -and !$serve.HasExited) { Start-Sleep -Seconds 1 }
                if ($core.HasExited) { break }
                Write-Warning "Tailscale Serve 已退出，退出码 $($serve.ExitCode)。"
                $serve.Dispose()
                $serve = $null
                if ($serveLifetime.Elapsed.TotalSeconds -ge 60) { $attempt = 0 }
            }
            if (!$core.HasExited) {
                Write-Warning '手机转发恢复失败。Core 仍在运行，请检查 Tailscale 后按 Ctrl+C 再启动。'
                while (!$core.HasExited) { Start-Sleep -Seconds 1 }
            }
            if ($core.ExitCode -in 0, -1073741510) { break } # Normal exit or Ctrl+C.
            if ($coreLifetime.Elapsed.TotalSeconds -ge 60) { $coreFailures = 0 }
            Write-Warning "Orbit Core 已退出，退出码 $($core.ExitCode)。"
        } finally {
            try { Stop-OrbitChild $serve } finally { Stop-OrbitChild $core }
        }
        if ($coreFailures -ge $delays.Count) { throw 'Orbit Core 多次异常退出，请检查上方日志。' }
    }
} finally { $guard.Dispose() }
