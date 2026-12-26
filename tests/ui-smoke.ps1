# Hidden in-process WPF smoke test: render, collapse to strip, restore width/edge,
# cycle next/previous with pin, click position chip for auto, then close via X and Esc.
# No desktop input or visible window; both runs use an off-screen hidden Window.
param([string]$PreviewPath = "")
$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot
$overlay = Join-Path $repo "strata-overlay.ps1"
$ps = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
$oldReport = $env:OVERLAY_UI_TEST_REPORT
$oldPng = $env:OVERLAY_UI_TEST_PNG
$oldMode = $env:OVERLAY_UI_TEST_CLOSE_MODE
$reports = @()
try {
  foreach ($mode in @("button", "esc")) {
    $reportPath = Join-Path $env:TEMP ("overlay-ui-" + $PID + "-" + $mode + ".json")
    $reports += $reportPath
    $env:OVERLAY_UI_TEST_REPORT = $reportPath
    $env:OVERLAY_UI_TEST_CLOSE_MODE = $mode
    if ($PreviewPath -and $mode -eq "button") {
      $dir = Split-Path -Parent $PreviewPath
      if ($dir -and -not (Test-Path -LiteralPath $dir)) { throw "Preview directory not found: $dir" }
      $env:OVERLAY_UI_TEST_PNG = $PreviewPath
    } else { Remove-Item Env:OVERLAY_UI_TEST_PNG -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $reportPath) { Remove-Item -LiteralPath $reportPath -Force }
    & $ps -NoProfile -ExecutionPolicy Bypass -STA -File $overlay -UiSelfTest | Out-Null
    $code = $LASTEXITCODE
    if (-not (Test-Path -LiteralPath $reportPath)) { throw "UI self-test ($mode) did not write a report (exit $code)" }
    $r = Get-Content -LiteralPath $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($code -ne 0 -or -not $r.ok) { throw ("UI self-test ($mode) failed (exit " + $code + "): " + ($r | ConvertTo-Json -Depth 6)) }
    if ($r.title -ne "Ollama" -or $r.position -ne "1/3" -or $r.detailRows -lt 3) { throw "Initial render state mismatch" }
    if ($r.stopButtonText -ne "Остановить движки и выйти" -or -not $r.stopButtonEnabled -or -not $r.stopButtonVisible) { throw ("Stop engines button missing or disabled in rendered window: " + ($r | ConvertTo-Json -Depth 4)) }
    if (-not $r.wrapPropsOk -or -not $r.wrapWidthOk) { throw ("Details wrapping properties/width check failed: " + ($r | ConvertTo-Json -Depth 6)) }
    if ($r.wrapLineGrowth -lt 8 -or $r.wrapWindowGrowth -lt 8) { throw ("Long details did not wrap and grow the auto-height window: text +" + $r.wrapLineGrowth + "px, window +" + $r.wrapWindowGrowth + "px") }
    if (-not $r.wrapRestoredOk) { throw ("Window height did not return after restoring the engine view: initial=" + $r.initialHeight + ", restored=" + $r.wrapRestoredHeight) }
    if (-not $r.collapsed -or $r.collapsedWidth -ge $r.expandedWidth -or $r.collapseButton -ne "▢") { throw "Collapse to strip check failed" }
    if (-not $r.restored -or $r.restoredWidth -ne $r.expandedWidth -or [math]::Abs([double]$r.edgeDrift) -gt 0.05) { throw "Restore width/right-edge check failed" }
    if (-not $r.nextCorrect -or -not $r.prevCorrect -or -not $r.indexCleared) { throw "Cycle/pin/auto checks failed" }
    if ($r.closeMode -ne $mode -or -not $r.closed) { throw "Close via $mode failed" }
    if ($r.renderError) { throw ("Preview render error: " + $r.renderError) }
    if ($PreviewPath -and $mode -eq "button") {
      if (-not $r.render -or -not (Test-Path -LiteralPath $PreviewPath)) { throw "Preview PNG not written: $PreviewPath" }
      if ([int]$r.render.width -lt 300 -or [int]$r.render.height -lt 100) { throw "Preview PNG dimensions invalid" }
      Write-Output ("Preview rendered: " + $PreviewPath + " (" + $r.render.width + "x" + $r.render.height + ")")
    }
    Write-Output ("UI PASS [" + $mode + "]: " + ($r.steps -join ", ") + "; expanded=" + $r.expandedWidth + ", collapsed=" + $r.collapsedWidth + ", edge drift=" + $r.edgeDrift + "; stop button visible; details wrap: text +" + $r.wrapLineGrowth + "px, window +" + $r.wrapWindowGrowth + "px, restored height=" + $r.wrapRestoredHeight + "px")
  }
} finally {
  if ($null -eq $oldReport) { Remove-Item Env:OVERLAY_UI_TEST_REPORT -ErrorAction SilentlyContinue } else { $env:OVERLAY_UI_TEST_REPORT = $oldReport }
  if ($null -eq $oldPng) { Remove-Item Env:OVERLAY_UI_TEST_PNG -ErrorAction SilentlyContinue } else { $env:OVERLAY_UI_TEST_PNG = $oldPng }
  if ($null -eq $oldMode) { Remove-Item Env:OVERLAY_UI_TEST_CLOSE_MODE -ErrorAction SilentlyContinue } else { $env:OVERLAY_UI_TEST_CLOSE_MODE = $oldMode }
  foreach ($rp in $reports) { if (Test-Path -LiteralPath $rp) { Remove-Item -LiteralPath $rp -Force -ErrorAction SilentlyContinue } }
}
