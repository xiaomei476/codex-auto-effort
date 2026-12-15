[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$node = Join-Path $root 'Dependencies\Node\node.exe'
$server = Join-Path $root 'App\codex-dream-skin-panel\panel-server.mjs'
if (-not (Test-Path -LiteralPath $server -PathType Leaf)) {
    $server = Join-Path $root 'source\dreamskin-panel\panel-server.mjs'
}
$arguments = '"' + $server + '" "' + $root + '"'

function Test-PanelListener {
    $listeners = @(Get-NetTCPConnection -LocalPort 9339 -State Listen -ErrorAction SilentlyContinue)
    if ($listeners.Count -eq 0) { return $false }
    foreach ($listener in $listeners) {
        $process = Get-CimInstance Win32_Process -Filter "ProcessId = $($listener.OwningProcess)"
        if ($listener.LocalAddress -ne '127.0.0.1' -or $process.ExecutablePath -ine $node -or
            $process.CommandLine.Trim() -ine ('"' + $node + '" ' + $arguments)) {
            throw 'The skin panel port belongs to another process.'
        }
    }
    return $true
}

if (Test-PanelListener) { return }
$logs = Join-Path $root 'work\native-codex'
$null = [IO.Directory]::CreateDirectory($logs)
$child = Start-Process -FilePath $node -ArgumentList $arguments -WorkingDirectory $root -WindowStyle Hidden -PassThru `
    -RedirectStandardOutput (Join-Path $logs 'panel.out') -RedirectStandardError (Join-Path $logs 'panel.log')
for ($attempt = 0; $attempt -lt 10; $attempt++) {
    Start-Sleep -Milliseconds 300
    if (Test-PanelListener) { return }
    if ($child.HasExited) { break }
}
throw 'The local skin panel did not start on port 9339.'
