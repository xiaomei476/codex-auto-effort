[CmdletBinding()]
param()

# Native Codex tray icon. The icon is the official Store package's own artwork
# (App\codex-native-package.ico, byte-identical to the package PNG assets), never
# the blue O of the parallel desktop and never the Dream Skin icon. The helper
# lives only while the 9336 native window is alive and is started by
# Watch-NativeCodex.ps1 through Start-HiddenPowerShell.vbs.
$ErrorActionPreference = 'Stop'
$product = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$env:DREAMSKIN_STATE_ROOT = Join-Path $product 'Data'
$folder = Join-Path $product 'work\native-codex'
$logPath = Join-Path $folder 'tray.log'
$iconPath = Join-Path $product 'App\codex-native-package.ico'
$trayScript = Join-Path $PSScriptRoot 'Tray-NativeCodex.ps1'
$stopEventName = 'Local\CodexDreamSkin.NativeTray.Stop'

function Write-TrayLog {
    param([string]$Message)
    try {
        [void][IO.Directory]::CreateDirectory($folder)
        $encoding = New-Object Text.UTF8Encoding($false)
        [IO.File]::AppendAllText($logPath, ('[{0}] {1}{2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message, [Environment]::NewLine), $encoding)
    } catch { }
}

function Restore-HiddenNativeWindow {
    # A window hidden with SW_HIDE has no taskbar button and MainWindowHandle is 0.
    # When the tray helper is about to leave, the bound desktop must be put back on
    # screen first, otherwise the user has no entry point to it at all.
    param([int]$ProcessId)
    if ($ProcessId -le 0) { return }
    try { $process = Get-Process -Id $ProcessId -ErrorAction Stop } catch { return }
    try { if ($process.HasExited) { return } } catch { return }
    try {
        if (-not ('CodexDreamSkin.DesktopShell' -as [type])) {
            Add-Type -Path (Join-Path $PSScriptRoot 'DesktopShell.cs') -ErrorAction Stop
        }
        $window = [CodexDreamSkin.DesktopShell]::FindCodexWindow($ProcessId)
        if ($window -eq [IntPtr]::Zero) { try { $window = $process.MainWindowHandle } catch { } }
        if ($window -eq [IntPtr]::Zero) { return }
        if ([CodexDreamSkin.DesktopShell]::IsVisible($window)) { return }
        if ([CodexDreamSkin.DesktopShell]::IsIconicState($window)) {
            [CodexDreamSkin.DesktopShell]::Focus($window)
        } else {
            [CodexDreamSkin.DesktopShell]::Show($window)
        }
        Start-Sleep -Milliseconds 250
        Write-TrayLog ("exit restored hidden window pid={0} hwnd={1} visible={2}" -f
            $ProcessId, $window, [CodexDreamSkin.DesktopShell]::IsVisible($window))
    } catch { Write-TrayLog "exit restore failed pid=$ProcessId`: $($_.Exception.Message)" }
}
$mutex = $null
$owned = $false
$notify = $null
$menu = $null
$timer = $null
$icon = $null
$script:stopEvent = $null
$script:boundPid = 0
$script:boundProcess = $null
$script:nextNativeSweep = [DateTime]::MinValue
$script:lastNativeRemoval = $null

try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    . (Join-Path $env:DREAMSKIN_STATE_ROOT 'engine\scripts\common-windows.ps1')
    . (Join-Path $PSScriptRoot 'NativeCodexSession.ps1')
    Add-Type -Path (Join-Path $PSScriptRoot 'DesktopShell.cs')

    if (-not (Test-Path -LiteralPath $iconPath -PathType Leaf)) {
        throw "The native Codex icon is missing: $iconPath"
    }
    $iconBytes = [IO.File]::ReadAllBytes($iconPath)
    $iconHash = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($iconBytes)).Replace('-', '').ToLowerInvariant()

    # Replace any helper that outlived its desktop before taking the mutex. Identity is
    # the full script path, never just the file name, so unrelated tray helpers of
    # other desktops are left alone. The old helper is asked to stop through its named
    # event and gets time to release the icon and mutex before a force stop.
    foreach ($old in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object {
            $_.ProcessId -ne $PID -and $_.CommandLine -and
            "$($_.CommandLine)".IndexOf($trayScript, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
            "$($_.CommandLine)".IndexOf('-File', [StringComparison]::OrdinalIgnoreCase) -ge 0
        })) {
        Write-TrayLog "replacing stale tray helper pid $($old.ProcessId)"
        try {
            $release = [Threading.EventWaitHandle]::OpenExisting($stopEventName)
            try { [void]$release.Set() } finally { $release.Dispose() }
        } catch { }
        $oldProcess = Get-Process -Id $old.ProcessId -ErrorAction SilentlyContinue
        if ($oldProcess) {
            try { [void]$oldProcess.WaitForExit(3000) } catch { }
            try {
                if (-not $oldProcess.HasExited) { Stop-Process -Id $old.ProcessId -Force -ErrorAction Stop }
            } catch { }
            $oldProcess.Dispose()
        }
    }

    $mutex = New-Object Threading.Mutex($false, 'Local\CodexDreamSkin.NativeTray')
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while ([DateTime]::UtcNow -lt $deadline) {
        try { $owned = $mutex.WaitOne(500) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if ($owned) { break }
    }
    if (-not $owned) { Write-TrayLog 'the native tray mutex stayed busy'; return }

    # A replacement helper (or an explicit deploy stop) signals this event instead of
    # killing the process, so the icon and the mutex are released in order.
    try {
        $script:stopEvent = New-Object Threading.EventWaitHandle($false, [Threading.EventResetMode]::AutoReset, $stopEventName)
    } catch { Write-TrayLog "stop event unavailable: $($_.Exception.Message)" }

    function Set-BoundSession {
        param([Parameter(Mandatory = $true)][object]$Session)
        if ($script:boundProcess) { $script:boundProcess.Dispose(); $script:boundProcess = $null }
        $script:boundPid = [int]$Session.OwnerPid
        $process = Get-Process -Id $script:boundPid -ErrorAction SilentlyContinue
        if (-not $process) { $script:boundPid = 0; return $false }
        try { [void]$process.Handle } catch { $process.Dispose(); $script:boundPid = 0; return $false }
        $script:boundProcess = $process
        return $true
    }

    function Get-BoundWindow {
        $process = $script:boundProcess
        if (-not $process) { return [IntPtr]::Zero }
        try { if ($process.HasExited) { return [IntPtr]::Zero } } catch { return [IntPtr]::Zero }
        $window = [CodexDreamSkin.DesktopShell]::FindCodexWindow($process.Id)
        if ($window -eq [IntPtr]::Zero) { try { $window = $process.MainWindowHandle } catch { } }
        if ($window -eq [IntPtr]::Zero) {
            try { $window = [CodexDreamSkin.DesktopShell]::FindWindow($process.Id) } catch { }
        }
        if ($window -ne [IntPtr]::Zero -and -not [CodexDreamSkin.DesktopShell]::Exists($window)) { $window = [IntPtr]::Zero }
        return $window
    }

    function Restore-CodexWindow {
        param([Parameter(Mandatory = $true)][string]$Source)
        $window = Get-BoundWindow
        if ($window -eq [IntPtr]::Zero) {
            Write-TrayLog "$Source found no window for pid $($script:boundPid)"
            return
        }
        $iconic = [CodexDreamSkin.DesktopShell]::IsIconicState($window)
        $visible = [CodexDreamSkin.DesktopShell]::IsVisible($window)
        [CodexDreamSkin.DesktopShell]::Focus($window)
        Write-TrayLog ("{0} restore pid={1} hwnd={2} before(iconic={3},visible={4}) after(visible={5},iconic={6})" -f
            $Source, $script:boundPid, $window,
            $iconic, $visible,
            [CodexDreamSkin.DesktopShell]::IsVisible($window),
            [CodexDreamSkin.DesktopShell]::IsIconicState($window))
    }

    $waitDeadline = [DateTime]::UtcNow.AddSeconds(60)
    $session = $null
    while (-not $session -and [DateTime]::UtcNow -lt $waitDeadline) {
        $session = Get-NativeCodexSession
        if (-not $session) { Start-Sleep -Milliseconds 500 }
    }
    if (-not $session) { Write-TrayLog 'no native Codex session appeared within 60s'; return }
    if (-not (Set-BoundSession -Session $session)) { Write-TrayLog 'the native Codex process vanished while binding'; return }
    $window = Get-BoundWindow
    Write-TrayLog ("bound pid={0} hwnd={1} icon={2} sha256={3}" -f $script:boundPid, $window, $iconPath, $iconHash)

    $icon = [Drawing.Icon]::new($iconPath)
    Write-TrayLog "icon loaded size=$($icon.Width)x$($icon.Height)"

    Add-Type -Path (Join-Path $PSScriptRoot 'DarkTrayMenu.cs') -ReferencedAssemblies System.Drawing,System.Windows.Forms
    $menu = New-Object DarkTrayMenu
    $exitItem = $menu.Items.Add('退出 Codex')
    # Right-click exit ends the native desktop and its app-server directly. No
    # confirmation dialog and no second prompt are shown.
    $exitItem.add_Click({
        $ownerId = [int]$script:boundPid
        Write-TrayLog "exit requested pid=$ownerId"
        $stopped = $false
        if ($ownerId -gt 0) {
            try { $stopped = Stop-NativeCodexProcessFamily -RootProcessId $ownerId -GraceSeconds 5 }
            catch { Write-TrayLog "exit failed: $($_.Exception.Message)" }
        }
        Write-TrayLog "exit finished pid=$ownerId stopped=$stopped"
        if ($notify) { $notify.Visible = $false }
        [Windows.Forms.Application]::ExitThread()
    })

    $notify = [Windows.Forms.NotifyIcon]::new()
    $notify.Icon = $icon
    $notify.Text = 'Codex（原生）'
    $notify.ContextMenuStrip = $menu
    $notify.add_MouseClick({
        param($sender, $eventArgs)
        if ($eventArgs.Button -ne [Windows.Forms.MouseButtons]::Left) { return }
        Restore-CodexWindow -Source 'left click'
    })

    $timer = [Windows.Forms.Timer]::new()
    $timer.Interval = 500
    $timer.add_Tick({
        try {
            if ($script:stopEvent -and $script:stopEvent.WaitOne(0)) {
                Write-TrayLog 'stop requested; releasing the tray icon'
                $notify.Visible = $false
                [Windows.Forms.Application]::ExitThread()
                return
            }
            $process = $script:boundProcess
            $exited = $true
            if ($process) {
                try { $process.Refresh(); $exited = $process.HasExited } catch { $exited = $true }
            }
            if ($exited) {
                $next = Get-NativeCodexSession
                if ($next -and (Set-BoundSession -Session $next)) {
                    Write-TrayLog ("rebound pid={0} hwnd={1}" -f $script:boundPid, (Get-BoundWindow))
                    return
                }
                Write-TrayLog 'native Codex session ended'
                $notify.Visible = $false
                [Windows.Forms.Application]::ExitThread()
                return
            }
            # The Store app registers its own notification icon on the same window.
            # Removing it keeps exactly one native Codex icon in the tray: ours.
            if ([DateTime]::UtcNow -ge $script:nextNativeSweep) {
                if ($script:boundPid -gt 0) {
                    $removed = [CodexDreamSkin.DesktopShell]::RemoveNativeTrayIcon($script:boundPid)
                    if ($null -eq $script:lastNativeRemoval -or $script:lastNativeRemoval -ne $removed) {
                        Write-TrayLog "native tray icon sweep pid=$($script:boundPid) removed=$removed"
                        $script:lastNativeRemoval = $removed
                    }
                }
                $script:nextNativeSweep = [DateTime]::UtcNow.AddSeconds(5)
            }
        } catch {
            Write-TrayLog "tick failed: $($_.Exception.Message)"
        }
    })

    $notify.Visible = $true
    $timer.Start()
    Write-TrayLog 'tray icon visible'
    [Windows.Forms.Application]::Run()
} catch {
    Write-TrayLog ('tray helper failed: ' + $_.Exception.Message)
} finally {
    if ($timer) { $timer.Dispose() }
    if ($notify) { $notify.Visible = $false; $notify.Dispose() }
    if ($menu) { $menu.Dispose() }
    if ($icon) { $icon.Dispose() }
    # Leaving the desktop hidden would strand it: no tray icon, no taskbar button.
    if ($script:boundPid -gt 0) { Restore-HiddenNativeWindow -ProcessId $script:boundPid }
    if ($script:stopEvent) { $script:stopEvent.Dispose() }
    if ($script:boundProcess) { $script:boundProcess.Dispose() }
    if ($owned) { try { $mutex.ReleaseMutex() } catch { } }
    if ($mutex) { $mutex.Dispose() }
}
