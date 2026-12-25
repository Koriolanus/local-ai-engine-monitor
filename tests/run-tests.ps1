# Run all overlay checks under Windows PowerShell 5.1. Node.js is needed only for fixture servers.
$ErrorActionPreference = "Stop"
$here = $PSScriptRoot
$ps = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
$suites = @("unit.ps1", "universal.ps1", "smoke.ps1", "ui-smoke.ps1")
foreach ($suite in $suites) {
  Write-Output ("=== " + $suite + " ===")
  & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here $suite)
  if ($LASTEXITCODE -ne 0) { throw ($suite + " failed with exit code " + $LASTEXITCODE) }
}
Write-Output ("ALL TESTS PASS: " + ($suites -join ", "))
exit 0
