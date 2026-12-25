# Headless smoke test for strata-overlay.ps1 against tests/mock-server.mjs.
# Requirements: Windows, Windows PowerShell 5.1, Node.js on PATH.
$ErrorActionPreference = "Stop"
$port = Get-Random -Minimum 18080 -Maximum 28080
$repo = Split-Path -Parent $PSScriptRoot
$overlay = Join-Path $repo "strata-overlay.ps1"
$mock = Join-Path $PSScriptRoot "mock-server.mjs"
$node = (Get-Command node -ErrorAction Stop).Source
$oldMockKey = $env:MOCK_API_KEY
$oldKey = $env:POLYSTRATA_API_KEY
$env:MOCK_API_KEY = "mock-key-for-smoke-test"
$env:POLYSTRATA_API_KEY = "mock-key-for-smoke-test"
$mockArgs = '"' + $mock + '" ' + $port
$proc = Start-Process -FilePath $node -ArgumentList $mockArgs -PassThru -WindowStyle Hidden
try {
  $ready = $false
  for ($i = 0; $i -lt 60; $i++) {
    if ($proc.HasExited) { throw "Mock server exited early with code $($proc.ExitCode)" }
    $client = $null
    try {
      $client = New-Object System.Net.Sockets.TcpClient
      $iar = $client.BeginConnect("127.0.0.1", $port, $null, $null)
      if ($iar.AsyncWaitHandle.WaitOne(150)) {
        $client.EndConnect($iar)
        $ready = $true
        break
      }
    } catch { } finally {
      if ($client) { $client.Close() }
    }
    Start-Sleep -Milliseconds 100
  }
  if (-not $ready) { throw "Mock server did not start on port $port" }

  $out = & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $overlay -Snapshot -NoDiscovery -BaseUrl "http://127.0.0.1:$port" 2>&1 | Out-String
  if ($LASTEXITCODE -ne 0) { throw "Overlay exited with code $LASTEXITCODE`n$out" }
  $checks = @(
    "Online = True",
    "Speed = 93.7",
    "Pre = 91.7 tok/s",
    "эксперты 2 317 в VRAM",
    "61 453/76 516 (80%)",
    "GPU 91%",
    "CPU 71%"
  )
  foreach ($needle in $checks) {
    if ($out -notlike "*$needle*") { throw "Missing expected output: $needle`n--- actual ---`n$out" }
  }
  Write-Output "SMOKE PASS: authenticated /metrics parsed; all $($checks.Count) checks matched."
  Write-Output $out
} finally {
  if ($proc -and -not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
  if ($null -eq $oldMockKey) { Remove-Item Env:MOCK_API_KEY -ErrorAction SilentlyContinue } else { $env:MOCK_API_KEY = $oldMockKey }
  if ($null -eq $oldKey) { Remove-Item Env:POLYSTRATA_API_KEY -ErrorAction SilentlyContinue } else { $env:POLYSTRATA_API_KEY = $oldKey }
}
