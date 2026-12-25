' PolyStrata overlay launcher: starts strata-overlay.ps1 in Windows PowerShell (STA, hidden console).
' The WPF widget window itself is created by the script and stays on screen until closed (X / Esc).
Option Explicit
Dim sh, fso, here, script, cmd
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
here = fso.GetParentFolderName(WScript.ScriptFullName)
script = fso.BuildPath(here, "strata-overlay.ps1")
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File """ & script & """"
sh.Run cmd, 0, False
