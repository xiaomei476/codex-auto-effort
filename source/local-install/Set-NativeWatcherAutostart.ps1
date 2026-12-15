[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Enable','Disable','Start')]
    [string]$Mode,
    [switch]$Plan
)

# The watcher must survive every launcher. A Start-Process child of a CLI session
# dies with that session's Job Object (Windows kills the whole child tree on close),
# and a console-hosted action can receive CTRL_CLOSE_EVENT and exit with
# 0xC000013A. A per-user, interactive-logon task whose action is a GUI-subsystem
# wscript host is parented by the Task Scheduler service and never owns a console.
#
# Belt and braces: a second trigger repeats every minute for ten years with
# MultipleInstances=IgnoreNew. If the monitor ever exits for any reason, Task
# Scheduler revives it within one minute, and concurrent starts collapse into one.
$ErrorActionPreference = 'Stop'
$sourceRoot = Split-Path -Parent $PSScriptRoot
$productRoot = Split-Path -Parent $sourceRoot
$watcher = Join-Path $PSScriptRoot 'Watch-NativeCodex.ps1'
$tray = Join-Path $PSScriptRoot 'Tray-NativeCodex.ps1'
$hiddenLauncher = Join-Path $PSScriptRoot 'Start-HiddenPowerShell.vbs'
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$wscript = Join-Path $env:SystemRoot 'System32\wscript.exe'
$arguments = '//B //Nologo "' + $hiddenLauncher + '" "' + $watcher + '"'
$taskName = 'CodexDreamSkinNativeWatcher'
$legacyShortcutPath = Join-Path ([Environment]::GetFolderPath('Startup')) 'Codex Dream Skin.lnk'
$iconPath = Join-Path $productRoot 'App\codex-native-package.ico'

function Remove-LegacyStartupShortcut {
    if (Test-Path -LiteralPath $legacyShortcutPath) { Remove-Item -LiteralPath $legacyShortcutPath -Force }
}

function Get-VerifiedScriptProcessId {
    param([Parameter(Mandatory = $true)][string]$ScriptPath)
    return @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object {
        $_.CommandLine -and
        "$($_.CommandLine)".IndexOf($ScriptPath, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
        "$($_.CommandLine)".IndexOf('-File', [StringComparison]::OrdinalIgnoreCase) -ge 0
    } | Select-Object -ExpandProperty ProcessId)
}

function Stop-VerifiedScriptProcess {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [int]$TimeoutSeconds = 10
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        $running = @(Get-VerifiedScriptProcessId -ScriptPath $ScriptPath)
        if ($running.Count -eq 0) { return }
        foreach ($runningId in $running) {
            if ([int]$runningId -eq $PID) { continue }
            try { Stop-Process -Id ([int]$runningId) -Force -ErrorAction Stop } catch { }
        }
        if ((Get-Date) -ge $deadline) { return }
        Start-Sleep -Milliseconds 200
    }
}

function Stop-NativeTrayHelper {
    # Ask the helper to release its icon and mutex before the deploy force-stops it.
    try {
        $release = [Threading.EventWaitHandle]::OpenExisting('Local\CodexDreamSkin.NativeTray.Stop')
        try { [void]$release.Set() } finally { $release.Dispose() }
    } catch { }
    Stop-VerifiedScriptProcess -ScriptPath $tray -TimeoutSeconds 6
}

function Write-WatcherEvent {
    param([Parameter(Mandatory = $true)][string]$Message)
    try {
        $folder = Join-Path $productRoot 'work\native-codex'
        [void][IO.Directory]::CreateDirectory($folder)
        $encoding = New-Object Text.UTF8Encoding($false)
        [IO.File]::AppendAllText((Join-Path $folder 'monitor.log'), "$(Get-Date -Format o) $Message`r`n", $encoding)
    } catch { }
}

function Restore-NativeCodexHiddenWindow {
    # Disable stops the watcher, the tray helper and the injector. If the bound
    # desktop is hidden in the tray at that moment it would be left with no entry
    # point at all, so it is shown before anything is stopped. The desktop itself is
    # never closed, restarted or altered beyond visibility.
    if ([string]::IsNullOrWhiteSpace($env:DREAMSKIN_STATE_ROOT)) {
        $env:DREAMSKIN_STATE_ROOT = Join-Path $productRoot 'Data'
    }
    $engineCommon = Join-Path $productRoot 'Data\engine\scripts\common-windows.ps1'
    if (-not (Test-Path -LiteralPath $engineCommon -PathType Leaf)) { return }
    try {
        . $engineCommon
        . (Join-Path $PSScriptRoot 'NativeCodexSession.ps1')
        $session = Get-NativeCodexSession
        if (-not $session) { return }
        if (-not ('CodexDreamSkin.DesktopShell' -as [type])) {
            Add-Type -Path (Join-Path $PSScriptRoot 'DesktopShell.cs') -ErrorAction Stop
        }
        $window = [CodexDreamSkin.DesktopShell]::FindCodexWindow([int]$session.OwnerPid)
        if ($window -eq [IntPtr]::Zero) { return }
        if ([CodexDreamSkin.DesktopShell]::IsVisible($window)) { return }
        if ([CodexDreamSkin.DesktopShell]::IsIconicState($window)) {
            [CodexDreamSkin.DesktopShell]::Focus($window)
        } else {
            [CodexDreamSkin.DesktopShell]::Show($window)
        }
        Start-Sleep -Milliseconds 250
        Write-WatcherEvent ("disable restored hidden native window pid={0} hwnd={1} visible={2}" -f
            $session.OwnerPid, $window, [CodexDreamSkin.DesktopShell]::IsVisible($window))
    } catch { Write-WatcherEvent "disable restore failed: $($_.Exception.Message)" }
}

function Stop-OrphanedInjector {
    # Task Scheduler ends the action process, but the node child it spawned can survive
    # as an orphan that keeps injector.log and the CDP socket. Identity is re-verified
    # (this product's node + this product's injector.mjs + --watch) before any stop.
    $node = Join-Path $productRoot 'Dependencies\Node\node.exe'
    $injector = Join-Path $productRoot 'Data\engine\scripts\injector.mjs'
    foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name='node.exe'" -ErrorAction SilentlyContinue)) {
        if ("$($process.ExecutablePath)" -ine $node) { continue }
        $commandLine = "$($process.CommandLine)"
        if ($commandLine.IndexOf($injector, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        if ($commandLine.IndexOf('--watch', [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        try { Stop-Process -Id ([int]$process.ProcessId) -Force -ErrorAction Stop } catch { }
    }
}

function Write-NativeCodexIconFromPackage {
    # The tray must use the official OpenAI.Codex artwork, never the blue O of the
    # parallel desktop and never the Dream Skin icon. The ICO stores the package's
    # PNG bytes unchanged, exactly like the desktop shortcut icon.
    param([Parameter(Mandatory = $true)][string]$Destination)
    . (Join-Path $productRoot 'Data\engine\scripts\common-windows.ps1')
    $codex = Get-DreamSkinCodexInstall
    $assets = Join-Path "$($codex.PackageRoot)" 'Assets'
    $entries = @()
    foreach ($file in @(Get-ChildItem -LiteralPath $assets -Filter 'Square44x44Logo.targetsize-*_altform-unplated.png' -File -ErrorAction Stop)) {
        if ($file.Name -notmatch '^Square44x44Logo\.targetsize-(\d+)_altform-unplated\.png$') { continue }
        $size = [int]$Matches[1]
        $bytes = [IO.File]::ReadAllBytes($file.FullName)
        if ($bytes.Length -lt 24 -or $bytes[0] -ne 0x89 -or $bytes[1] -ne 0x50 -or $bytes[2] -ne 0x4E -or $bytes[3] -ne 0x47) {
            throw "Unexpected icon asset: $($file.FullName)"
        }
        $width = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($bytes, 16))
        $height = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($bytes, 20))
        if ($width -ne $size -or $height -ne $size) { throw "Icon asset size mismatch: $($file.Name)" }
        $entries += [pscustomobject]@{ Size = $size; Bytes = $bytes }
    }
    $entries = @($entries | Sort-Object Size)
    if ($entries.Count -lt 5) { throw 'The official Codex package does not expose the expected icon assets.' }
    $directory = Split-Path -Parent $Destination
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { throw "Missing icon directory: $directory" }
    $temporary = "$Destination.tmp"
    $stream = [IO.File]::Open($temporary, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $writer = New-Object IO.BinaryWriter($stream)
        try {
            $writer.Write([uint16]0); $writer.Write([uint16]1); $writer.Write([uint16]$entries.Count)
            $offset = 6 + 16 * $entries.Count
            foreach ($entry in $entries) {
                $dimension = if ($entry.Size -ge 256) { 0 } else { $entry.Size }
                $writer.Write([byte]$dimension); $writer.Write([byte]$dimension)
                $writer.Write([byte]0); $writer.Write([byte]0)
                $writer.Write([uint16]1); $writer.Write([uint16]32)
                $writer.Write([uint32]$entry.Bytes.Length); $writer.Write([uint32]$offset)
                $offset += $entry.Bytes.Length
            }
            foreach ($entry in $entries) { $writer.Write($entry.Bytes) }
            $writer.Flush()
        } finally { $writer.Dispose() }
    } finally { $stream.Dispose() }
    Move-Item -LiteralPath $temporary -Destination $Destination -Force
}

function Assert-NativeCodexIcon {
    if (-not (Test-Path -LiteralPath $iconPath -PathType Leaf)) {
        Write-NativeCodexIconFromPackage -Destination $iconPath
    }
    $bytes = [IO.File]::ReadAllBytes($iconPath)
    if ($bytes.Length -lt 1024 -or $bytes[0] -ne 0 -or $bytes[1] -ne 0 -or $bytes[2] -ne 1 -or $bytes[3] -ne 0) {
        throw "The native Codex icon is not a valid ICO file: $iconPath"
    }
    $count = [BitConverter]::ToUInt16($bytes, 4)
    if ($count -lt 5) { throw "The native Codex icon has too few sizes: $iconPath" }
}

if ($Mode -eq 'Disable') {
    if ($Plan) {
        [ordered]@{Mode = 'Disable'; TaskName = $taskName; LegacyShortcut = $legacyShortcutPath; TrayHelper = $tray} | ConvertTo-Json
        return
    }
    # Show a hidden desktop before the tray helper disappears with the last entry point.
    Restore-NativeCodexHiddenWindow
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($task) {
        if ("$($task.State)" -eq 'Running') { Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue }
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    }
    # Let the action process unwind before sweeping, otherwise its 5 s loop can
    # respawn the injector right after the sweep.
    Stop-VerifiedScriptProcess -ScriptPath $watcher -TimeoutSeconds 10
    Stop-NativeTrayHelper
    Stop-OrphanedInjector
    Remove-LegacyStartupShortcut
    return
}

foreach ($file in @($powershell, $wscript, $watcher, $tray, $hiddenLauncher)) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing watcher dependency: $file" }
}
if (-not $Plan) { Assert-NativeCodexIcon }

# Interactive logon keeps the monitor in the signed-in desktop session (SessionId of
# the console user, never Session 0). Get-NativeCodexSession adopts a Codex window only
# when it runs in this same session, so a service-session task could never theme it.
$userId = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$logonTrigger = New-ScheduledTaskTrigger -AtLogOn -User $userId
# An explicit repeating trigger is independent of RestartCount and fires even when
# the previous action exited so early that Task Scheduler recorded no failure.
$repeatTrigger = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(-1)) `
    -RepetitionInterval (New-TimeSpan -Minutes 1) -RepetitionDuration (New-TimeSpan -Days 3650)
$triggers = @($logonTrigger, $repeatTrigger)

if ($Plan) {
    [ordered]@{
        Mode = $Mode; TaskName = $taskName; Executable = $wscript; Arguments = $arguments
        HiddenLauncher = $hiddenLauncher; WorkingDirectory = $productRoot; UserId = $userId
        LogonType = 'Interactive'; RunLevel = 'Limited'
        Triggers = @('AtLogOn', 'Once with PT1M repetition for P3650D')
        MultipleInstances = 'IgnoreNew'; RestartCount = 999; RestartIntervalMinutes = 1
        ExecutionTimeLimit = 'Unlimited'; Watcher = $watcher; Tray = $tray
        Icon = $iconPath; LegacyShortcut = $legacyShortcutPath
    } | ConvertTo-Json
    return
}

# Replace a live instance in a deterministic order: task first, then the action
# process tree, then the orphan injector. Registering -Force over a running action
# would otherwise leave two monitors racing for the mutex.
$existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($existing) {
    if ("$($existing.State)" -eq 'Running') { Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue }
    Stop-VerifiedScriptProcess -ScriptPath $watcher -TimeoutSeconds 10
    Stop-NativeTrayHelper
    Stop-OrphanedInjector
}

$action = New-ScheduledTaskAction -Execute $wscript -Argument $arguments -WorkingDirectory $productRoot
$principal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel Limited
# The watcher is a deliberate infinite loop: TimeLimit 0 disables the default 3-day
# kill, IgnoreNew makes repeated Enable/Start and the minute repetition idempotent,
# and RestartCount covers a crash or a forced logoff-style termination.
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -StartWhenAvailable `
    -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $triggers -Principal $principal `
    -Settings $settings -Description 'Watch the native Codex desktop for Dream Skin theme changes' -Force | Out-Null

$registered = Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
$logonCount = @($registered.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' }).Count
$repeatCount = @($registered.Triggers | Where-Object {
    $_.Repetition -and "$($_.Repetition.Interval)".ToUpperInvariant() -eq 'PT1M'
}).Count
if ($logonCount -lt 1) { throw 'The watcher task lost its AtLogOn trigger.' }
if ($repeatCount -lt 1) { throw 'The watcher task did not keep the PT1M repetition trigger.' }
if ("$($registered.Settings.MultipleInstances)" -ne 'IgnoreNew') { throw 'The watcher task is not IgnoreNew.' }
if ("$($registered.Actions[0].Execute)" -ine $wscript) { throw 'The watcher action is not the console-free wscript host.' }
if ("$($registered.Actions[0].Arguments)".IndexOf($hiddenLauncher, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
    throw 'The watcher action does not use Start-HiddenPowerShell.vbs.'
}

Remove-LegacyStartupShortcut
Start-ScheduledTask -TaskName $taskName
