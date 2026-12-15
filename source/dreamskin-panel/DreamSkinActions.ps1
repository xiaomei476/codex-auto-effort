[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Apply', 'Import', 'Image', 'Community', 'Pause', 'Resume',
        'Transparency', 'Delete', 'Save', 'OpenThemes', 'OpenImages', 'CheckUpdate',
        'Autostart', 'Language', 'Links', 'Status', 'Close')]
    [string]$Action,
    [string]$ThemeDirectory,
    [string]$ArchivePath,
    [string]$ImagePath,
    [string]$Version,
    [string]$ThemeId,
    [int]$Value = -1,
    [string]$Name,
    [string]$Enabled,
    [string]$Language,
    [int]$Port = 0
)

$ErrorActionPreference = 'Stop'
# The panel runs from <root>\App\codex-dream-skin-panel after deployment and from
# <root>\source\local-install\codex-panel in the repository, so walk up to the
# folder that actually holds the engine.
$productRoot = $env:DREAMSKIN_PRODUCT_ROOT
$anchorState = $env:DREAMSKIN_STATE_ROOT
if ($productRoot -and -not $anchorState -and -not (Test-Path -LiteralPath (Join-Path $productRoot 'Data\engine\scripts\theme-windows.ps1') -PathType Leaf)) {
    $productRoot = $null
}
$probe = $PSScriptRoot
for ($index = 0; -not $productRoot -and $index -lt 4; $index++) {
    $probe = Split-Path -Parent $probe
    if (-not $probe) { break }
    if (Test-Path -LiteralPath (Join-Path $probe 'Data\engine\scripts\theme-windows.ps1') -PathType Leaf) {
        $productRoot = $probe
        break
    }
}
if (-not $productRoot) {
    # The plugin cache copy lives under %USERPROFILE%\.codex\plugins\cache, too deep to
    # reach the product folder by walking up, so honour an explicit root first and then
    # read the install path the plugin manifest already records next to this script.
    $declared = $env:DREAMSKIN_PRODUCT_ROOT
    if ($declared -and (Test-Path -LiteralPath (Join-Path $declared 'Data\engine\scripts\theme-windows.ps1') -PathType Leaf)) {
        $productRoot = [IO.Path]::GetFullPath($declared)
    }
}
if (-not $productRoot) {
    $manifest = Join-Path $PSScriptRoot 'mcp.json'
    if (Test-Path -LiteralPath $manifest -PathType Leaf) {
        try {
            $entry = (Get-Content -LiteralPath $manifest -Raw -Encoding UTF8 | ConvertFrom-Json).mcpServers.'dreamskin-panel'
            if ($entry -and $entry.args -and $entry.args.Count -ge 2) {
                $candidate = [string]$entry.args[$entry.args.Count - 1]
                if (Test-Path -LiteralPath (Join-Path $candidate 'Data\engine\scripts\theme-windows.ps1') -PathType Leaf) {
                    $productRoot = [IO.Path]::GetFullPath($candidate)
                }
            }
        } catch { }
    }
}
if (-not $productRoot) { throw 'The Dream Skin product root was not found.' }
$sourceRoot = Join-Path $productRoot 'source'
$stateRoot = if ($env:DREAMSKIN_STATE_ROOT) { $env:DREAMSKIN_STATE_ROOT } else { Join-Path $productRoot 'Data' }
$engineScripts = Join-Path $stateRoot 'engine\scripts'
$utf8 = New-Object Text.UTF8Encoding($false)
$env:DREAMSKIN_STATE_ROOT = $stateRoot
try { [Console]::OutputEncoding = $utf8 } catch { }

$result = [ordered]@{ ok = $false; action = $Action; message = ''; details = $null }
try {
    # Keep the module roots so the engine's SHA-256 helper resolves here and in
    # the child processes this bridge starts.
    if ([string]::IsNullOrWhiteSpace($env:PSModulePath)) {
        $env:PSModulePath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\Modules'
    }
    # The engine validates image metadata through the bundled Node runtime.
    $nodeRoot = Join-Path $productRoot 'Dependencies\Node'
    if (Test-Path -LiteralPath (Join-Path $nodeRoot 'node.exe') -PathType Leaf) {
        $env:PATH = $nodeRoot + ';' + $env:PATH
    }
    if (-not (Test-Path -LiteralPath (Join-Path $engineScripts 'theme-windows.ps1') -PathType Leaf)) {
        throw 'The Dream Skin engine is not prepared on this machine.'
    }
    . (Join-Path $engineScripts 'common-windows.ps1')
    . (Join-Path $engineScripts 'theme-windows.ps1')
    . (Join-Path $engineScripts 'localization-windows.ps1')
    $paths = Get-DreamSkinThemePaths -StateRoot $stateRoot
    $preferencesPath = Join-Path $stateRoot 'theme-preferences.json'

    function Get-PanelNativeSession {
        . (Join-Path $sourceRoot 'local-install\NativeCodexSession.ps1')
        $session = Get-NativeCodexSession
        if (-not $session) { throw '未连接到原生 Codex。请打开 Codex 并等待后台监视就绪。' }
        return $session
    }

    function Show-DreamSkinLiveWindow {
        param([Parameter(Mandatory = $true)]$Session)
        $owner = Get-Process -Id $Session.OwnerPid -ErrorAction SilentlyContinue
        if (-not $owner) { return }
        $handle = $owner.MainWindowHandle
        if ([IntPtr]::Zero -eq $handle) { return }
        if (-not ('DreamSkin.WindowRestore' -as [type])) {
            Add-Type -Namespace DreamSkin -Name WindowRestore -MemberDefinition @"
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
"@ -ErrorAction Stop
        }
        if ([DreamSkin.WindowRestore]::IsIconic($handle)) {
            [void][DreamSkin.WindowRestore]::ShowWindow($handle, 9)
            Start-Sleep -Milliseconds 700
        }
    }


    switch ($Action) {
        'Apply' {
            if (-not $ThemeDirectory) { throw 'A theme directory is required.' }
            $session = Get-PanelNativeSession
            Show-DreamSkinLiveWindow -Session $session
            $selected = Use-DreamSkinSavedTheme -ThemeDirectory $ThemeDirectory -StateRoot $stateRoot
            $null = Set-DreamSkinPaused -Paused $false -StateRoot $stateRoot
            $node = Get-DreamSkinNodeRuntime
            $verify = Invoke-DreamSkinNative -FilePath $node.Path -ArgumentList @(
                (Join-Path $engineScripts 'injector.mjs'), '--verify', '--port', "$($session.Port)",
                '--browser-id', $session.BrowserId, '--theme-dir', $paths.Active, '--timeout-ms', '12000'
            ) -DiscardStderr
            $confirmed = $false
            if ($verify.ExitCode -eq 0) {
                $report = ($verify.Output -join "`n") | ConvertFrom-Json
                $confirmed = @($report.targets | Where-Object { $_.result.pass -and $_.result.themeId -ceq $selected.Theme.id }).Count -gt 0
            }
            if (-not $confirmed) { throw '已更新活动主题，原生 Codex 尚未通过显示验证。请打开窗口后重试。' }
            $result.ok = $true
            $result.message = '原生 Codex 窗口已验证新主题。'
            $result.details = [ordered]@{ id = $selected.Theme.id; name = $selected.Theme.name; port = $session.Port }
        }
        'Import' {
            if (-not $ArchivePath) { throw 'A ZIP path is required.' }
            if (-not (Test-Path -LiteralPath $ArchivePath -PathType Leaf)) { throw 'The ZIP file was not found.' }
            $imported = Import-DreamSkinThemeZip -ArchivePath $ArchivePath -StateRoot $stateRoot
            $result.ok = $true
            $result.message = '已导入主题库，选中后才会应用。'
            $result.details = $imported
        }
        'Image' {
            if (-not $ImagePath) { throw 'An image path is required.' }
            if (-not (Test-Path -LiteralPath $ImagePath -PathType Leaf)) { throw 'The image file was not found.' }
            Set-DreamSkinActiveThemeImage -ImagePath $ImagePath -StateRoot $stateRoot
            $result.ok = $true
            $result.message = '已更新活动主题壁纸。'
        }
        'Community' {
            if (-not $Version) { throw '请填写社区主题版本号或详情页地址。' }
            # The one-click baseline verifies a skinned window, so the watcher
            # has to exist before the engine reaches its verification step.
            $session = Get-PanelNativeSession
            # Accept a bare ver_ id or a dreamskin.cc detail link.
            $candidate = $Version.Trim()
            if ($candidate -match '/themes/(ver_[a-z0-9]{8,64})') { $candidate = $Matches[1] }
            if ($candidate -notmatch '^ver_[a-z0-9]{8,64}$') { throw '社区主题版本号无效，应为 ver_… 或主题详情页地址。' }
            $uri = 'dreamskin://apply?version=' + $candidate
            $communityScript = Join-Path $engineScripts 'apply-community-theme.ps1'
            if (-not (Test-Path -LiteralPath $communityScript -PathType Leaf)) { throw 'The community apply script is missing.' }
            # NonInteractive keeps the confirmation dialog out of this request while
            # still running the engine's download, hash, import and rollback path.
            # Native stderr must not terminate the action: with ErrorActionPreference
            # Stop, merging 2>&1 would throw on the engine's first stderr line and
            # hide the JSON result.
            $previousPreference = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $raw = & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $communityScript `
                    -Uri $uri -NativeBrowserId $session.BrowserId -NativePort $session.Port -NonInteractive -Json 2>&1
            } finally {
                $ErrorActionPreference = $previousPreference
            }
            $text = ($raw | Out-String).Trim()
            $parsed = $null
            foreach ($line in ($text -split "`r?`n")) {
                $trimmed = $line.Trim()
                if (-not $trimmed.StartsWith('{')) { continue }
                try { $parsed = $trimmed | ConvertFrom-Json } catch { }
            }
            if ($null -ne $parsed -and $parsed.ok) {
                if ($parsed.canceled) {
                    $result.message = '已取消应用。'
                    break
                }
                $result.ok = $true
                $result.message = "社区主题已应用：$($parsed.name)。"
                $result.details = $parsed
            } else {
                $detail = if ($null -ne $parsed) {
                    (("$($parsed.message) $($parsed.error)").Trim())
                } else { $text }
                $detail = ($detail -replace '\s+', ' ').Trim()
                if ($detail -match 'not the exact theme currently visible') {
                    throw '当前 Codex 窗口显示的外观和主题库里的当前主题对不上（或桌面端没在运行）。先点一次「应用」刷新，再试社区主题。'
                }
                if ($detail -match 'requires an active, unpaused') {
                    throw '皮肤处于暂停状态，请先点「继续显示」再应用社区主题。'
                }
                throw $detail
            }
        }
        'Pause' {
            $session = Get-PanelNativeSession
            Set-DreamSkinPaused -Paused $true -StateRoot $stateRoot
            $result.ok = $true
            $result.message = '已暂停皮肤显示。'
        }
        'Resume' {
            $session = Get-PanelNativeSession
            Set-DreamSkinPaused -Paused $false -StateRoot $stateRoot
            $result.ok = $true
            $result.message = '已恢复皮肤显示。'
        }
        'Transparency' {
            if (-not $ThemeId -or $ThemeId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$') {
                throw 'A valid theme id is required.'
            }
            if ($Value -lt 0 -or $Value -gt 100) { throw 'Transparency must be between 0 and 100.' }
            $session = Get-PanelNativeSession
            Show-DreamSkinLiveWindow -Session $session
            $directory = Join-Path $paths.Saved $ThemeId
            if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
                throw 'The theme was not found in the saved library.'
            }
            $data = $null
            if (Test-Path -LiteralPath $preferencesPath -PathType Leaf) {
                $data = Get-Content -LiteralPath $preferencesPath -Raw -Encoding UTF8 | ConvertFrom-Json
            }
            if ($null -eq $data -or $data.schemaVersion -ne 1 -or $null -eq $data.themes) {
                $data = [pscustomobject]@{ schemaVersion = 1; themes = [pscustomobject]@{} }
            }
            $themes = [ordered]@{}
            if ($data.themes) {
                foreach ($property in $data.themes.PSObject.Properties) {
                    $themes[$property.Name] = $property.Value
                }
            }
            $themes[$ThemeId] = [pscustomobject]@{ transparency = [int]$Value }
            $payload = [ordered]@{ schemaVersion = 1; themes = $themes }
            $json = $payload | ConvertTo-Json -Depth 6
            $temporary = $preferencesPath + '.tmp'
            [IO.File]::WriteAllText($temporary, $json, $utf8)
            Move-Item -LiteralPath $temporary -Destination $preferencesPath -Force
            $result.ok = $true
            $result.message = "透明度已设为 $Value%，后台监视器将刷新窗口。"
            $result.details = [ordered]@{ themeId = $ThemeId; transparency = [int]$Value }
        }
        'Delete' {
            if (-not $ThemeDirectory) { throw 'A theme directory is required.' }
            $leaf = Split-Path -Leaf $ThemeDirectory
            if (-not $leaf -or $leaf -match '[\\/:*?"<>|]' -or $leaf.StartsWith('.')) {
                throw 'The theme directory name is not safe to remove.'
            }
            $target = Join-Path $paths.Saved $leaf
            if (-not (Test-Path -LiteralPath $target -PathType Container)) { throw 'The theme was not found.' }
            $active = $null
            try { $active = Read-DreamSkinTheme -ThemeDirectory $paths.Active -SkipImageMetadata } catch { }
            if ($null -ne $active -and $null -ne $active.Theme -and $active.Theme.id -eq $leaf) {
                throw '这个主题正在使用中，请先切换到别的主题再删除。'
            }
            Remove-DreamSkinManagedDirectoryVerified -Path $target -Root $paths.Root
            $result.ok = $true
            $result.message = "已删除主题 $leaf。"
            $result.details = [ordered]@{ directory = $leaf }
        }
        'Save' {
            if (-not $Name) { throw 'A theme name is required.' }
            $saved = Save-DreamSkinCurrentTheme -Name $Name -StateRoot $stateRoot
            $result.ok = $true
            $result.message = "已保存当前主题：$($saved.Theme.name)。"
            $result.details = [ordered]@{ id = $saved.Theme.id; name = $saved.Theme.name }
        }
        'OpenThemes' {
            Start-Process -FilePath explorer.exe -ArgumentList (ConvertTo-DreamSkinProcessArgument -Value $paths.Saved) | Out-Null
            $result.ok = $true
            $result.message = '已打开主题文件夹。'
        }
        'OpenImages' {
            Start-Process -FilePath explorer.exe -ArgumentList (ConvertTo-DreamSkinProcessArgument -Value $paths.Images) | Out-Null
            $result.ok = $true
            $result.message = '已打开图片文件夹。'
        }
        'CheckUpdate' {
            $script = Join-Path $engineScripts 'check-update.ps1'
            $previousPreference = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $raw = & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $script -Json 2>&1
            } finally {
                $ErrorActionPreference = $previousPreference
            }
            $text = ($raw | Out-String).Trim()
            $update = $null
            try { $update = $text | ConvertFrom-Json } catch { }
            $result.ok = $true
            if ($update) {
                $result.message = if ($update.updateAvailable) { "有新版本 $($update.latestVersion)。" } else { "已是最新版本 $($update.currentVersion)。" }
                $result.details = $update
            } else {
                $result.message = '检查更新完成。'
                $result.details = [ordered]@{ output = $text }
            }
        }
        'Autostart' {
            $enabled = $Enabled -eq 'true'
            $mode = if ($enabled) { 'Enable' } else { 'Disable' }
            & (Join-Path $sourceRoot 'local-install\Set-NativeWatcherAutostart.ps1') -Mode $mode | Out-Null
            $result.ok = $true
            $result.message = if ($enabled) { '已开启登录时后台监视。' } else { '已关闭登录时后台监视。' }
            $result.details = [ordered]@{ enabled = $enabled }
        }
        'Language' {
            if ($Language -notin @('system', 'en-US', 'zh-CN')) { throw 'Unsupported language selection.' }
            Set-DreamSkinLanguage -Language $Language -StateRoot $stateRoot
            $result.ok = $true
            $result.message = "界面语言已设为 $Language，托盘与面板下次打开时生效。"
            $result.details = [ordered]@{ language = $Language }
        }
        'Close' {
            if ($Port -lt 1024 -or $Port -gt 65535) { throw 'A desktop port is required.' }
            $closeScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'local-install\Close-DreamSkinDesktop.ps1'
            if (-not (Test-Path -LiteralPath $closeScript -PathType Leaf)) {
                $closeScript = Join-Path $sourceRoot 'local-install\Close-DreamSkinDesktop.ps1'
            }
            if (-not (Test-Path -LiteralPath $closeScript -PathType Leaf)) { throw 'The close helper is missing.' }
            $previousPreference = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $raw = & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $closeScript -Port $Port -Force 2>&1
            } finally {
                $ErrorActionPreference = $previousPreference
            }
            $text = (($raw | Out-String).Trim() -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)
            if ($text -notmatch 'free') { throw ($text | Out-String).Trim() }
            $result.ok = $true
            $result.message = "已关闭端口 $Port 上的桌面。"
            $result.details = [ordered]@{ port = $Port }
        }
        'Links' {
            $result.ok = $true
            $result.message = '社区入口。'
            $result.details = [ordered]@{
                gallery = 'https://dreamskin.cc/gallery'
                studio  = 'https://dreamskin.cc/studio'
                site    = 'https://dreamskin.cc'
            }
        }
        'Status' {
            $paused = Test-DreamSkinPaused -StateRoot $stateRoot
            $result.ok = $true
            $result.message = if ($paused) { '皮肤已暂停。' } else { '皮肤显示中。' }
            $result.details = [ordered]@{ paused = [bool]$paused }
        }
    }
} catch {
    $result.ok = $false
    $result.message = $_.Exception.Message
}
Write-Output ($result | ConvertTo-Json -Depth 8 -Compress)
