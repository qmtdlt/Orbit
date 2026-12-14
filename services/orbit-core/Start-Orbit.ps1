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
    [int]$LanPort = 47823,
    [switch]$Stop
)
$ErrorActionPreference = 'Stop'
$guardName = 'Global\Orbit-Core-47821'
$userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$stopName = "$guardName-Stop-$userSid"
$dir = Join-Path $env:LOCALAPPDATA 'Orbit\core'
$installedExe = Join-Path $dir 'orbit-core.exe'

function Assert-OrbitCorePortsFree {
    $busy = Get-NetTCPConnection -LocalPort 47821,47822 -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($busy) {
        throw "端口 $($busy.LocalPort) 被 PID $($busy.OwningProcess) 占用，已保留该进程。"
    }
}

function Get-OrbitServeState {
    $json = (& $ts serve status --json) -join "`n"
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($json)) {
        throw '无法读取 Tailscale Serve 配置。'
    }
    $config = $json | ConvertFrom-Json
    # Check nested foreground mappings too. Never take over or reset another mapping.
    if ($json -notmatch ('"(?:[^"]*:)?{0}"\s*:' -f $HttpsPort)) { return 'Free' }
    foreach ($entry in $config.Foreground.PSObject.Properties) {
        $web = $entry.Value.Web."${hostname}:$HttpsPort"
        if ($web.Handlers.'/'.Proxy -eq 'http://127.0.0.1:47821') { return 'Orbit' }
    }
    return 'Other'
}

function Assert-OrbitServePortFree([switch]$AllowCurrent) {
    $mapping = Get-OrbitServeState
    if ($mapping -ne 'Free' -and !($AllowCurrent -and $mapping -eq 'Orbit')) {
        throw "Tailscale Serve 端口 $HttpsPort 已占用，请检查 tailscale serve status。"
    }
    if (Get-NetTCPConnection -LocalPort $HttpsPort -State Listen -ErrorAction SilentlyContinue) {
        if ($HttpsPort -ne 8443) { throw "本机端口 $HttpsPort 已在监听，请选择其他 -HttpsPort。" }
        Write-Warning '本机也有服务监听 8443。若手机出现 TLS 错误，请核对 IIS 等服务的证书和端口，可改用空闲的 -HttpsPort 后重新配对。'
    }
}

function Test-OrbitLauncher {
    $existing = $null
    if (![Threading.Mutex]::TryOpenExisting($guardName, [ref]$existing)) { return $false }
    $existing.Dispose()
    return $true
}

function Stop-OrbitLegacyCore($ports) {
    # Older launchers treat exit code 0 as a stop and remove their own Serve mapping.
    $owners = @($ports.OwningProcess | Sort-Object -Unique)
    if ($ports.Count -ne 2 -or $owners.Count -ne 1 -or ($ports.LocalAddress -ne '127.0.0.1')) {
        throw "无法确认 47821 和 47822 都属于旧 Orbit Core，已保留进程 (PID $($owners -join ', '))。"
    }
    $process = [Diagnostics.Process]::GetProcessById($owners[0])
    try {
        # Hold the process handle throughout identity checks and shutdown.
        $null = $process.Handle
        $old = Get-CimInstance Win32_Process -Filter "ProcessId = $($owners[0])"
        if ($old.ExecutablePath -ne $installedExe -or (Invoke-CimMethod -InputObject $old -MethodName GetOwnerSid).Sid -ne $userSid) {
            throw "端口属于其他程序或其他用户 (PID $($owners[0]))，未结束该进程。"
        }
        $result = Invoke-CimMethod -InputObject $old -MethodName Terminate -Arguments @{ Reason = [uint32]0 }
        if ($result.ReturnValue -ne 0 -or !$process.WaitForExit(5000)) { throw "无法停止旧 Orbit Core (PID $($old.ProcessId))。" }
    } finally { $process.Dispose() }
}

function Stop-OrbitInstance {
    $deadline = [DateTime]::UtcNow.AddSeconds(25)
    $signal = $null
    while ($true) {
        if ([Threading.EventWaitHandle]::TryOpenExisting($stopName, [ref]$signal)) {
            # The supervisor owns both children, including during crash recovery.
            try { [void]$signal.Set() } finally { $signal.Dispose() }
            break
        }
        $ports = @(Get-NetTCPConnection -LocalPort 47821,47822 -State Listen -ErrorAction SilentlyContinue)
        if ($ports.Count) {
            Stop-OrbitLegacyCore $ports
            break
        }
        if (!(Test-OrbitLauncher)) { return }
        # A legacy supervisor may be between attempts, with no process to stop yet.
        if ([DateTime]::UtcNow -ge $deadline) { throw '等待旧 Orbit Core 恢复监听超时。' }
        Start-Sleep -Milliseconds 500
    }
    $deadline = [DateTime]::UtcNow.AddSeconds(25)
    while (Test-OrbitLauncher) {
        if ([DateTime]::UtcNow -ge $deadline) { throw '等待旧 Orbit 启动器退出超时。' }
        Start-Sleep -Milliseconds 200
    }
    Assert-OrbitCorePortsFree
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

function Start-OrbitBackground {
    if (!(Test-Path -LiteralPath $Go)) { $Go = (Get-Command go.exe).Source }
    [void][IO.Directory]::CreateDirectory($dir)
    $next = Join-Path $dir "orbit-core.$PID.next.exe"
    try {
        Push-Location $PSScriptRoot
        try {
            & $Go build -o $next ./cmd/orbit-core
            if ($LASTEXITCODE -ne 0) { throw 'Orbit Core 构建失败，原服务保持不变。' }
        } finally { Pop-Location }

        Assert-OrbitServePortFree -AllowCurrent
        Stop-OrbitInstance
        # tailscaled may need a moment to remove the old foreground mapping.
        for ($i = 0; $i -lt 20 -and (Get-OrbitServeState) -eq 'Orbit'; $i++) {
            Start-Sleep -Milliseconds 250
        }
        if ((Get-OrbitServeState) -ne 'Free') { throw "Tailscale Serve 端口 $HttpsPort 尚未释放。" }
        Move-Item -LiteralPath $next -Destination $installedExe -Force
    } finally {
        Remove-Item -LiteralPath $next -Force -ErrorAction SilentlyContinue
    }

    $log = Join-Path $dir ("start-{0}-$PID" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $launch = @{
        FilePath = (Get-Process -Id $PID).Path
        ArgumentList = '-NoLogo -NoProfile -NonInteractive -File "{0}" -CoreBinary "{1}" -Node "{2}" -Adapter "{3}" -HttpsPort {4} -LanPort {5}' -f $PSCommandPath, $installedExe, $Node, $Adapter, $HttpsPort, $LanPort
        WindowStyle = 'Hidden'
        RedirectStandardOutput = "$log.out.log"
        RedirectStandardError = "$log.err.log"
    }
    $launcher = Start-Process @launch -PassThru
    try {
        $probe = @{ Uri = 'http://127.0.0.1:47821/orbit/ready'; TimeoutSec = 2; MaximumRedirection = 0 }
        if ($PSVersionTable.PSVersion.Major -ge 6) { $probe.NoProxy = $true }
        $deadline = [DateTime]::UtcNow.AddSeconds(40)
        while (!$launcher.WaitForExit(500) -and [DateTime]::UtcNow -lt $deadline) {
            $child = Get-CimInstance Win32_Process -Filter "ParentProcessId = $($launcher.Id) AND Name = 'orbit-core.exe'"
            if (!$child -or (Get-OrbitServeState) -ne 'Orbit') { continue }
            $ports = @(Get-NetTCPConnection -LocalPort 47821,47822 -State Listen -OwningProcess $child.ProcessId -ErrorAction SilentlyContinue)
            if ($ports.Count -ne 2) { continue }
            try {
                $ready = Invoke-WebRequest -UseBasicParsing @probe
            } catch { continue }
            if ($ready.StatusCode -eq 204) {
                Write-Host "Orbit Core 已在后台运行 (PID $($child.ProcessId))。"
                Write-Host "电脑配对页 http://127.0.0.1:47822/    手机 $origin/"
                return
            }
        }
        throw "未确认 Orbit Core 和 Tailscale 转发就绪。后台可能仍在运行，可用 orbit -Stop 停止。请查看 $log.err.log 和 $log.out.log。"
    } finally { $launcher.Dispose() }
}

if (!$Stop) {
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
}

if ($Stop -or !$CoreBinary) {
    # Serialize builds and handoffs separately from the long-lived supervisor.
    $created = $false
    $command = [Threading.Mutex]::new($false, "$guardName-Command", [ref]$created)
    if (!$created) { $command.Dispose(); throw '另一个 orbit 命令正在执行。' }
    try {
        if ($Stop) {
            Stop-OrbitInstance
            Write-Host 'Orbit Core 已停止。'
            return
        }
        Start-OrbitBackground
    } finally { $command.Dispose() }
    return
}

Assert-OrbitCorePortsFree

# Keep a single launcher even while neither child is running during a restart.
$created = $false
$guard = [Threading.Mutex]::new($false, $guardName, [ref]$created)
$stopSignal = $null
try {
    if (!$created) { throw '已有 Orbit 启动器在运行。' }
    $stopSignal = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::ManualReset, $stopName)
    $exe = (Resolve-Path -LiteralPath $CoreBinary -ErrorAction Stop).Path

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
            if ($stopSignal.WaitOne(1000 * $delays[$coreFailures - 1])) { return }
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
            if ($stopSignal.WaitOne(500)) { return }
            for ($attempt = 0; $attempt -le $delays.Count; $attempt++) {
                if ($attempt -and $stopSignal.WaitOne(1000 * $delays[$attempt - 1])) { return }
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
                while (!$core.HasExited -and !$serve.HasExited) {
                    if ($stopSignal.WaitOne(1000)) { return }
                }
                if ($core.HasExited) { break }
                Write-Warning "Tailscale Serve 已退出，退出码 $($serve.ExitCode)。"
                $serve.Dispose()
                $serve = $null
                if ($serveLifetime.Elapsed.TotalSeconds -ge 60) { $attempt = 0 }
            }
            if (!$core.HasExited) {
                Write-Warning '手机转发恢复失败。Core 仍在运行，请检查 Tailscale 后重新运行 orbit。'
                while (!$core.HasExited) {
                    if ($stopSignal.WaitOne(1000)) { return }
                }
            }
            if ($core.ExitCode -in 0, -1073741510) { break } # Normal exit or Ctrl+C.
            if ($coreLifetime.Elapsed.TotalSeconds -ge 60) { $coreFailures = 0 }
            Write-Warning "Orbit Core 已退出，退出码 $($core.ExitCode)。"
        } finally {
            try { Stop-OrbitChild $serve } finally { Stop-OrbitChild $core }
        }
        if ($coreFailures -ge $delays.Count) { throw 'Orbit Core 多次异常退出，请检查上方日志。' }
    }
} finally {
    if ($stopSignal) { $stopSignal.Dispose() }
    $guard.Dispose()
}
