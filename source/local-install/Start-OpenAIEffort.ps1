[CmdletBinding()]
param([switch]$Plan)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'EffortPaths.ps1')
$paths = Get-EffortPaths
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$backend = Join-Path $root 'App\OpenAIEffort.Backend.exe'
$logs = Join-Path $root 'work\adaptive-effort'
$node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
if ($Plan) {
    [pscustomobject]@{ Desktop=$paths.Desktop; Cli=$paths.Cli; Backend=$backend; Node=$node; Logs=$logs }
    return
}
foreach ($file in $backend, (Join-Path $root 'App\OpenAIEffort.json'), (Join-Path $PSScriptRoot 'openai-effort.mjs')) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing $file. Run Install-OpenAIEffort.ps1 first." }
}
$name = [IO.Path]::GetFileNameWithoutExtension($paths.Desktop)
if (Get-Process -Name $name -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $paths.Desktop }) {
    throw 'Save your work and exit Codex Desktop before starting Auto Effort.'
}
[void][IO.Directory]::CreateDirectory($logs)
# Set overrides only on the new desktop process.
$start = [Diagnostics.ProcessStartInfo]::new($paths.Desktop)
$start.UseShellExecute = $false
$start.WorkingDirectory = Split-Path $paths.Desktop
$vars = $start.EnvironmentVariables
$vars['CODEX_CLI_PATH'] = $backend
$vars['CODEX_APP_SERVER_FORCE_CLI'] = '1'
$vars['CODEX_APP_SERVER_USE_LOCAL_DAEMON'] = '0'
$vars['CODEX_AUTO_OFFICIAL_CLI'] = $paths.Cli
$vars['CODEX_AUTO_NODE_EXE'] = $node
$vars['CODEX_AUTO_DESKTOP_SOURCE'] = $PSScriptRoot
$vars['CODEX_AUTO_OPENAI_EFFORT_LOG'] = Join-Path $logs ("effort-" + [guid]::NewGuid() + ".jsonl")
[Diagnostics.Process]::Start($start).Dispose()
