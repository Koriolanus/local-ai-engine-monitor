<#
.SYNOPSIS
  Creates a shortcut for Local AI Engine Monitor (formerly PolyStrata Overlay) on the current user's desktop or Start Menu.
.DESCRIPTION
  No administrator rights are needed. Nothing is copied and no registry keys are written.
.PARAMETER StartMenu
  Put the shortcut in the current user's Start Menu > Programs instead of the Desktop.
.PARAMETER Destination
  Full path of the .lnk to create (mainly for tests). Overrides -StartMenu.
#>
[CmdletBinding()]
param(
  [switch]$StartMenu,
  [string]$Destination = ""
)
$ErrorActionPreference = "Stop"
$here = $PSScriptRoot
$launcher = Join-Path $here "strata-overlay-launch.vbs"
if (-not (Test-Path -LiteralPath $launcher)) { throw "Launcher not found: $launcher" }

if (-not $Destination) {
  if ($StartMenu) {
    $folder = [Environment]::GetFolderPath("Programs")
  } else {
    $folder = [Environment]::GetFolderPath("Desktop")
  }
  $Destination = Join-Path $folder "Local AI Engine Monitor.lnk"
}
$parent = Split-Path -Parent $Destination
if ($parent -and -not (Test-Path -LiteralPath $parent)) { throw "Destination folder not found: $parent" }

$wsh = New-Object -ComObject WScript.Shell
$lnk = $wsh.CreateShortcut($Destination)
$lnk.TargetPath = Join-Path $env:SystemRoot "System32\wscript.exe"
$lnk.Arguments = '"' + $launcher + '"'
$lnk.WorkingDirectory = $here
$lnk.Description = "Local AI Engine Monitor - universal local AI engine monitor"
$lnk.IconLocation = (Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe") + ",0"
$lnk.Save()
Write-Output ("Shortcut created: " + $Destination)
