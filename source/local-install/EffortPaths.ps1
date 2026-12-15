function Get-EffortPaths {
    $package = Get-AppxPackage -Name OpenAI.Codex -ErrorAction Stop
    if (-not $package) { throw 'Install Codex Desktop for this Windows account first.' }
    $apps = (Get-AppxPackageManifest -Package $package.PackageFullName).Package.Applications.Application
    $entry = $apps | Where-Object { $_.Id -eq 'App' }
    $desktop = Join-Path $package.InstallLocation $entry.Executable
    $cli = Join-Path (Split-Path $desktop) 'resources\codex.exe'
    foreach ($file in $desktop, $cli) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing Codex file: $file" }
    }
    [pscustomobject]@{ Desktop = $desktop; Cli = $cli }
}
