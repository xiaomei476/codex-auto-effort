# Requires the installed common-windows.ps1. Never adopt the parallel desktop ports.
function Get-NativeCodexStateRoot {
    $stateRoot = $env:DREAMSKIN_STATE_ROOT
    if ([string]::IsNullOrWhiteSpace($stateRoot)) {
        # Fallback for a direct dot-source without the exported root: <product>\local-install.
        $stateRoot = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'Data'
    }
    return $stateRoot
}

function Get-NativeCodexProfilePath {
    # One source of truth for the private profile: the DREAMSKIN_STATE_ROOT the watcher
    # exports, so a source checkout, a moved product directory and an installed engine
    # copy can never disagree about which --user-data-dir to accept.
    return [IO.Path]::GetFullPath((Join-Path (Get-NativeCodexStateRoot) 'native-codex-profile'))
}

function Get-NativeCodexParallelProfileRoot {
    # Parallel desktops (Magpie 9338, OpenAIEffort 9337, older test windows) use their
    # own browser profile under this directory. They must never be treated as a bare
    # Store cold start, even when their debug port differs from 9336.
    return [IO.Path]::GetFullPath((Join-Path (Get-NativeCodexStateRoot) 'desktop-profiles'))
}

function Get-NativeCodexDebugPorts {
    # Every --remote-debugging-port=N argument, whatever the number. A Chromium
    # argument is only accepted in the --flag=value form.
    param([AllowNull()][string]$CommandLine)
    if (-not $CommandLine) { return @() }
    return @([regex]::Matches($CommandLine, '(?i)(?:^|[\s"])--remote-debugging-port=(\d+)(?=$|[\s"])') |
        ForEach-Object { [int]$_.Groups[1].Value })
}

function Get-NativeCodexUserDataDir {
    param([AllowNull()][string]$CommandLine)
    if (-not $CommandLine) { return $null }
    $match = [regex]::Match($CommandLine, '(?i)(?:^|[\s"])--user-data-dir=(?:"(?<quoted>[^"]*)"|(?<plain>[^\s"]+))')
    if (-not $match.Success) { return $null }
    if ($match.Groups['quoted'].Success) { return $match.Groups['quoted'].Value }
    return $match.Groups['plain'].Value
}

function Test-NativeCodexPathUnder {
    param([AllowNull()][string]$Path, [AllowNull()][string]$Root)
    if ([string]::IsNullOrWhiteSpace($Path) -or [string]::IsNullOrWhiteSpace($Root)) { return $false }
    try {
        $fullPath = [IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
        $fullRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
    } catch { return $false }
    return $fullPath.Equals($fullRoot, [StringComparison]::OrdinalIgnoreCase) -or
        $fullPath.StartsWith($fullRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)
}

function Test-NativeCodexBareRootCommandLine {
    # A bare root is the Store desktop cold start that can never be themed: it has no
    # --remote-debugging-port at all and either no --user-data-dir (default store
    # profile) or the native 9336 profile. Anything with another debug port, or a
    # profile under desktop-profiles, is a parallel desktop and is left alone.
    param(
        [AllowNull()][string]$CommandLine,
        [Parameter(Mandatory = $true)][string]$NativeProfile,
        [Parameter(Mandatory = $true)][string]$ParallelProfileRoot
    )
    if ([string]::IsNullOrWhiteSpace($CommandLine)) { return $false }
    $ports = @(Get-NativeCodexDebugPorts -CommandLine $CommandLine)
    if ($ports.Count -gt 0) { return $false }
    $userDataDir = Get-NativeCodexUserDataDir -CommandLine $CommandLine
    if ([string]::IsNullOrWhiteSpace($userDataDir)) { return $true }
    if (Test-NativeCodexPathUnder -Path $userDataDir -Root $ParallelProfileRoot) { return $false }
    return Test-DreamSkinPathEqual -Left $userDataDir -Right $NativeProfile
}

function Get-NativeCodexSession {
    $port = 9336
    $endpoints = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
    if ($port -notin $endpoints.Port) { return }
    $profile = Get-NativeCodexProfilePath
    $verified = Get-DreamSkinVerifiedCdpIdentityForAnyRegistered -Port $port
    if (-not $verified) { return }
    $owners = @(Get-DreamSkinPortListeners -Port $port | Select-Object -ExpandProperty OwningProcess -Unique)
    if ($owners.Count -ne 1) { return }
    $owner = Get-CimInstance Win32_Process -Filter "ProcessId=$($owners[0])"
    if (-not $owner -or $owner.SessionId -ne (Get-Process -Id $PID).SessionId -or
        -not (Test-DreamSkinPathEqual -Left $owner.ExecutablePath -Right $verified.Codex.Executable)) { return }
    # Token match instead of a hand-rolled quote regex: the profile path contains
    # spaces, and the shared helper already handles both bare and quoted arguments.
    $commandLine = "$($owner.CommandLine)"
    if (-not (Test-DreamSkinCommandLineToken -CommandLine $commandLine -Token "--user-data-dir=$profile") -or
        -not (Test-DreamSkinCommandLineToken -CommandLine $commandLine -Token '--remote-debugging-port=9336') -or
        $commandLine -match '(?i)(?:^|\s)--type=') { return }
    [pscustomobject]@{Port=$port; BrowserId=$verified.Identity.BrowserId; OwnerPid=[int]$owner.ProcessId}
}

function Get-NativeCodexDesktopRoots {
    # Only window roots matter. Crashpad, GPU, renderer, utility and node service
    # processes all carry --type= and must never be treated as a desktop window.
    param([Parameter(Mandatory = $true)][object]$Codex)
    $nativeProfile = Get-NativeCodexProfilePath
    $parallelProfileRoot = Get-NativeCodexParallelProfileRoot
    $roots = @()
    foreach ($process in @(Get-DreamSkinCodexProcesses -Codex $Codex)) {
        $commandLine = "$($process.CommandLine)"
        if (-not $commandLine) { continue }
        if ($commandLine -match '(?i)(?:^|\s)--type=') { continue }
        $startedAt = $null
        try { $startedAt = (Get-Process -Id ([int]$process.ProcessId) -ErrorAction Stop).StartTime } catch { }
        $ports = @(Get-NativeCodexDebugPorts -CommandLine $commandLine)
        $userDataDir = Get-NativeCodexUserDataDir -CommandLine $commandLine
        $roots += [pscustomobject]@{
            ProcessId = [int]$process.ProcessId
            CommandLine = $commandLine
            CreationDate = "$($process.CreationDate)"
            StartedAt = $startedAt
            DebugPorts = $ports
            UserDataDir = $userDataDir
            HasDebugPort = [bool]($ports -contains 9336)
            HasAnyDebugPort = $ports.Count -gt 0
            IsParallelProfile = [bool](Test-NativeCodexPathUnder -Path $userDataDir -Root $parallelProfileRoot)
            IsBareRoot = [bool](Test-NativeCodexBareRootCommandLine -CommandLine $commandLine `
                -NativeProfile $nativeProfile -ParallelProfileRoot $parallelProfileRoot)
        }
    }
    return @($roots)
}

function Get-NativeCodexProcessFamily {
    # Every descendant of one desktop root, deepest first. Descents are resolved from
    # parent PID links only, so unrelated processes are never adopted.
    param([Parameter(Mandatory = $true)][int]$RootProcessId)
    $snapshot = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
    $byId = @{}
    foreach ($process in $snapshot) { $byId[[int]$process.ProcessId] = $process }
    $family = @()
    foreach ($process in $snapshot) {
        if ([int]$process.ProcessId -eq $RootProcessId) { continue }
        $cursor = [int]$process.ParentProcessId
        $depth = 1
        while ($cursor -gt 0 -and $depth -le 32) {
            if ($cursor -eq $RootProcessId) {
                $family += [pscustomobject]@{
                    ProcessId = [int]$process.ProcessId
                    Name = "$($process.Name)"
                    Depth = $depth
                    CreationDate = "$($process.CreationDate)"
                }
                break
            }
            $parent = $byId[$cursor]
            if (-not $parent) { break }
            $cursor = [int]$parent.ParentProcessId
            $depth++
        }
    }
    return @($family | Sort-Object -Property Depth -Descending)
}

function Stop-NativeCodexProcessFamily {
    # Graceful close first, then a verified force stop of the remaining family. Each
    # PID is re-read and compared with its creation stamp so a recycled PID is left alone.
    param(
        [Parameter(Mandatory = $true)][int]$RootProcessId,
        [switch]$Force,
        [int]$GraceSeconds = 6
    )
    $rootInfo = Get-CimInstance Win32_Process -Filter "ProcessId = $RootProcessId" -ErrorAction SilentlyContinue
    if (-not $rootInfo) { return $true }
    $rootCreation = "$($rootInfo.CreationDate)"
    $root = Get-Process -Id $RootProcessId -ErrorAction SilentlyContinue
    if (-not $root) { return $true }
    $family = @(Get-NativeCodexProcessFamily -RootProcessId $RootProcessId)
    foreach ($member in $family) {
        if ($member.ProcessId -eq $PID) { throw 'Refusing to stop the monitor process family.' }
    }
    if (-not $Force) {
        try { [void]$root.CloseMainWindow() } catch { }
        $deadline = (Get-Date).AddSeconds($GraceSeconds)
        while ((Get-Date) -lt $deadline) {
            $root.Refresh()
            if ($root.HasExited) { break }
            Start-Sleep -Milliseconds 200
        }
    }
    foreach ($member in $family) {
        $current = Get-CimInstance Win32_Process -Filter "ProcessId = $($member.ProcessId)" -ErrorAction SilentlyContinue
        if (-not $current -or "$($current.CreationDate)" -ne $member.CreationDate) { continue }
        try { Stop-Process -Id $member.ProcessId -Force -ErrorAction Stop } catch { }
    }
    # The root itself is re-verified as well, so a recycled PID is never stopped.
    $currentRoot = Get-CimInstance Win32_Process -Filter "ProcessId = $RootProcessId" -ErrorAction SilentlyContinue
    if ($currentRoot -and "$($currentRoot.CreationDate)" -eq $rootCreation) {
        try { Stop-Process -Id $RootProcessId -Force -ErrorAction Stop } catch { }
    }
    try { [void]$root.WaitForExit(10000) } catch { }
    $remaining = Get-CimInstance Win32_Process -Filter "ProcessId = $RootProcessId" -ErrorAction SilentlyContinue
    return -not ($remaining -and "$($remaining.CreationDate)" -eq $rootCreation)
}

function Show-NativeCodexWindow {
    param([Parameter(Mandatory = $true)][int]$ProcessId)
    if ($ProcessId -le 0) { return $false }
    try {
        Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
        if ([Microsoft.VisualBasic.Interaction]::AppActivate($ProcessId)) { return $true }
    } catch { }
    try {
        if (-not ('CodexDreamSkin.DesktopShell' -as [type])) {
            Add-Type -Path (Join-Path $PSScriptRoot 'DesktopShell.cs') -ErrorAction Stop
        }
        # MainWindowHandle reports IntPtr.Zero for a window hidden with SW_HIDE, so a
        # hidden window is located through EnumWindows by class and title instead.
        $handle = [CodexDreamSkin.DesktopShell]::FindCodexWindow($ProcessId)
        if ($handle -eq [IntPtr]::Zero) {
            try { $handle = (Get-Process -Id $ProcessId -ErrorAction Stop).MainWindowHandle } catch { }
        }
        if ([IntPtr]::Zero -eq $handle) { return $false }
        [CodexDreamSkin.DesktopShell]::Focus($handle)
        return $true
    } catch { return $false }
}

function Start-NativeCodexDebugInstance {
    # Same entry the desktop shortcut uses: the registered Store alias plus the debug
    # port and this product's private profile. No AppX files, signing or ACL are touched.
    param(
        [Parameter(Mandatory = $true)][object]$Codex,
        [Parameter(Mandatory = $true)][string]$Profile,
        [Parameter(Mandatory = $true)][string]$WorkingDirectory
    )
    Assert-DreamSkinCodexDirectLaunchTarget -Codex $Codex
    $arguments = @(
        '--remote-debugging-address=127.0.0.1',
        '--remote-debugging-port=9336',
        "--user-data-dir=$Profile"
    )
    $argumentLine = ConvertTo-DreamSkinArgumentLine -Arguments $arguments
    $alias = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\chatgpt-desktop.exe'
    $executable = if (Test-Path -LiteralPath $alias -PathType Leaf) { $alias } else { "$($Codex.Executable)" }
    $process = Start-Process -FilePath $executable -ArgumentList $argumentLine `
        -WorkingDirectory $WorkingDirectory -PassThru -ErrorAction Stop
    try {
        if ($process.Id -le 0) { throw 'Windows did not return a Codex process ID after launch.' }
        return [int]$process.Id
    } finally { $process.Dispose() }
}

function Wait-NativeCodexSession {
    param([int]$TimeoutSeconds = 45, [int]$OwnerProcessId = 0)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        $session = Get-NativeCodexSession
        if ($session -and ($OwnerProcessId -le 0 -or $session.OwnerPid -eq $OwnerProcessId)) { return $session }
        Start-Sleep -Milliseconds 500
    }
    return $null
}
