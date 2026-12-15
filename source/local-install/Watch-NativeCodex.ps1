[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$product = Split-Path (Split-Path $PSScriptRoot)
$env:DREAMSKIN_STATE_ROOT = Join-Path $product 'Data'
$scripts = Join-Path $env:DREAMSKIN_STATE_ROOT 'engine\scripts'
$node = Join-Path $product 'Dependencies\Node\node.exe'
$injector = Join-Path $scripts 'injector.mjs'
$folder = Join-Path $product 'work\native-codex'
$statePath = Join-Path $folder 'session.json'
$logPath = Join-Path $folder 'monitor.log'
$trayScript = Join-Path $PSScriptRoot 'Tray-NativeCodex.ps1'
$hiddenLauncher = Join-Path $PSScriptRoot 'Start-HiddenPowerShell.vbs'
$wscript = Join-Path $env:SystemRoot 'System32\wscript.exe'

function Write-MonitorLog {
    # Logging must never be the reason the loop exits: a locked or missing file
    # only loses one line, the next check still runs.
    param([string]$Message)
    try {
        [void][IO.Directory]::CreateDirectory($folder)
        $encoding = New-Object Text.UTF8Encoding($false)
        [IO.File]::AppendAllText($logPath, "$(Get-Date -Format o) $Message`r`n", $encoding)
    } catch { }
}

function Stop-NativeCodexInjector {
    # A stale injector keeps injector.log open and still holds the old --browser-id
    # CDP socket, so a replacement start would fail on the redirected file handle.
    # Identity is re-verified (node.exe + this product's injector path + --watch)
    # before any stop, so unrelated node processes are never touched.
    param(
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [Parameter(Mandatory = $true)][string]$NodePath,
        [Parameter(Mandatory = $true)][string]$InjectorPath
    )
    if ($ProcessId -le 0 -or $ProcessId -eq $PID) { return $false }
    $process = Get-CimInstance Win32_Process -Filter "ProcessId=$ProcessId" -ErrorAction SilentlyContinue
    if (-not $process -or "$($process.Name)" -ine 'node.exe') { return $false }
    if ("$($process.ExecutablePath)" -ine $NodePath) { return $false }
    $commandLine = "$($process.CommandLine)"
    if ($commandLine.IndexOf($InjectorPath, [StringComparison]::OrdinalIgnoreCase) -lt 0) { return $false }
    if ($commandLine.IndexOf('--watch', [StringComparison]::OrdinalIgnoreCase) -lt 0) { return $false }
    try { Stop-Process -Id $ProcessId -Force -ErrorAction Stop } catch { return $false }
    $deadline = (Get-Date).AddSeconds(5)
    while ((Get-Date) -lt $deadline) {
        if (-not (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return -not [bool](Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)
}

function Get-NativeCodexStaleInjectorId {
    param(
        [Parameter(Mandatory = $true)][string]$NodePath,
        [Parameter(Mandatory = $true)][string]$InjectorPath
    )
    return @(Get-CimInstance Win32_Process -Filter "Name='node.exe'" -ErrorAction SilentlyContinue | Where-Object {
        "$($_.ExecutablePath)" -ieq $NodePath -and
        "$($_.CommandLine)".IndexOf($InjectorPath, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
        "$($_.CommandLine)".IndexOf('--watch', [StringComparison]::OrdinalIgnoreCase) -ge 0
    } | Select-Object -ExpandProperty ProcessId)
}

function Get-NativeCodexTrayHelperId {
    # Identity is the full tray script path plus -File. Unrelated tray helpers of
    # the parallel desktops (Manage-DesktopWindows.ps1) never match.
    return @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object {
        $_.CommandLine -and
        "$($_.CommandLine)".IndexOf($trayScript, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
        "$($_.CommandLine)".IndexOf('-File', [StringComparison]::OrdinalIgnoreCase) -ge 0
    } | Select-Object -ExpandProperty ProcessId)
}

function Start-NativeCodexTrayHelper {
    $existing = @(Get-NativeCodexTrayHelperId)
    if ($existing.Count -gt 0) { return [int]$existing[0] }
    if (-not (Test-Path -LiteralPath $hiddenLauncher -PathType Leaf)) { return 0 }
    $argumentLine = '//B //Nologo "' + $hiddenLauncher + '" "' + $trayScript + '"'
    Start-Process -FilePath $wscript -ArgumentList $argumentLine -WorkingDirectory $product -WindowStyle Hidden -ErrorAction Stop
    Start-Sleep -Milliseconds 700
    $started = @(Get-NativeCodexTrayHelperId)
    if ($started.Count -gt 0) { return [int]$started[0] }
    return 0
}

function Invoke-NativeCodexSingleInstance {
    # A taskbar or Start-menu cold start launches the Store desktop without the debug
    # switch and with the default browser profile. Two Electron instances then share
    # ~/.codex and fight over thread-writer locks ("already opened in another app"),
    # and the bare one can never be themed. Exactly one 9336 window is kept alive:
    # with a live 9336 window the duplicate is closed, without one it is replaced.
    param(
        [Parameter(Mandatory = $true)][object]$Codex,
        [AllowNull()][object]$Session,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$BareRoots,
        [Parameter(Mandatory = $true)][bool]$DebugRootPresent,
        [Parameter(Mandatory = $true)][hashtable]$Attempts
    )
    $now = Get-Date
    $pending = @()
    foreach ($root in $BareRoots) {
        $key = "$($root.ProcessId)"
        # Let a fresh window finish spawning before touching it.
        if ($root.StartedAt -and ($now - $root.StartedAt).TotalSeconds -lt 2) { continue }
        $record = $Attempts[$key]
        if ($record) {
            if ($record.Count -ge 3) { continue }
            if (($now - $record.Last).TotalSeconds -lt 15) { continue }
        } else {
            $record = [pscustomobject]@{ Count = 0; Last = [datetime]::MinValue }
            $Attempts[$key] = $record
        }
        $record.Count++
        $record.Last = $now
        $pending += $root
    }
    if ($pending.Count -eq 0) { return $null }

    $liveOwner = 0
    if ($Session) { $liveOwner = [int]$Session.OwnerPid }
    $messages = @()
    if ($liveOwner -gt 0 -or $DebugRootPresent) {
        if ($liveOwner -gt 0) { [void](Show-NativeCodexWindow -ProcessId $liveOwner) }
        foreach ($root in $pending) {
            $stopped = Stop-NativeCodexProcessFamily -RootProcessId $root.ProcessId
            $messages += "deduplicated bare pid=$($root.ProcessId) stopped=$stopped"
        }
        return ($messages -join '; ')
    }

    foreach ($root in $pending) {
        # Nothing can be unsaved in an instance that was just spawned and never themed,
        # so drop it at once and relaunch with the debug switch to keep the flash short.
        $stopped = Stop-NativeCodexProcessFamily -RootProcessId $root.ProcessId -Force
        $messages += "replaced bare pid=$($root.ProcessId) stopped=$stopped"
    }
    $launched = Start-NativeCodexDebugInstance -Codex $Codex -Profile $profile -WorkingDirectory $product
    $messages += "launched 9336 pid=$launched"
    $session = Wait-NativeCodexSession -TimeoutSeconds 45
    if (-not $session) {
        $messages += 'no 9336 session yet'
    } else {
        [void](Show-NativeCodexWindow -ProcessId $session.OwnerPid)
        $messages += "session owner=$($session.OwnerPid)"
    }
    return ($messages -join '; ')
}

$mutex = New-Object Threading.Mutex($false, 'Local\CodexDreamSkin.NativeMonitor')
try { $acquired = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true }
if (-not $acquired) { $mutex.Dispose(); return }
try {
    # A single failed dependency load (engine replacement in progress, profile
    # file lock) must not end the process. The scheduled repetition would only
    # bring it back within a minute, and that gap leaves the wallpaper off.
    $loaded = $false
    while (-not $loaded) {
        try {
            . (Join-Path $scripts 'common-windows.ps1')
            . (Join-Path $scripts 'theme-windows.ps1')
            . (Join-Path $PSScriptRoot 'NativeCodexSession.ps1')
            $loaded = $true
        } catch {
            Write-MonitorLog "dependency load failed ($($_.FullyQualifiedErrorId)): $($_.Exception.Message)"
            Start-Sleep -Seconds 15
        }
    }
    $profile = Get-NativeCodexProfilePath
    Assert-DreamSkinNoReparseComponents -Path $folder
    [void][IO.Directory]::CreateDirectory($folder)
    $previous = ''
    $lastCount = 0
    $attempts = @{}
    $codex = $null
    $codexResolvedAt = [datetime]::MinValue
    while ($true) {
        $pendingStartup = $false
        $session = $null
        $status = 'waiting for native Codex on 9336'
        try {
            $session = Get-NativeCodexSession
            if (-not $codex -or ((Get-Date) - $codexResolvedAt).TotalMinutes -ge 5) {
                try {
                    $codex = Get-DreamSkinCodexInstall
                    $codexResolvedAt = Get-Date
                } catch { $codex = $null }
            }
            if ($codex) {
                $roots = @(Get-NativeCodexDesktopRoots -Codex $codex)
                # A bare root has no --remote-debugging-port at all and no parallel
                # profile, so a Magpie 9338 or OpenAIEffort 9337 desktop is never
                # swept up by the single-instance repair.
                $bareRoots = @($roots | Where-Object { $_.IsBareRoot })
                $debugRootPresent = @($roots | Where-Object { $_.HasDebugPort }).Count -gt 0
                if ($attempts.Count -gt 0) {
                    $live = @{}
                    foreach ($root in $roots) { $live["$($root.ProcessId)"] = $true }
                    foreach ($key in @($attempts.Keys)) {
                        if (-not $live.ContainsKey($key)) { $attempts.Remove($key) }
                    }
                }
                if ($bareRoots.Count -gt 0) {
                    foreach ($bare in $bareRoots) {
                        if ($bare.StartedAt -and ((Get-Date) - $bare.StartedAt).TotalSeconds -lt 2) { $pendingStartup = $true }
                    }
                    $repair = Invoke-NativeCodexSingleInstance -Codex $codex -Session $session `
                        -BareRoots $bareRoots -DebugRootPresent $debugRootPresent -Attempts $attempts
                    if ($repair) {
                        $status = $repair
                        $session = Get-NativeCodexSession
                    }
                }
            }
            if ($session) {
                $arguments = @($injector, '--watch', '--port', '9336', '--browser-id', $session.BrowserId,
                    '--theme-dir', (Join-Path $env:DREAMSKIN_STATE_ROOT 'active-theme'),
                    '--pause-file', (Join-Path $env:DREAMSKIN_STATE_ROOT 'paused'))
                $line = ConvertTo-DreamSkinArgumentLine -Arguments $arguments
                $existing = Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object {
                    $_.ExecutablePath -ieq $node -and $_.CommandLine -and
                    $_.CommandLine.TrimEnd().EndsWith($line, [StringComparison]::Ordinal)
                } | Select-Object -First 1
                # Any injector of this product that is not the exact instance about to be
                # reused is stale: it holds injector.log and the old --browser-id socket.
                $staleIds = @(Get-NativeCodexStaleInjectorId -NodePath $node -InjectorPath $injector |
                    Where-Object { -not $existing -or [int]$_ -ne [int]$existing.ProcessId })
                foreach ($staleId in $staleIds) {
                    [void](Stop-NativeCodexInjector -ProcessId ([int]$staleId) -NodePath $node -InjectorPath $injector)
                }
                if ($existing) { $watcherId = $existing.ProcessId } else {
                    $watcher = Start-Process $node -ArgumentList $line -WindowStyle Hidden -WorkingDirectory $product -PassThru `
                        -RedirectStandardOutput (Join-Path $folder 'injector.log') -RedirectStandardError (Join-Path $folder 'injector.err')
                    $watcherId = $watcher.Id
                    $watcher.Dispose()
                }
                # The tray helper owns its own lifecycle: it leaves as soon as the
                # bound Codex process exits. The loop only makes sure one exists,
                # so a transient CDP read failure never removes a live tray icon.
                $trayId = 0
                try { $trayId = [int](Start-NativeCodexTrayHelper) } catch {
                    Write-MonitorLog "tray helper start failed: $($_.Exception.Message)"
                }
                if ($status -eq 'waiting for native Codex on 9336') {
                    $status = "owner=$($session.OwnerPid) watcher=$watcherId tray=$trayId"
                } else {
                    $status = "$status; owner=$($session.OwnerPid) watcher=$watcherId tray=$trayId"
                }
                if ($status -ne $previous) {
                    $session | Add-Member -NotePropertyName WatcherPid -NotePropertyValue $watcherId
                    $session | ConvertTo-Json | Set-Content -LiteralPath "$statePath.tmp" -Encoding UTF8
                    if ([IO.File]::Exists($statePath)) { [IO.File]::Replace("$statePath.tmp",$statePath,[System.Management.Automation.Language.NullString]::Value) }
                    else { [IO.File]::Move("$statePath.tmp",$statePath) }
                    try { & (Join-Path $PSScriptRoot 'Start-NativeSkinPanel.ps1') }
                    catch { Write-MonitorLog "panel start failed: $($_.Exception.Message)" }
                }
            } elseif ([IO.File]::Exists($statePath)) { [IO.File]::Delete($statePath) }
        } catch {
            $status = "monitor check failed ($($_.FullyQualifiedErrorId)): $($_.Exception.Message)"
        }
        if ($status -ne $previous) { Write-MonitorLog $status; $previous = $status }
        # Wake on new desktop processes or the native port. These are hints only:
        # the next pass still validates the package, profile and listener owner.
        $checks = if ($pendingStartup) { 1 } else { 20 }
        for ($tick=0; $tick -lt $checks; $tick++) {
            Start-Sleep -Milliseconds 250
            try {
                if (-not $session -and 9336 -in [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners().Port) { break }
                $current = [Diagnostics.Process]::GetProcessesByName('ChatGPT')
                try {
                    if ($current.Count -ne $lastCount) {
                        $lastCount = $current.Count
                        break
                    }
                } finally { foreach ($item in $current) { $item.Dispose() } }
            } catch { Start-Sleep -Seconds 2; break }
        }
    }
} finally { $mutex.ReleaseMutex(); $mutex.Dispose() }
