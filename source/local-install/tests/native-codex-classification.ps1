[CmdletBinding()]
param()

# Regression: a bare root is only the Store cold start with no debug port and no
# parallel profile. Parallel desktops (Magpie 9338, OpenAIEffort 9337) must never be
# classified as bare; the watcher would otherwise stop their whole process family.
$ErrorActionPreference = 'Stop'
$localInstall = Split-Path -Parent $PSScriptRoot
$source = Split-Path -Parent $localInstall
. (Join-Path $localInstall 'DesktopPaths.ps1')
$product = Get-DesktopProductRoot
$env:DREAMSKIN_STATE_ROOT = Join-Path $product 'Data'
. (Join-Path (Get-DesktopEngineScripts -ProductRoot $product) 'common-windows.ps1')
. (Join-Path $localInstall 'NativeCodexSession.ps1')

$nativeProfile = Get-NativeCodexProfilePath
$parallelRoot = Get-NativeCodexParallelProfileRoot
$exe = '"C:\Program Files\WindowsApps\OpenAI.Codex_26.1209.2770.0_x64__2p2nqsd0c76g0\app\ChatGPT.exe"'
$failures = 0
$checks = 0

function Assert-Bare {
    param([string]$Name, [string]$CommandLine, [bool]$Expected)
    $script:checks++
    $actual = Test-NativeCodexBareRootCommandLine -CommandLine $CommandLine `
        -NativeProfile $nativeProfile -ParallelProfileRoot $parallelRoot
    if ($actual -ne $Expected) {
        $script:failures++
        Write-Host "FAIL $Name expected bare=$Expected actual=$actual"
        Write-Host "     $CommandLine"
    } else {
        Write-Host "ok   $Name bare=$actual"
    }
}

# The exact reported false kill: Magpie uses 9338 and its own desktop profile.
Assert-Bare 'magpie 9338 + desktop-profiles\Magpie' `
    "$exe --remote-debugging-port=9338 --user-data-dir=`"$parallelRoot\Magpie`"" $false
Assert-Bare 'openai effort 9337 + desktop-profiles\OpenAIEffort' `
    "$exe --remote-debugging-port=9337 --user-data-dir=`"$parallelRoot\OpenAIEffort`"" $false
Assert-Bare 'unquoted parallel profile with 9338' `
    "$exe --remote-debugging-port=9338 --user-data-dir=$parallelRoot\Magpie" $false
Assert-Bare 'parallel profile without a port' `
    "$exe --user-data-dir=`"$parallelRoot\Custom`"" $false
Assert-Bare 'port 9338 without a profile' `
    "$exe --remote-debugging-port=9338" $false
Assert-Bare 'default store profile without a port' `
    "$exe --user-data-dir=`"C:\Users\someone\AppData\Roaming\Codex\web\Codex`"" $false

# The instances the watcher is allowed to repair.
Assert-Bare 'store cold start without arguments' $exe $true
Assert-Bare 'native profile without a port' `
    "$exe --user-data-dir=`"$nativeProfile`"" $true
Assert-Bare 'native profile with a trailing separator' `
    "$exe --user-data-dir=`"$nativeProfile\`"" $true
Assert-Bare 'native profile with 9336 is not bare' `
    "$exe --remote-debugging-port=9336 --user-data-dir=`"$nativeProfile`"" $false
Assert-Bare '9336 plus a parallel profile is not bare' `
    "$exe --remote-debugging-port=9336 --user-data-dir=`"$parallelRoot\Magpie`"" $false
Assert-Bare 'empty command line is not bare' '' $false

if ($failures -gt 0) {
    Write-Host "$failures of $checks classification checks failed."
    exit 1
}
Write-Host "all $checks native Codex classification checks passed (native profile: $nativeProfile)."
exit 0
